import { fetchWithTimeout } from '../../lib/http';
import { stateEnabled } from '../../sources/common';
import { STATE_TZ, zonedToEpoch } from '../time';
import {
  fuelEnv,
  plausiblePrice,
  type FuelFeed,
  type FuelPrice,
  type FuelStation,
  type FuelType,
} from '../types';

/**
 * WA FuelWatch's public RSS feed. No key. WA law fixes each servo's price for
 * 24 hours from 6 am, so "today" is exact rather than an estimate.
 *
 * One request per product. With no Region the feed covers metro Perth; set
 * WA_FUEL_REGIONS to a comma list of FuelWatch region ids to add country areas.
 * Items carry no station id, so one is made from the rounded position.
 */
const FEED = 'https://www.fuelwatch.wa.gov.au/fuelwatch/fuelWatchRSS';

const PRODUCTS: Array<[number, FuelType]> = [
  [1, 'U91'],
  [2, 'P95'],
  [6, 'P98'],
  [4, 'DSL'],
  [11, 'PDSL'],
  [5, 'LPG'],
  [10, 'E85'],
];

function tag(item: string, name: string): string | null {
  const m = new RegExp(`<${name}>([\\s\\S]*?)</${name}>`).exec(item);
  if (!m) return null;
  const text = m[1]!
    .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
    .replace(/&amp;/g, '&')
    .replace(/&apos;|&#39;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .trim();
  return text === '' ? null : text;
}

export function parseWaRss(
  xml: string,
  fuel: FuelType,
  now: number,
): { stations: FuelStation[]; prices: FuelPrice[] } {
  const stations: FuelStation[] = [];
  const prices: FuelPrice[] = [];

  for (const m of xml.matchAll(/<item>([\s\S]*?)<\/item>/g)) {
    const item = m[1]!;
    const lat = Number(tag(item, 'latitude'));
    const lon = Number(tag(item, 'longitude'));
    const price = Number(tag(item, 'price'));
    if (!Number.isFinite(lat) || !Number.isFinite(lon) || lat === 0) continue;
    if (!plausiblePrice(price)) continue;

    const id = `WA:${lat.toFixed(5)},${lon.toFixed(5)}`;
    const brand = tag(item, 'brand');
    const street = tag(item, 'address');
    const suburb = tag(item, 'location');
    stations.push({
      id,
      source: 'fuel_wa',
      state: 'WA',
      name: tag(item, 'trading-name') ?? brand ?? 'Service station',
      brand,
      address: [street, suburb].filter(Boolean).join(', ') || null,
      lat,
      lon,
      updatedAt: now,
    });

    // The date is the trading day; the price took effect at 6 am Perth time.
    const date = /^(\d{4})-(\d{2})-(\d{2})/.exec(tag(item, 'date') ?? '');
    const updated = date
      ? zonedToEpoch(Number(date[1]), Number(date[2]), Number(date[3]), 6, 0, 0, STATE_TZ.WA!)
      : now;
    prices.push({ stationId: id, fuel, price, available: true, updatedAt: updated });
  }

  return { stations, prices };
}

export const waFuel: FuelFeed = {
  id: 'fuel_wa',
  label: 'WA FuelWatch',
  state: 'WA',
  delayHours: 0,

  enabled(env) {
    return fuelEnv(env).WA_FUEL_ENABLED !== 'false' && stateEnabled(env, 'WA');
  },

  async fetch(env, now) {
    const regions = ((env as unknown as { WA_FUEL_REGIONS?: string }).WA_FUEL_REGIONS ?? '')
      .split(',')
      .map((r) => r.trim())
      .filter((r) => /^\d+$/.test(r));
    const areas = ['', ...regions.map((r) => `&Region=${r}`)];

    const byStation = new Map<string, FuelStation>();
    const prices: FuelPrice[] = [];
    let failures = 0;

    for (const [product, fuel] of PRODUCTS) {
      for (const area of areas) {
        const res = await fetchWithTimeout(
          `${FEED}?Product=${product}${area}`,
          // FuelWatch turns away requests with no browser-like user agent.
          { headers: { 'user-agent': 'Mozilla/5.0 (compatible; radar-au/1.0)' } },
          15000,
        );
        if (!res.ok) {
          failures++;
          continue;
        }
        const parsed = parseWaRss(await res.text(), fuel, now);
        for (const s of parsed.stations) byStation.set(s.id, s);
        prices.push(...parsed.prices);
      }
    }

    if (failures > 0 && prices.length === 0) throw new Error('wa fuelwatch: every request failed');
    return { stations: [...byStation.values()], prices };
  },
};
