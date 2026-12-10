import { distanceM } from '../lib/geo';
import { fetchWithTimeout } from '../lib/http';
import type { Amenity } from './types';

/**
 * Opening hours and amenities, from OpenStreetMap.
 *
 * No government price feed says whether a servo is open, has a toilet or sells
 * food. OSM usually does. Once a night we pull every amenity=fuel in Australia
 * from Overpass (one request, a few MB) and attach the tags to the nearest
 * priced station within 120 m. OSM data is ODbL: the app credits it.
 */
export const DEFAULT_OVERPASS = 'https://overpass-api.de/api/interpreter';

const QUERY =
  '[out:json][timeout:180];' +
  'area["ISO3166-1"="AU"][admin_level=2]->.au;' +
  'nwr["amenity"="fuel"](area.au);' +
  'out center tags;';

export interface OsmFuel {
  lat: number;
  lon: number;
  brand: string | null;
  hours: string | null;
  amenities: Amenity[];
}

interface OverpassElement {
  lat?: number;
  lon?: number;
  center?: { lat?: number; lon?: number };
  tags?: Record<string, string>;
}

const yes = (v: string | undefined) => v != null && v !== 'no' && v !== 'none';

export function amenitiesFromTags(tags: Record<string, string>): Amenity[] {
  const out: Amenity[] = [];
  if (yes(tags.toilets)) out.push('toilets');
  if (yes(tags.shop)) out.push('shop');
  if (yes(tags.food) || yes(tags.fast_food) || tags.cuisine) out.push('food');
  if (yes(tags.car_wash)) out.push('car_wash');
  if (yes(tags.compressed_air)) out.push('air');
  if (yes(tags.atm)) out.push('atm');
  if (Object.keys(tags).some((k) => k.startsWith('socket:')) || yes(tags['fuel:electricity'])) {
    out.push('ev');
  }
  return out;
}

export function parseOverpass(elements: OverpassElement[]): OsmFuel[] {
  const out: OsmFuel[] = [];
  for (const e of elements) {
    const lat = e.lat ?? e.center?.lat;
    const lon = e.lon ?? e.center?.lon;
    if (typeof lat !== 'number' || typeof lon !== 'number') continue;
    const tags = e.tags ?? {};
    out.push({
      lat,
      lon,
      brand: tags.brand ?? tags.operator ?? null,
      hours: tags.opening_hours ?? null,
      amenities: amenitiesFromTags(tags),
    });
  }
  return out;
}

export async function fetchOsmFuel(url = DEFAULT_OVERPASS): Promise<OsmFuel[]> {
  const res = await fetchWithTimeout(
    url,
    {
      method: 'POST',
      headers: {
        'content-type': 'application/x-www-form-urlencoded',
        'user-agent': 'radar-au/1.0 (fuel amenity match, nightly)',
      },
      body: `data=${encodeURIComponent(QUERY)}`,
    },
    200000,
  );
  if (!res.ok) throw new Error(`overpass HTTP ${res.status}`);
  const body = (await res.json()) as { elements?: OverpassElement[] };
  return parseOverpass(body.elements ?? []);
}

const CELL = 0.01; // ~1 km

function cellKey(lat: number, lon: number): string {
  return `${Math.floor(lat / CELL)}:${Math.floor(lon / CELL)}`;
}

/**
 * Pair each station with the closest OSM servo within maxM. A grid keeps this
 * linear: ten thousand stations against ten thousand OSM points is otherwise a
 * hundred million distance calls.
 */
export function matchOsm(
  stations: Array<{ id: string; lat: number; lon: number }>,
  osm: OsmFuel[],
  maxM = 120,
): Map<string, OsmFuel> {
  const grid = new Map<string, OsmFuel[]>();
  for (const o of osm) {
    const key = cellKey(o.lat, o.lon);
    const list = grid.get(key);
    if (list) list.push(o);
    else grid.set(key, [o]);
  }

  const out = new Map<string, OsmFuel>();
  for (const s of stations) {
    const cy = Math.floor(s.lat / CELL);
    const cx = Math.floor(s.lon / CELL);
    let best: OsmFuel | null = null;
    let bestD = maxM;
    for (let dy = -1; dy <= 1; dy++) {
      for (let dx = -1; dx <= 1; dx++) {
        for (const o of grid.get(`${cy + dy}:${cx + dx}`) ?? []) {
          const d = distanceM(s.lat, s.lon, o.lat, o.lon);
          if (d <= bestD) {
            best = o;
            bestD = d;
          }
        }
      }
    }
    if (best) out.set(s.id, best);
  }
  return out;
}
