import { padBBox } from '../lib/geo';
import { json, problem } from '../lib/http';
import type { Env } from '../lib/types';
import {
  CIRCUITY,
  corridorCells,
  decodePolyline,
  inCorridor,
  maxOffRouteM,
  rankAlongRoute,
  routeBBox,
  thinRoute,
  type Candidate,
  type LatLon,
  type RankOptions,
} from '../fuel/corridor';
import { isOpenAt } from '../fuel/hours';
import { FUEL_FEEDS } from '../fuel/ingest';
import { fuelBrands, parseAmenities, queryFuel, type FuelRow } from '../fuel/store';
import { STATE_TZ, zonedParts } from '../fuel/time';
import { AMENITIES, FUEL_LABELS, isFuelType, type Amenity, type FuelType } from '../fuel/types';
import { parseAvoid, parsePoint, providerFor } from './route';

/**
 * Cheapest fuel on the way.
 *
 *   POST /v1/fuel/route   body: { geometry | from+to, fuel, filters... }
 *   GET  /v1/fuel/near    ?lat=&lon=&fuel=&radiusKm=   (no route yet)
 *   GET  /v1/fuel/brands  brands with stations, for the filter chips
 *
 * The apps send the polyline they are already drawing, so the ranking runs on
 * exactly the route on screen, avoid-tolls and all.
 */

export interface FuelQuery {
  fuel: FuelType;
  maxDetourKm: number;
  fillLitres: number;
  litresPer100km: number;
  valuePerHour: number;
  withinKm: number | null;
  brands: string[];
  excludeBrands: string[];
  openNow: boolean;
  amenities: Amenity[];
  maxAgeHours: number | null;
  limit: number;
}

const clamp = (n: unknown, lo: number, hi: number, dflt: number): number => {
  const v = typeof n === 'string' ? Number(n) : n;
  return typeof v === 'number' && Number.isFinite(v) ? Math.max(lo, Math.min(hi, v)) : dflt;
};

const strings = (v: unknown): string[] => {
  if (typeof v === 'string') return v.split(',').map((s) => s.trim()).filter(Boolean);
  if (Array.isArray(v)) return v.filter((s): s is string => typeof s === 'string' && s.trim() !== '');
  return [];
};

/**
 * Defaults suit a 3.0 flat-six on premium: P95, a 50 L fill, 10.5 L/100 km.
 * Every one is overridable per request.
 */
export function parseFuelQuery(raw: Record<string, unknown>): FuelQuery | string {
  const fuel = raw.fuel ?? 'P95';
  if (!isFuelType(fuel)) return `fuel must be one of ${Object.keys(FUEL_LABELS).join(', ')}`;
  const within = raw.withinKm;
  const maxAge = raw.maxAgeHours;
  const openNow = raw.openNow;
  return {
    fuel,
    maxDetourKm: clamp(raw.maxDetourKm, 0, 30, 3),
    fillLitres: clamp(raw.fillLitres, 5, 200, 50),
    litresPer100km: clamp(raw.litresPer100km, 2, 40, 10.5),
    valuePerHour: clamp(raw.valuePerHour, 0, 500, 0),
    withinKm: within == null || within === '' ? null : clamp(within, 1, 3000, 3000),
    brands: strings(raw.brands),
    excludeBrands: strings(raw.excludeBrands),
    openNow: openNow === true || openNow === 'true' || openNow === '1',
    amenities: strings(raw.amenities).filter((a): a is Amenity =>
      (AMENITIES as readonly string[]).includes(a),
    ),
    maxAgeHours: maxAge == null || maxAge === '' ? null : clamp(maxAge, 1, 24 * 14, 72),
    limit: Math.round(clamp(raw.limit, 1, 50, 15)),
  };
}

export function toCandidates(rows: FuelRow[], now: number): Candidate[] {
  const clocks = new Map<string, { weekday: number; minute: number }>();
  const clockFor = (state: string) => {
    let c = clocks.get(state);
    if (!c) {
      const p = zonedParts(now, STATE_TZ[state] ?? 'Australia/Melbourne');
      c = { weekday: p.weekday, minute: p.hour * 60 + p.minute };
      clocks.set(state, c);
    }
    return c;
  };

  return rows.map((r) => {
    const clock = clockFor(r.state);
    return {
      id: r.id,
      name: r.name,
      brand: r.brand,
      address: r.address,
      state: r.state,
      lat: r.lat,
      lon: r.lon,
      fuel: r.fuel,
      price: r.price,
      available: r.available !== 0,
      priceUpdatedAt: r.updated_at,
      openNow: isOpenAt(r.osm_hours, clock.weekday, clock.minute),
      hours: r.osm_hours,
      amenities: parseAmenities(r.amenities),
    };
  });
}

/** What the app shows under the list: where the numbers came from, and how fresh. */
function sourcesFor(states: Set<string>) {
  const notes: string[] = [];
  if (states.has('VIC')) {
    notes.push('Victorian prices are published 24 hours after the servo reports them.');
  }
  return {
    notes,
    attribution: [
      ...FUEL_FEEDS.filter((f) => states.has(f.state) || (f.state === 'NSW' && states.has('TAS')))
        .map((f) => f.label),
      'Opening hours and amenities © OpenStreetMap contributors',
    ],
  };
}

async function rank(
  env: Env,
  route: LatLon[],
  q: FuelQuery,
  now: number,
): Promise<Record<string, unknown>> {
  const thin = thinRoute(route);
  const offM = maxOffRouteM(q.maxDetourKm);
  const bbox = padBBox(
    (() => {
      const b = routeBBox(thin);
      return { minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon };
    })(),
    offM + 200,
  );
  const cells = corridorCells(thin, offM);
  const rows = (await queryFuel(env, bbox, q.fuel)).filter((r) => inCorridor(cells, r));
  const candidates = toCandidates(rows, now);

  const opts: RankOptions = { ...q, now };
  const result = rankAlongRoute(thin, candidates, opts);
  const states = new Set(result.stations.map((s) => s.state));
  return {
    fuel: q.fuel,
    fuelLabel: FUEL_LABELS[q.fuel],
    medianPrice: result.medianPrice,
    considered: result.considered,
    stations: result.stations,
    ...sourcesFor(states),
  };
}

export async function handleFuelRoute(request: Request, env: Env): Promise<Response> {
  let body: Record<string, unknown>;
  try {
    body = (await request.json()) as Record<string, unknown>;
  } catch {
    return problem(400, 'body must be JSON');
  }
  const q = parseFuelQuery(body);
  if (typeof q === 'string') return problem(400, q);

  let route: LatLon[] = [];
  let geometry: string | null = null;
  if (typeof body.geometry === 'string' && body.geometry.length > 0) {
    geometry = body.geometry;
    route = decodePolyline(body.geometry, 6);
  } else {
    // No route on screen yet: build one, honouring the avoid preferences.
    const from = parsePoint(typeof body.from === 'string' ? body.from : null);
    const to = parsePoint(typeof body.to === 'string' ? body.to : null);
    if (!from || !to) return problem(400, 'send geometry, or from and to as lon,lat');
    const provider = providerFor(env);
    if (!provider) return problem(503, 'no routing provider configured');
    try {
      const avoid = parseAvoid(typeof body.avoid === 'string' ? body.avoid : strings(body.avoid).join(','));
      const result = await provider.route(from, to, { avoid });
      geometry = result.routes[0]?.geometry ?? null;
      if (geometry) route = decodePolyline(geometry, 6);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      return problem(502, `routing failed: ${message}`);
    }
  }
  if (route.length < 2) return problem(400, 'route has fewer than two points');

  const out = await rank(env, route, q, Date.now());
  return json({ ...out, geometry }, { headers: { 'cache-control': 'no-store' } });
}

export async function handleFuelNear(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);
  const params = Object.fromEntries(url.searchParams.entries());
  const lat = Number(params.lat);
  const lon = Number(params.lon);
  if (!Number.isFinite(lat) || !Number.isFinite(lon)) return problem(400, 'lat and lon required');

  // A radius is a detour budget there and back along roads.
  const radiusKm = clamp(params.radiusKm, 0.5, 50, 5);
  const q = parseFuelQuery({ ...params, maxDetourKm: 2 * radiusKm * CIRCUITY });
  if (typeof q === 'string') return problem(400, q);

  const out = await rank(env, [{ lat, lon }], q, Date.now());
  return json(out, { headers: { 'cache-control': 'private, max-age=60' } });
}

export async function handleFuelBrands(env: Env): Promise<Response> {
  return json(
    { brands: await fuelBrands(env), fuels: FUEL_LABELS },
    { headers: { 'cache-control': 'public, max-age=3600' } },
  );
}
