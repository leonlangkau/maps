import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  corridorCells,
  decodePolyline,
  detourKmFor,
  inCorridor,
  rankAlongRoute,
  type Candidate,
  type RankOptions,
} from '../src/fuel/corridor';
import { isOpenAt } from '../src/fuel/hours';
import { amenitiesFromTags, matchOsm, parseOverpass } from '../src/fuel/osm';
import { nswRequestTimestamp, parseNsw } from '../src/fuel/sources/nsw';
import { parseQld } from '../src/fuel/sources/qld';
import { parseVic } from '../src/fuel/sources/vic';
import { parseWaRss } from '../src/fuel/sources/wa';
import { parseDmy, zonedParts } from '../src/fuel/time';
import { parseFuelQuery } from '../src/routes/fuel';
import { parseAvoid, parseVia } from '../src/routes/route';
import { mapboxProvider } from '../src/routing/mapbox';

const NOW = Date.UTC(2026, 11, 10, 1, 0, 0); // Thu 10 Dec 2026, 12:00 in Melbourne

// A straight road heading east along latitude -37.8, about 44 km long.
const ROUTE = [
  { lat: -37.8, lon: 144.9 },
  { lat: -37.8, lon: 145.4 },
];

function candidate(over: Partial<Candidate>): Candidate {
  return {
    id: 'VIC:1',
    name: 'Servo',
    brand: 'Shell',
    address: null,
    state: 'VIC',
    lat: -37.8,
    lon: 145.0,
    fuel: 'P95',
    price: 200,
    available: true,
    priceUpdatedAt: NOW - 3_600_000,
    openNow: null,
    hours: null,
    amenities: [],
    ...over,
  };
}

const OPTS: RankOptions = {
  maxDetourKm: 5,
  fillLitres: 50,
  litresPer100km: 10.5,
  valuePerHour: 0,
  withinKm: null,
  brands: [],
  excludeBrands: [],
  openNow: false,
  amenities: [],
  maxAgeHours: null,
  limit: 10,
  now: NOW,
};

// ~1 km of latitude.
const KM_LAT = 1 / 110.54;

describe('rankAlongRoute', () => {
  it('counts the detour, so a cheap servo far off the road can lose', () => {
    const onRoad = candidate({ id: 'a', price: 200 });
    // 1.5 c/L cheaper but 1.5 km off the road: 4.2 km round trip at 10.5 L/100 km.
    const offRoad = candidate({ id: 'b', price: 198.5, lat: -37.8 - 1.5 * KM_LAT, lon: 145.1 });
    const { stations } = rankAlongRoute(ROUTE, [offRoad, onRoad], OPTS);
    expect(stations.map((s) => s.id)).toEqual(['a', 'b']);
    expect(stations[0]!.detourKm).toBe(0);
    expect(stations[1]!.detourKm).toBeCloseTo(4.2, 1);
  });

  it('prefers a much cheaper servo even with a detour', () => {
    const onRoad = candidate({ id: 'a', price: 210 });
    const offRoad = candidate({ id: 'b', price: 195, lat: -37.8 - 1 * KM_LAT, lon: 145.1 });
    const { stations } = rankAlongRoute(ROUTE, [onRoad, offRoad], OPTS);
    expect(stations[0]!.id).toBe('b');
    expect(stations[0]!.savings).toBeGreaterThan(0);
  });

  it('drops servos beyond the detour budget', () => {
    const far = candidate({ id: 'far', lat: -37.8 - 3 * KM_LAT });
    const { stations, considered } = rankAlongRoute(ROUTE, [far], { ...OPTS, maxDetourKm: 3 });
    expect(stations).toHaveLength(0);
    expect(considered).toBe(0);
  });

  it('measures distance along the route', () => {
    const { stations } = rankAlongRoute(ROUTE, [candidate({ lon: 145.15 })], OPTS);
    // 0.25 degrees of longitude at 37.8 S is about 22 km.
    expect(stations[0]!.alongKm).toBeGreaterThan(21);
    expect(stations[0]!.alongKm).toBeLessThan(23);
  });

  it('applies the within-km, brand, amenity, open-now and age filters', () => {
    const list = [
      candidate({ id: 'late', lon: 145.35 }),
      candidate({ id: 'bp', brand: 'BP' }),
      candidate({ id: 'loo', amenities: ['toilets'] }),
      candidate({ id: 'shut', openNow: false }),
      candidate({ id: 'old', priceUpdatedAt: NOW - 100 * 3_600_000 }),
    ];
    const ids = (o: Partial<RankOptions>) =>
      rankAlongRoute(ROUTE, list, { ...OPTS, ...o }).stations.map((s) => s.id).sort();

    expect(ids({ withinKm: 20 })).not.toContain('late');
    expect(ids({ brands: ['bp'] })).toEqual(['bp']);
    expect(ids({ excludeBrands: ['Shell'] })).toEqual(['bp']);
    expect(ids({ amenities: ['toilets'] })).toEqual(['loo']);
    expect(ids({ openNow: true })).not.toContain('shut');
    // Unknown hours are not hidden by open-now.
    expect(ids({ openNow: true })).toContain('bp');
    expect(ids({ maxAgeHours: 48 })).not.toContain('old');
  });

  it('skips fuel the servo has marked unavailable', () => {
    const { stations } = rankAlongRoute(ROUTE, [candidate({ available: false })], OPTS);
    expect(stations).toHaveLength(0);
  });

  it('works for a single point (fuel near me)', () => {
    const here = [{ lat: -37.8, lon: 145.0 }];
    const { stations } = rankAlongRoute(here, [candidate({ lat: -37.8 + 0.5 * KM_LAT })], OPTS);
    expect(stations[0]!.offRouteM).toBeGreaterThan(400);
    expect(stations[0]!.offRouteM).toBeLessThan(600);
  });
});

describe('corridor helpers', () => {
  it('treats a servo on the line as no detour', () => {
    expect(detourKmFor(40)).toBe(0);
    expect(detourKmFor(1000)).toBeCloseTo(2.8);
  });

  it('keeps servos near the route and drops ones across town', () => {
    const cells = corridorCells(ROUTE, 1000);
    expect(inCorridor(cells, { lat: -37.8, lon: 144.9 })).toBe(true);
    expect(inCorridor(cells, { lat: -38.3, lon: 145.0 })).toBe(false);
  });

  it('decodes a precision-6 polyline', () => {
    // [(38.5, -120.2), (40.7, -120.95), (43.252, -126.453)] at precision 6.
    const pts = decodePolyline('_izlhA~rlgdF_{geC~ywl@_kwzCn`{nI', 6);
    expect(pts).toHaveLength(3);
    expect(pts[0]!.lat).toBeCloseTo(38.5);
    expect(pts[2]!.lon).toBeCloseTo(-126.453);
  });
});

describe('opening hours', () => {
  it('reads the common forms', () => {
    expect(isOpenAt('24/7', 3, 200)).toBe(true);
    const spec = 'Mo-Fr 06:00-22:00; Sa,Su 07:00-21:00';
    expect(isOpenAt(spec, 0, 5 * 60)).toBe(false);
    expect(isOpenAt(spec, 0, 6 * 60)).toBe(true);
    expect(isOpenAt(spec, 5, 6 * 60 + 30)).toBe(false);
    expect(isOpenAt(spec, 6, 20 * 60)).toBe(true);
  });

  it('carries an overnight span into the next morning', () => {
    const spec = 'Mo-Su 05:00-01:00';
    expect(isOpenAt(spec, 2, 30)).toBe(true); // 00:30
    expect(isOpenAt(spec, 2, 90)).toBe(false); // 01:30
  });

  it('lets a later rule override a day', () => {
    expect(isOpenAt('Mo-Su 06:00-22:00; Su off', 6, 12 * 60)).toBe(false);
  });

  it('returns unknown for what it cannot read', () => {
    expect(isOpenAt(null, 0, 0)).toBeNull();
    expect(isOpenAt('sunrise-sunset', 0, 0)).toBeNull();
  });
});

describe('time helpers', () => {
  it('finds Melbourne wall-clock time in daylight saving', () => {
    const p = zonedParts(NOW, 'Australia/Melbourne');
    expect(p.hour).toBe(12);
    expect(p.weekday).toBe(3); // Thursday
  });

  it('parses NSW local timestamps', () => {
    const t = parseDmy('10/12/2026 12:00:00', 'Australia/Sydney');
    expect(t).toBe(NOW);
  });

  it('formats the NSW request timestamp in 12-hour UTC', () => {
    expect(nswRequestTimestamp(NOW)).toBe('10/12/2026 01:00:00 AM');
  });
});

describe('feed parsers', () => {
  it('parses Victoria', () => {
    const { stations, prices } = parseVic(
      [
        {
          fuelStation: {
            id: 'abc',
            name: 'Shell Coles Express Kew',
            brandId: 7,
            address: '1 High St',
            location: { latitude: -37.8, longitude: 145.03 },
          },
          fuelPrices: [
            { fuelType: 'P95', price: 205.9, isAvailable: true, updatedAt: '2026-12-09T01:00:00Z' },
            { fuelType: 'P98', price: null, isAvailable: false },
            { fuelType: 'XXX', price: 100 },
          ],
        },
      ],
      new Map([['7', 'Shell']]),
      NOW,
    );
    expect(stations[0]).toMatchObject({ id: 'VIC:abc', brand: 'Shell', state: 'VIC' });
    expect(prices).toEqual([
      expect.objectContaining({ fuel: 'P95', price: 205.9, updatedAt: Date.parse('2026-12-09T01:00:00Z') }),
    ]);
  });

  it('parses NSW and TAS, mapping DL to DSL', () => {
    const { stations, prices } = parseNsw(
      [
        { code: 11, brand: 'Ampol', name: 'Ampol Foodary', state: 'NSW', location: { latitude: -33.9, longitude: 151.1 } },
        { code: 11, brand: 'Puma', name: 'Puma Hobart', state: 'TAS', location: { latitude: -42.9, longitude: 147.3 } },
      ],
      [
        { stationcode: 11, state: 'NSW', fueltype: 'DL', price: 189.9, lastupdated: '10/12/2026 12:00:00' },
        { stationcode: 11, state: 'TAS', fueltype: 'P95', price: 215.0 },
        { stationcode: 99, state: 'NSW', fueltype: 'P95', price: 200 },
        { stationcode: 11, state: 'NSW', fueltype: 'EV', price: 50 },
      ],
      NOW,
    );
    expect(stations.map((s) => s.id)).toEqual(['NSW:11', 'TAS:11']);
    expect(prices).toHaveLength(2);
    expect(prices[0]).toMatchObject({ stationId: 'NSW:11', fuel: 'DSL', updatedAt: NOW });
    expect(prices[1]).toMatchObject({ stationId: 'TAS:11', fuel: 'P95' });
  });

  it('parses Queensland tenths of a cent and drops 9999', () => {
    const { stations, prices } = parseQld(
      [{ S: 5, N: 'Puma Gympie', B: 3, A: '2 Main St', Lat: -26.19, Lng: 152.66 }],
      [
        { SiteId: 5, FuelId: 5, Price: 1999, TransactionDateUtc: '2026-12-10T00:30:00' },
        { SiteId: 5, FuelId: 8, Price: 9999 },
        { SiteId: 6, FuelId: 5, Price: 1899 },
      ],
      new Map([[3, 'Puma']]),
      NOW,
    );
    expect(stations[0]).toMatchObject({ id: 'QLD:5', brand: 'Puma' });
    expect(prices).toEqual([
      expect.objectContaining({ fuel: 'P95', price: 199.9, updatedAt: Date.parse('2026-12-10T00:30:00Z') }),
    ]);
  });

  it('parses the WA FuelWatch RSS', () => {
    const xml = `<?xml version="1.0"?><rss><channel>
      <item><title>185.9: Caltex Woolworths Bunbury</title><brand>Caltex Woolworths</brand>
      <date>2026-12-10</date><price>185.9</price><trading-name>Caltex Woolworths Bunbury</trading-name>
      <location>BUNBURY</location><address>1 Blair St</address>
      <latitude>-33.33</latitude><longitude>115.64</longitude></item>
      <item><title>bad</title><price>abc</price><latitude>-33</latitude><longitude>115</longitude></item>
    </channel></rss>`;
    const { stations, prices } = parseWaRss(xml, 'U91', NOW);
    expect(stations).toHaveLength(1);
    expect(stations[0]).toMatchObject({
      id: 'WA:-33.33000,115.64000',
      address: '1 Blair St, BUNBURY',
      brand: 'Caltex Woolworths',
    });
    expect(prices[0]).toMatchObject({ fuel: 'U91', price: 185.9 });
    // 6 am Perth on the trading day.
    expect(prices[0]!.updatedAt).toBe(Date.UTC(2026, 11, 9, 22, 0, 0));
  });
});

describe('OpenStreetMap match', () => {
  it('reads amenities from tags', () => {
    expect(
      amenitiesFromTags({ toilets: 'yes', shop: 'convenience', compressed_air: 'yes', atm: 'no' }),
    ).toEqual(['toilets', 'shop', 'air']);
  });

  it('pairs a station with the nearest OSM servo inside 120 m only', () => {
    const osm = parseOverpass([
      { lat: -37.8, lon: 145.0005, tags: { opening_hours: '24/7', toilets: 'yes' } },
      { center: { lat: -37.9, lon: 145.0 }, tags: { opening_hours: 'Mo-Su 06:00-22:00' } },
    ]);
    const m = matchOsm(
      [
        { id: 'near', lat: -37.8, lon: 145.0 },
        { id: 'far', lat: -37.85, lon: 145.0 },
      ],
      osm,
    );
    expect(m.get('near')?.hours).toBe('24/7');
    expect(m.has('far')).toBe(false);
  });
});

describe('request parsing', () => {
  it('defaults to P95 and clamps silly numbers', () => {
    const q = parseFuelQuery({ maxDetourKm: 999, brands: 'Shell, BP', openNow: 'true' });
    expect(q).toMatchObject({ fuel: 'P95', maxDetourKm: 30, brands: ['Shell', 'BP'], openNow: true });
  });

  it('rejects an unknown fuel', () => {
    expect(typeof parseFuelQuery({ fuel: 'JET' })).toBe('string');
  });

  it('parses avoid and via', () => {
    expect(parseAvoid('tolls,motorways,nonsense')).toEqual(['tolls', 'motorways']);
    expect(parseVia('145.0,-37.8;145.1,-37.9')).toHaveLength(2);
    expect(parseVia('nope')).toBeNull();
  });
});

describe('routing preferences', () => {
  afterEach(() => vi.unstubAllGlobals());

  it('sends exclusions and a fuel stop to Mapbox', async () => {
    const seen: string[] = [];
    vi.stubGlobal('fetch', async (url: string) => {
      seen.push(url);
      return new Response(JSON.stringify({ routes: [] }));
    });
    await mapboxProvider('tok').route(
      { lat: -37.8, lon: 144.9 },
      { lat: -38.1, lon: 145.3 },
      { avoid: ['tolls', 'motorways'], via: [{ lat: -37.9, lon: 145.0 }] },
    );
    expect(seen[0]).toContain('144.9,-37.8;145,-37.9;145.3,-38.1');
    expect(seen[0]).toContain('exclude=toll,motorway');
    expect(seen[0]).toContain('alternatives=false');
  });
});
