import type { BBox, Env } from '../lib/types';
import type { OsmFuel } from './osm';
import { AMENITIES, type Amenity, type FuelPrice, type FuelStation, type FuelType } from './types';

const CHUNK = 40;

function chunked<T>(items: T[], size = CHUNK): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += size) out.push(items.slice(i, i + size));
  return out;
}

export async function upsertFuel(
  env: Env,
  stations: FuelStation[],
  prices: FuelPrice[],
  now: number,
): Promise<void> {
  // OSM columns are deliberately not touched here: the nightly match owns them.
  const stationSql = `
    INSERT INTO fuel_stations (id, source, state, name, brand, address, lat, lon, updated_at)
    VALUES (?,?,?,?,?,?,?,?,?)
    ON CONFLICT(id) DO UPDATE SET
      name = excluded.name, brand = excluded.brand, address = excluded.address,
      lat = excluded.lat, lon = excluded.lon, updated_at = excluded.updated_at`;
  for (const batch of chunked(stations)) {
    await env.DB.batch(
      batch.map((s) =>
        env.DB.prepare(stationSql).bind(
          s.id, s.source, s.state, s.name, s.brand, s.address, s.lat, s.lon, s.updatedAt,
        ),
      ),
    );
  }

  const priceSql = `
    INSERT INTO fuel_prices (station_id, fuel, price, available, updated_at, seen_at)
    VALUES (?,?,?,?,?,?)
    ON CONFLICT(station_id, fuel) DO UPDATE SET
      price = excluded.price, available = excluded.available,
      updated_at = excluded.updated_at, seen_at = excluded.seen_at`;
  for (const batch of chunked(prices)) {
    await env.DB.batch(
      batch.map((p) =>
        env.DB.prepare(priceSql).bind(
          p.stationId, p.fuel, p.price, p.available ? 1 : 0, p.updatedAt, now,
        ),
      ),
    );
  }
}

/**
 * A price the feed stopped listing is a fuel the servo stopped selling, or a
 * servo that closed. Drop it once a feed has gone two days without it, rather
 * than on the first miss, so one partial response cannot blank a state.
 */
export async function pruneFuel(env: Env, source: string, now: number): Promise<void> {
  await env.DB.prepare(
    `DELETE FROM fuel_prices
      WHERE seen_at < ?
        AND station_id IN (SELECT id FROM fuel_stations WHERE source = ?)`,
  )
    .bind(now - 2 * 86_400_000, source)
    .run();
}

export interface FuelRow {
  id: string;
  name: string;
  brand: string | null;
  address: string | null;
  state: string;
  lat: number;
  lon: number;
  osm_hours: string | null;
  amenities: string | null;
  fuel: FuelType;
  price: number;
  available: number;
  updated_at: number;
}

export function parseAmenities(raw: string | null): Amenity[] {
  if (!raw) return [];
  return raw
    .split(',')
    .filter((a): a is Amenity => (AMENITIES as readonly string[]).includes(a));
}

export async function queryFuel(env: Env, bbox: BBox, fuel: FuelType): Promise<FuelRow[]> {
  const result = await env.DB.prepare(
    `SELECT s.id, s.name, s.brand, s.address, s.state, s.lat, s.lon, s.osm_hours, s.amenities,
            p.fuel, p.price, p.available, p.updated_at
       FROM fuel_prices p JOIN fuel_stations s ON s.id = p.station_id
      WHERE p.fuel = ?
        AND s.lat BETWEEN ? AND ? AND s.lon BETWEEN ? AND ?`,
  )
    .bind(fuel, bbox.minLat, bbox.maxLat, bbox.minLon, bbox.maxLon)
    .all<FuelRow>();
  return result.results ?? [];
}

export async function fuelBrands(env: Env): Promise<Array<{ brand: string; stations: number }>> {
  const result = await env.DB.prepare(
    `SELECT brand, COUNT(*) AS stations FROM fuel_stations
      WHERE brand IS NOT NULL GROUP BY brand ORDER BY stations DESC`,
  ).all<{ brand: string; stations: number }>();
  return result.results ?? [];
}

export async function allFuelStations(
  env: Env,
): Promise<Array<{ id: string; lat: number; lon: number }>> {
  const result = await env.DB.prepare('SELECT id, lat, lon FROM fuel_stations').all<{
    id: string;
    lat: number;
    lon: number;
  }>();
  return result.results ?? [];
}

export async function writeOsmMatches(env: Env, matches: Map<string, OsmFuel>): Promise<void> {
  const entries = [...matches.entries()];
  for (const batch of chunked(entries)) {
    await env.DB.batch(
      batch.map(([id, o]) =>
        env.DB.prepare('UPDATE fuel_stations SET osm_hours = ?, amenities = ? WHERE id = ?').bind(
          o.hours,
          o.amenities.join(',') || null,
          id,
        ),
      ),
    );
  }
}
