import { fetchWithTimeout } from '../../lib/http';
import type { Env } from '../../lib/types';
import { stateEnabled } from '../../sources/common';
import { STATE_TZ, parseDmy } from '../time';
import {
  fuelEnv,
  plausiblePrice,
  type FuelFeed,
  type FuelPrice,
  type FuelStation,
  type FuelType,
} from '../types';

/**
 * NSW FuelCheck, v2 (NSW and Tasmania), from api.nsw.gov.au.
 *
 * OAuth client credentials: the key and secret buy a token that lasts about
 * twelve hours, which is cached in KV for eleven. The free plan is 2,500 calls a
 * month, so this pulls the full price list once an hour (about 750 calls a
 * month including tokens) rather than anything cleverer.
 */
const BASE = 'https://api.onegov.nsw.gov.au';
const TOKEN_KEY = 'fuel:nsw-token';

const FUEL_MAP: Record<string, FuelType> = {
  U91: 'U91',
  E10: 'E10',
  P95: 'P95',
  P98: 'P98',
  DL: 'DSL',
  PDL: 'PDSL',
  LPG: 'LPG',
  E85: 'E85',
};

interface NswStation {
  stationid?: string | number;
  code?: string | number;
  brand?: string;
  name?: string;
  address?: string;
  state?: string;
  location?: { latitude?: number; longitude?: number };
}

interface NswPrice {
  stationcode?: string | number;
  state?: string;
  fueltype?: string;
  price?: number;
  lastupdated?: string;
}

/** "dd/MM/yyyy hh:mm:ss AM", in UTC, which is what the gateway asks for. */
export function nswRequestTimestamp(now: number): string {
  const d = new Date(now);
  const pad = (n: number) => String(n).padStart(2, '0');
  const h = d.getUTCHours();
  const h12 = h % 12 === 0 ? 12 : h % 12;
  return (
    `${pad(d.getUTCDate())}/${pad(d.getUTCMonth() + 1)}/${d.getUTCFullYear()} ` +
    `${pad(h12)}:${pad(d.getUTCMinutes())}:${pad(d.getUTCSeconds())} ${h < 12 ? 'AM' : 'PM'}`
  );
}

async function accessToken(env: Env): Promise<string> {
  const cached = await env.CACHE.get(TOKEN_KEY);
  if (cached) return cached;

  const { NSW_FUEL_API_KEY: key, NSW_FUEL_API_SECRET: secret } = fuelEnv(env);
  const res = await fetchWithTimeout(
    `${BASE}/oauth/client_credential/accesstoken?grant_type=client_credentials`,
    { headers: { authorization: `Basic ${btoa(`${key}:${secret}`)}`, accept: 'application/json' } },
    10000,
  );
  if (!res.ok) throw new Error(`nsw fuel token HTTP ${res.status}`);
  const body = (await res.json()) as { access_token?: string };
  if (!body.access_token) throw new Error('nsw fuel token missing from response');
  await env.CACHE.put(TOKEN_KEY, body.access_token, { expirationTtl: 11 * 3600 });
  return body.access_token;
}

export const nswFuel: FuelFeed = {
  id: 'fuel_nsw',
  label: 'NSW FuelCheck (NSW and TAS)',
  state: 'NSW',
  delayHours: 0,

  enabled(env) {
    const f = fuelEnv(env);
    return (
      Boolean(f.NSW_FUEL_API_KEY && f.NSW_FUEL_API_SECRET) &&
      (stateEnabled(env, 'NSW') || stateEnabled(env, 'TAS'))
    );
  },

  async fetch(env, now) {
    const token = await accessToken(env);
    const res = await fetchWithTimeout(
      `${BASE}/FuelPriceCheck/v2/fuel/prices`,
      {
        headers: {
          accept: 'application/json',
          'content-type': 'application/json; charset=utf-8',
          apikey: fuelEnv(env).NSW_FUEL_API_KEY!,
          authorization: `Bearer ${token}`,
          transactionid: crypto.randomUUID(),
          requesttimestamp: nswRequestTimestamp(now),
        },
      },
      25000,
    );
    if (res.status === 401) {
      // Token revoked early; the next run fetches a fresh one.
      await env.CACHE.delete(TOKEN_KEY);
    }
    if (!res.ok) throw new Error(`nsw fuel HTTP ${res.status}`);
    const body = (await res.json()) as { stations?: NswStation[]; prices?: NswPrice[] };
    return parseNsw(body.stations ?? [], body.prices ?? [], now);
  },
};

export function parseNsw(
  rawStations: NswStation[],
  rawPrices: NswPrice[],
  now: number,
): { stations: FuelStation[]; prices: FuelPrice[] } {
  const stations: FuelStation[] = [];
  const idByCode = new Map<string, { id: string; state: string }>();

  for (const s of rawStations) {
    const lat = s.location?.latitude;
    const lon = s.location?.longitude;
    if (s.code == null || typeof lat !== 'number' || typeof lon !== 'number') continue;
    const state = (s.state ?? 'NSW').toUpperCase();
    const id = `${state}:${s.code}`;
    idByCode.set(`${state}:${s.code}`, { id, state });
    // v1 rows carry no state; fall back to NSW so prices still join.
    if (!idByCode.has(`NSW:${s.code}`)) idByCode.set(`NSW:${s.code}`, { id, state });
    stations.push({
      id,
      source: 'fuel_nsw',
      state,
      name: s.name ?? s.brand ?? 'Service station',
      brand: s.brand ?? null,
      address: s.address ?? null,
      lat,
      lon,
      updatedAt: now,
    });
  }

  const prices: FuelPrice[] = [];
  for (const p of rawPrices) {
    const fuel = p.fueltype ? FUEL_MAP[p.fueltype.toUpperCase()] : undefined;
    if (!fuel || p.stationcode == null) continue;
    if (typeof p.price !== 'number' || !plausiblePrice(p.price)) continue;
    const state = (p.state ?? 'NSW').toUpperCase();
    const station = idByCode.get(`${state}:${p.stationcode}`);
    if (!station) continue;
    const updated = parseDmy(p.lastupdated, STATE_TZ[station.state] ?? 'Australia/Sydney');
    prices.push({
      stationId: station.id,
      fuel,
      price: p.price,
      available: true,
      updatedAt: Number.isFinite(updated) ? updated : now,
    });
  }

  return { stations, prices };
}
