import { fetchWithTimeout } from '../../lib/http';
import { stateEnabled } from '../../sources/common';
import {
  fuelEnv,
  plausiblePrice,
  type FuelFeed,
  type FuelPrice,
  type FuelStation,
  type FuelType,
} from '../types';

/**
 * Queensland's Fuel Price Reporting scheme, through its data-consumer API.
 * Register as a data consumer at fuelpricesqld.com.au for a subscriber token.
 *
 * Region level 3, id 1 is "all of Queensland". Prices arrive in tenths of a
 * cent (1899 = 189.9 c/L) and 9999 is the scheme's "not sold here".
 */
const BASE = 'https://fppdirectapi-prod.fuelpricesqld.com.au';
const REGION = 'countryId=21&geoRegionLevel=3&geoRegionId=1';

const FUEL_BY_ID: Record<number, FuelType> = {
  2: 'U91',
  3: 'DSL',
  4: 'LPG',
  5: 'P95',
  8: 'P98',
  12: 'E10',
  14: 'PDSL',
  19: 'E85',
};

interface QldSite {
  S?: number;
  N?: string;
  A?: string;
  B?: number;
  Lat?: number;
  Lng?: number;
}

interface QldPrice {
  SiteId?: number;
  FuelId?: number;
  Price?: number;
  TransactionDateUtc?: string;
}

async function getJson<T>(path: string, token: string): Promise<T> {
  const res = await fetchWithTimeout(
    `${BASE}${path}`,
    {
      headers: {
        authorization: `FPDAPI SubscriberToken=${token}`,
        'content-type': 'application/json',
        accept: 'application/json',
      },
    },
    20000,
  );
  if (!res.ok) throw new Error(`qld fuel ${path.split('?')[0]} HTTP ${res.status}`);
  return (await res.json()) as T;
}

export const qldFuel: FuelFeed = {
  id: 'fuel_qld',
  label: 'Queensland Fuel Price Reporting',
  state: 'QLD',
  delayHours: 0,

  enabled(env) {
    return Boolean(fuelEnv(env).QLD_FUEL_TOKEN) && stateEnabled(env, 'QLD');
  },

  async fetch(env, now) {
    const token = fuelEnv(env).QLD_FUEL_TOKEN!;
    const [brands, sites, prices] = await Promise.all([
      getJson<{ Brands?: Array<{ BrandId?: number; Name?: string }> }>(
        '/Subscriber/GetCountryBrands?countryId=21',
        token,
      ).catch(() => ({ Brands: [] })),
      getJson<{ S?: QldSite[] }>(`/Subscriber/GetFullSiteDetails?${REGION}`, token),
      getJson<{ SitePrices?: QldPrice[] }>(`/Price/GetSitesPrices?${REGION}`, token),
    ]);
    const brandNames = new Map<number, string>();
    for (const b of brands.Brands ?? []) {
      if (b.BrandId != null && b.Name) brandNames.set(b.BrandId, b.Name);
    }
    return parseQld(sites.S ?? [], prices.SitePrices ?? [], brandNames, now);
  },
};

export function parseQld(
  sites: QldSite[],
  rawPrices: QldPrice[],
  brandNames: Map<number, string>,
  now: number,
): { stations: FuelStation[]; prices: FuelPrice[] } {
  const stations: FuelStation[] = [];
  const known = new Set<number>();

  for (const s of sites) {
    if (s.S == null || typeof s.Lat !== 'number' || typeof s.Lng !== 'number') continue;
    known.add(s.S);
    const brand = s.B != null ? brandNames.get(s.B) ?? null : null;
    stations.push({
      id: `QLD:${s.S}`,
      source: 'fuel_qld',
      state: 'QLD',
      name: s.N ?? brand ?? 'Service station',
      brand,
      address: s.A ?? null,
      lat: s.Lat,
      lon: s.Lng,
      updatedAt: now,
    });
  }

  const prices: FuelPrice[] = [];
  for (const p of rawPrices) {
    if (p.SiteId == null || !known.has(p.SiteId) || p.FuelId == null) continue;
    const fuel = FUEL_BY_ID[p.FuelId];
    if (!fuel || typeof p.Price !== 'number' || p.Price >= 9999) continue;
    const cents = p.Price / 10;
    if (!plausiblePrice(cents)) continue;
    // TransactionDateUtc has no zone suffix but is UTC.
    const raw = p.TransactionDateUtc;
    const updated = raw ? Date.parse(/Z|[+-]\d\d:?\d\d$/.test(raw) ? raw : `${raw}Z`) : NaN;
    prices.push({
      stationId: `QLD:${p.SiteId}`,
      fuel,
      price: cents,
      available: true,
      updatedAt: Number.isFinite(updated) ? updated : now,
    });
  }

  return { stations, prices };
}
