import { distanceM } from '../lib/geo';
import type { Amenity, FuelType } from './types';

/**
 * Ranking servos along a route. Pure: no I/O, no clock (the caller passes
 * "open now" in), which is what lets it be tested properly.
 *
 * The question a driver asks is not "where is the cheapest litre" but "where
 * should I stop". A servo 6 km off the motorway that is 4 c/L cheaper costs more
 * than it saves once you count the fuel and the minutes to get there, so each
 * candidate is scored on what the stop costs in total:
 *
 *     fill cost + fuel burnt on the detour + (optionally) the detour time
 *
 * Detour is estimated, not routed: twice the straight-line distance off the
 * route, times a road-circuity factor. That is honest to within a few hundred
 * metres for a servo near the road, which is the only kind that survives the
 * max-detour filter anyway, and it costs no routing calls.
 */

export const CIRCUITY = 1.4;
/** A servo this close to the line is on the road; pulling in costs nothing extra. */
export const ON_ROUTE_M = 60;
/** Average speed on a short detour off a main road. */
export const DETOUR_KMH = 40;

export interface LatLon {
  lat: number;
  lon: number;
}

export interface Candidate {
  id: string;
  name: string;
  brand: string | null;
  address: string | null;
  state: string;
  lat: number;
  lon: number;
  fuel: FuelType;
  /** Cents per litre. */
  price: number;
  available: boolean;
  priceUpdatedAt: number;
  /** null: unknown hours. */
  openNow: boolean | null;
  hours: string | null;
  amenities: Amenity[];
}

export interface RankOptions {
  maxDetourKm: number;
  fillLitres: number;
  litresPer100km: number;
  /** Dollars an hour of detour is worth to the driver. 0 ignores time. */
  valuePerHour: number;
  /** Only servos within this far along the route. null: anywhere on it. */
  withinKm: number | null;
  brands: string[];
  excludeBrands: string[];
  openNow: boolean;
  amenities: Amenity[];
  /** Ignore prices older than this. null: keep all. */
  maxAgeHours: number | null;
  limit: number;
  now: number;
}

export interface RankedStation extends Omit<Candidate, 'openNow'> {
  open: boolean | null;
  /** Straight-line distance from the route, metres. */
  offRouteM: number;
  /** Distance along the route to where you'd turn off, km. */
  alongKm: number;
  detourKm: number;
  detourMin: number;
  /** Dollars: the fill plus the detour. */
  stopCost: number;
  /** Dollars saved against the typical price along this route, after the detour. */
  savings: number;
}

export interface RankResult {
  stations: RankedStation[];
  /** Median pump price across every servo that passed the filters. */
  medianPrice: number | null;
  /** How many servos sat inside the corridor before the filters. */
  considered: number;
}

/** Where a point lands on the route: how far off it, and how far along. */
export function projectOntoRoute(
  route: LatLon[],
  cumulative: number[],
  p: LatLon,
): { offM: number; alongM: number } {
  if (route.length === 1) {
    return { offM: distanceM(route[0]!.lat, route[0]!.lon, p.lat, p.lon), alongM: 0 };
  }

  // Local equirectangular projection around the point: accurate to well under
  // a metre at the scale of a detour, and far cheaper than haversine per segment.
  const kx = 111_320 * Math.cos((p.lat * Math.PI) / 180);
  const ky = 110_540;

  let bestOff = Infinity;
  let bestAlong = 0;
  for (let i = 0; i < route.length - 1; i++) {
    const a = route[i]!;
    const b = route[i + 1]!;
    const ax = (a.lon - p.lon) * kx;
    const ay = (a.lat - p.lat) * ky;
    const bx = (b.lon - p.lon) * kx;
    const by = (b.lat - p.lat) * ky;
    const dx = bx - ax;
    const dy = by - ay;
    const len2 = dx * dx + dy * dy;
    let t = len2 > 0 ? -(ax * dx + ay * dy) / len2 : 0;
    t = Math.max(0, Math.min(1, t));
    const cx = ax + t * dx;
    const cy = ay + t * dy;
    const off = Math.sqrt(cx * cx + cy * cy);
    if (off < bestOff) {
      bestOff = off;
      bestAlong = cumulative[i]! + t * (cumulative[i + 1]! - cumulative[i]!);
    }
  }
  return { offM: bestOff, alongM: bestAlong };
}

export function cumulativeDistances(route: LatLon[]): number[] {
  const out = [0];
  for (let i = 1; i < route.length; i++) {
    out.push(
      out[i - 1]! + distanceM(route[i - 1]!.lat, route[i - 1]!.lon, route[i]!.lat, route[i]!.lon),
    );
  }
  return out;
}

export function detourKmFor(offRouteM: number): number {
  if (offRouteM <= ON_ROUTE_M) return 0;
  return (2 * offRouteM * CIRCUITY) / 1000;
}

function median(values: number[]): number | null {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid]! : (sorted[mid - 1]! + sorted[mid]!) / 2;
}

const norm = (s: string | null) => (s ?? '').trim().toLowerCase();

export function rankAlongRoute(
  route: LatLon[],
  candidates: Candidate[],
  opts: RankOptions,
): RankResult {
  if (route.length === 0) return { stations: [], medianPrice: null, considered: 0 };
  const cumulative = cumulativeDistances(route);
  const include = new Set(opts.brands.map((b) => b.toLowerCase()));
  const exclude = new Set(opts.excludeBrands.map((b) => b.toLowerCase()));
  const maxAgeMs = opts.maxAgeHours != null ? opts.maxAgeHours * 3_600_000 : null;

  let considered = 0;
  const passing: Array<{ c: Candidate; offM: number; alongM: number; detourKm: number }> = [];

  for (const c of candidates) {
    const { offM, alongM } = projectOntoRoute(route, cumulative, c);
    const detourKm = detourKmFor(offM);
    if (detourKm > opts.maxDetourKm) continue;
    if (opts.withinKm != null && alongM / 1000 > opts.withinKm) continue;
    considered++;

    if (!c.available) continue;
    if (include.size > 0 && !include.has(norm(c.brand))) continue;
    if (exclude.has(norm(c.brand))) continue;
    // Unknown hours never hide a station; only a known "closed" does.
    if (opts.openNow && c.openNow === false) continue;
    if (opts.amenities.some((a) => !c.amenities.includes(a))) continue;
    if (maxAgeMs != null && opts.now - c.priceUpdatedAt > maxAgeMs) continue;

    passing.push({ c, offM, alongM, detourKm });
  }

  const typical = median(passing.map((p) => p.c.price));

  const ranked: RankedStation[] = passing.map(({ c, offM, alongM, detourKm }) => {
    const dollarsPerLitre = c.price / 100;
    const detourLitres = (detourKm * opts.litresPer100km) / 100;
    const detourMin = (detourKm / DETOUR_KMH) * 60;
    const timeCost = (detourMin / 60) * opts.valuePerHour;
    const stopCost =
      opts.fillLitres * dollarsPerLitre + detourLitres * dollarsPerLitre + timeCost;
    const baseline = typical != null ? (opts.fillLitres * typical) / 100 : stopCost;
    const { openNow, ...rest } = c;
    return {
      ...rest,
      open: openNow,
      offRouteM: Math.round(offM),
      alongKm: Math.round(alongM / 100) / 10,
      detourKm: Math.round(detourKm * 10) / 10,
      detourMin: Math.round(detourMin),
      stopCost: Math.round(stopCost * 100) / 100,
      savings: Math.round((baseline - stopCost) * 100) / 100,
    };
  });

  ranked.sort((a, b) => a.stopCost - b.stopCost || a.alongKm - b.alongKm);
  return { stations: ranked.slice(0, opts.limit), medianPrice: typical, considered };
}

/** A polyline (precision 6, as /v1/route returns) to points. */
export function decodePolyline(encoded: string, precision = 6): LatLon[] {
  const factor = 10 ** precision;
  const out: LatLon[] = [];
  let index = 0;
  let lat = 0;
  let lon = 0;
  while (index < encoded.length) {
    for (const which of [0, 1]) {
      let result = 0;
      let shift = 0;
      let byte: number;
      do {
        if (index >= encoded.length) return out;
        byte = encoded.charCodeAt(index++) - 63;
        result |= (byte & 0x1f) << shift;
        shift += 5;
      } while (byte >= 0x20);
      const delta = result & 1 ? ~(result >> 1) : result >> 1;
      if (which === 0) lat += delta;
      else lon += delta;
    }
    out.push({ lat: lat / factor, lon: lon / factor });
  }
  return out;
}

/**
 * Thin a route to roughly one point per `stepM`. A cross-state route can have
 * twenty thousand points; projecting hundreds of servos onto all of them is
 * wasted work when the detour estimate is already approximate.
 */
export function thinRoute(route: LatLon[], stepM = 150): LatLon[] {
  if (route.length <= 2) return route;
  const out = [route[0]!];
  let last = route[0]!;
  for (let i = 1; i < route.length - 1; i++) {
    const p = route[i]!;
    if (distanceM(last.lat, last.lon, p.lat, p.lon) >= stepM) {
      out.push(p);
      last = p;
    }
  }
  out.push(route[route.length - 1]!);
  return out;
}

export function routeBBox(
  route: LatLon[],
): { minLat: number; maxLat: number; minLon: number; maxLon: number } {
  let minLat = Infinity;
  let maxLat = -Infinity;
  let minLon = Infinity;
  let maxLon = -Infinity;
  for (const p of route) {
    minLat = Math.min(minLat, p.lat);
    maxLat = Math.max(maxLat, p.lat);
    minLon = Math.min(minLon, p.lon);
    maxLon = Math.max(maxLon, p.lon);
  }
  return { minLat, maxLat, minLon, maxLon };
}

/** Furthest a servo can sit from the line and still be inside maxDetourKm. */
export function maxOffRouteM(maxDetourKm: number): number {
  return Math.max(ON_ROUTE_M, (maxDetourKm * 1000) / (2 * CIRCUITY));
}

const CORRIDOR_CELL = 0.02; // ~2 km

/**
 * Grid cells within `padM` of the route. A long trip's bounding box takes in
 * whole cities either side of the road; this cuts the candidates down to a
 * band along it before the per-segment projection runs.
 */
export function corridorCells(route: LatLon[], padM: number): Set<string> {
  const cells = new Set<string>();
  const padLat = Math.ceil(padM / 2_200) + 1;
  let last = '';
  for (const p of route) {
    const cy = Math.floor(p.lat / CORRIDOR_CELL);
    const cx = Math.floor(p.lon / CORRIDOR_CELL);
    const key = `${cy}:${cx}`;
    if (key === last) continue;
    last = key;
    const padLon = Math.ceil(padLat / Math.max(0.2, Math.cos((p.lat * Math.PI) / 180)));
    for (let dy = -padLat; dy <= padLat; dy++) {
      for (let dx = -padLon; dx <= padLon; dx++) cells.add(`${cy + dy}:${cx + dx}`);
    }
  }
  return cells;
}

export function inCorridor(cells: Set<string>, p: LatLon): boolean {
  return cells.has(`${Math.floor(p.lat / CORRIDOR_CELL)}:${Math.floor(p.lon / CORRIDOR_CELL)}`);
}
