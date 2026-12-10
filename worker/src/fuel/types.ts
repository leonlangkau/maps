import type { Env } from '../lib/types';

/**
 * One fuel vocabulary across every state. Each feed has its own codes (NSW says
 * DL, Queensland says 3, WA says 4) and the adapters map onto these.
 */
export const FUEL_TYPES = ['U91', 'E10', 'P95', 'P98', 'DSL', 'PDSL', 'LPG', 'E85'] as const;
export type FuelType = (typeof FUEL_TYPES)[number];

export function isFuelType(v: unknown): v is FuelType {
  return typeof v === 'string' && (FUEL_TYPES as readonly string[]).includes(v);
}

export const FUEL_LABELS: Record<FuelType, string> = {
  U91: 'Unleaded 91',
  E10: 'E10',
  P95: 'Premium 95',
  P98: 'Premium 98',
  DSL: 'Diesel',
  PDSL: 'Premium diesel',
  LPG: 'LPG',
  E85: 'E85',
};

/**
 * Amenities we can tell a driver about. None of the government feeds carry
 * these; they come from OpenStreetMap tags.
 */
export const AMENITIES = ['toilets', 'shop', 'food', 'car_wash', 'air', 'atm', 'ev'] as const;
export type Amenity = (typeof AMENITIES)[number];

export interface FuelStation {
  /** "<state>:<feed id>", stable across polls. */
  id: string;
  source: string;
  state: string;
  name: string;
  brand: string | null;
  address: string | null;
  lat: number;
  lon: number;
  updatedAt: number;
}

export interface FuelPrice {
  stationId: string;
  fuel: FuelType;
  /** Cents per litre. */
  price: number;
  available: boolean;
  /** When the retailer last changed it, per the feed. */
  updatedAt: number;
}

export interface FuelSnapshot {
  stations: FuelStation[];
  prices: FuelPrice[];
}

export interface FuelFeed {
  id: string;
  label: string;
  state: string;
  /** Prices this many hours behind the pump, so the app can say so. */
  delayHours: number;
  enabled(env: Env): boolean;
  fetch(env: Env, now: number): Promise<FuelSnapshot>;
}

/**
 * A price outside this band is a typo at the retailer (1859 for 185.9) or a
 * placeholder (9999). Showing it would put a phantom 18-cent servo at the top
 * of every list.
 */
export function plausiblePrice(cents: number): boolean {
  return Number.isFinite(cents) && cents >= 80 && cents <= 450;
}

/** The secrets and vars the fuel feeds read, on top of the base Env. */
export interface FuelEnv {
  VIC_FUEL_CONSUMER_ID?: string;
  NSW_FUEL_API_KEY?: string;
  NSW_FUEL_API_SECRET?: string;
  QLD_FUEL_TOKEN?: string;
  /** "false" turns the keyless WA feed off. */
  WA_FUEL_ENABLED?: string;
  /** Overpass endpoint for the nightly OSM amenity match. */
  OVERPASS_URL?: string;
}

export function fuelEnv(env: Env): FuelEnv {
  return env as unknown as FuelEnv;
}
