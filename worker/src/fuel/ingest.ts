import { recordSourceStatus } from '../lib/store';
import type { Env } from '../lib/types';
import { DEFAULT_OVERPASS, fetchOsmFuel, matchOsm } from './osm';
import { nswFuel } from './sources/nsw';
import { qldFuel } from './sources/qld';
import { vicFuel } from './sources/vic';
import { waFuel } from './sources/wa';
import { allFuelStations, pruneFuel, upsertFuel, writeOsmMatches } from './store';
import { fuelEnv, type FuelFeed } from './types';

export const FUEL_FEEDS: FuelFeed[] = [vicFuel, nswFuel, qldFuel, waFuel];

/** Hourly. Feeds are independent: a dead NSW token must not stop Victoria. */
export async function pollFuel(env: Env, now: number): Promise<void> {
  await Promise.all(
    FUEL_FEEDS.filter((f) => f.enabled(env)).map(async (feed) => {
      try {
        const { stations, prices } = await feed.fetch(env, now);
        await upsertFuel(env, stations, prices, now);
        if (prices.length > 0) await pruneFuel(env, feed.id, now);
        await recordSourceStatus(env, feed.id, true, prices.length, null, now);
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        await recordSourceStatus(env, feed.id, false, 0, message, now);
      }
    }),
  );
}

/** Nightly. Attaches OSM opening hours and amenities to every priced station. */
export async function refreshFuelAmenities(env: Env, now: number): Promise<number> {
  try {
    const [stations, osm] = await Promise.all([
      allFuelStations(env),
      fetchOsmFuel(fuelEnv(env).OVERPASS_URL || DEFAULT_OVERPASS),
    ]);
    const matches = matchOsm(stations, osm);
    await writeOsmMatches(env, matches);
    await recordSourceStatus(env, 'fuel_osm', true, matches.size, null, now);
    return matches.size;
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    await recordSourceStatus(env, 'fuel_osm', false, 0, message, now);
    return 0;
  }
}
