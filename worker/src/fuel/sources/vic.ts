import { fetchWithTimeout } from '../../lib/http';
import { stateEnabled } from '../../sources/common';
import {
  fuelEnv,
  isFuelType,
  plausiblePrice,
  type FuelFeed,
  type FuelPrice,
  type FuelStation,
} from '../types';

/**
 * Victoria's Fair Fuel Open Data API (Servo Saver), run by Service Victoria.
 *
 * Free, but you apply for a consumer id first. Two things to know:
 *   - prices are published 24 hours after the retailer submits them, by design;
 *   - the documented limit is 10 requests a minute, and the WAF can lock you out
 *     for up to ten minutes if you burst, so this makes exactly two calls a run.
 *
 * Attribution to Service Victoria is a licence condition; the app shows it.
 */
const BASE = 'https://api.fuel.service.vic.gov.au/open-data/v1';

interface VicPriceDetail {
  fuelStation?: {
    id?: string | number;
    name?: string;
    brandId?: string | number;
    address?: string;
    location?: { latitude?: number; longitude?: number };
  };
  fuelPrices?: Array<{
    fuelType?: string;
    price?: number | null;
    isAvailable?: boolean;
    updatedAt?: string;
  }>;
  updatedAt?: string;
}

function headers(consumerId: string): Record<string, string> {
  return {
    accept: 'application/json',
    'user-agent': 'radar-au/1.0',
    'x-consumer-id': consumerId,
    // Must be a fresh UUID v4 per request.
    'x-transactionid': crypto.randomUUID(),
  };
}

export const vicFuel: FuelFeed = {
  id: 'fuel_vic',
  label: 'Service Victoria Fair Fuel (24 h delayed)',
  state: 'VIC',
  delayHours: 24,

  enabled(env) {
    return Boolean(fuelEnv(env).VIC_FUEL_CONSUMER_ID) && stateEnabled(env, 'VIC');
  },

  async fetch(env, now) {
    const consumerId = fuelEnv(env).VIC_FUEL_CONSUMER_ID!;

    const brandsRes = await fetchWithTimeout(
      `${BASE}/fuel/reference-data/brands`,
      { headers: headers(consumerId) },
      15000,
    );
    const brandNames = new Map<string, string>();
    if (brandsRes.ok) {
      const body = (await brandsRes.json()) as {
        brands?: Array<{ id?: string | number; name?: string }>;
      };
      for (const b of body.brands ?? []) {
        if (b.id != null && b.name) brandNames.set(String(b.id), b.name);
      }
    }
    // A brands failure is cosmetic; the prices are what matter.

    const res = await fetchWithTimeout(
      `${BASE}/fuel/prices`,
      { headers: headers(consumerId) },
      20000,
    );
    if (!res.ok) throw new Error(`vic fuel HTTP ${res.status}`);
    const body = (await res.json()) as { fuelPriceDetails?: VicPriceDetail[] };
    return parseVic(body.fuelPriceDetails ?? [], brandNames, now);
  },
};

export function parseVic(
  details: VicPriceDetail[],
  brandNames: Map<string, string>,
  now: number,
): { stations: FuelStation[]; prices: FuelPrice[] } {
  const stations: FuelStation[] = [];
  const prices: FuelPrice[] = [];

  for (const d of details) {
    const s = d.fuelStation;
    const lat = s?.location?.latitude;
    const lon = s?.location?.longitude;
    if (!s || s.id == null || typeof lat !== 'number' || typeof lon !== 'number') continue;

    const id = `VIC:${s.id}`;
    const brand = s.brandId != null ? brandNames.get(String(s.brandId)) ?? null : null;
    stations.push({
      id,
      source: 'fuel_vic',
      state: 'VIC',
      name: s.name ?? brand ?? 'Service station',
      brand,
      address: s.address ?? null,
      lat,
      lon,
      updatedAt: now,
    });

    for (const p of d.fuelPrices ?? []) {
      if (!isFuelType(p.fuelType)) continue;
      if (typeof p.price !== 'number' || !plausiblePrice(p.price)) continue;
      const updated = p.updatedAt ? Date.parse(p.updatedAt) : NaN;
      prices.push({
        stationId: id,
        fuel: p.fuelType,
        price: p.price,
        available: p.isAvailable !== false,
        updatedAt: Number.isFinite(updated) ? updated : now,
      });
    }
  }

  return { stations, prices };
}
