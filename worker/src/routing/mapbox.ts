import { fetchWithTimeout } from '../lib/http';
import type {
  PlaceResult,
  RouteLeg,
  RouteOption,
  RouteResult,
  RouteStep,
  RouteOptions,
  RoutingProvider,
  Waypoint,
} from './types';

const MAPBOX_EXCLUDE: Record<string, string> = {
  tolls: 'toll',
  motorways: 'motorway',
  ferries: 'ferry',
};

interface MapboxStep {
  distance?: number;
  duration?: number;
  name?: string;
  maneuver?: { instruction?: string; modifier?: string };
}

interface MapboxLeg {
  distance?: number;
  duration?: number;
  steps?: MapboxStep[];
  annotation?: {
    congestion?: string[];
    duration?: number[];
    speed?: number[];
  };
}

interface MapboxRoute {
  distance?: number;
  duration?: number;
  duration_typical?: number;
  geometry?: string;
  legs?: MapboxLeg[];
}

/** Mapbox occasionally emits nulls in the congestion array; normalise them. */
const CONGESTION_LEVELS = new Set(['low', 'moderate', 'heavy', 'severe']);

function toCongestion(raw: string[] | undefined): string[] {
  if (!raw) return [];
  return raw.map((level) =>
    typeof level === 'string' && CONGESTION_LEVELS.has(level) ? level : 'unknown',
  );
}

function toStep(step: MapboxStep): RouteStep {
  return {
    instruction: step.maneuver?.instruction ?? '',
    distanceM: step.distance ?? 0,
    durationS: step.duration ?? 0,
    modifier: step.maneuver?.modifier ?? null,
    name: step.name && step.name.length > 0 ? step.name : null,
  };
}

function toLeg(leg: MapboxLeg): RouteLeg {
  return {
    distanceM: leg.distance ?? 0,
    durationS: leg.duration ?? 0,
    steps: (leg.steps ?? []).map(toStep),
    congestion: toCongestion(leg.annotation?.congestion),
  };
}

function toRoute(route: MapboxRoute): RouteOption {
  return {
    distanceM: route.distance ?? 0,
    durationS: route.duration ?? 0,
    // duration_typical is what the trip usually takes at this time of day.
    // Falling back to the live duration means "no delay" rather than a
    // nonsensical negative one when Mapbox omits it.
    durationFreeFlowS: route.duration_typical ?? route.duration ?? 0,
    geometry: route.geometry ?? '',
    legs: (route.legs ?? []).map(toLeg),
  };
}

export function mapboxProvider(token: string): RoutingProvider {
  return {
    id: 'mapbox',

    async route(from: Waypoint, to: Waypoint, options: RouteOptions = {}) {
      const via = options.via ?? [];
      const coords = [from, ...via, to].map((p) => `${p.lon},${p.lat}`).join(';');
      const exclude = (options.avoid ?? [])
        .map((a) => MAPBOX_EXCLUDE[a])
        .filter(Boolean)
        .join(',');
      const url =
        `https://api.mapbox.com/directions/v5/mapbox/driving-traffic/${coords}` +
        `?access_token=${encodeURIComponent(token)}` +
        // Alternatives only make sense between two points; with a fuel stop in
        // the middle the driver has already chosen the shape of the trip.
        `&geometries=polyline6&overview=full&steps=true&alternatives=${via.length === 0}` +
        (exclude ? `&exclude=${exclude}` : '') +
        // congestion paints the line; duration_typical is what the same trip
        // usually takes, which is how we work out what traffic is costing.
        `&annotations=congestion,duration,speed&language=en&voice_units=metric`;

      const res = await fetchWithTimeout(url, { headers: { Accept: 'application/json' } }, 10000);
      if (!res.ok) {
        throw new Error(`mapbox directions HTTP ${res.status}`);
      }
      const body = (await res.json()) as { routes?: MapboxRoute[] };
      return {
        provider: 'mapbox',
        routes: (body.routes ?? []).map(toRoute),
      } satisfies RouteResult;
    },

    async search(query: string, near: Waypoint | null) {
      const proximity = near ? `&proximity=${near.lon},${near.lat}` : '';
      const url =
        `https://api.mapbox.com/search/geocode/v6/forward` +
        `?q=${encodeURIComponent(query)}&country=au&limit=8&language=en` +
        `${proximity}&access_token=${encodeURIComponent(token)}`;

      const res = await fetchWithTimeout(url, { headers: { Accept: 'application/json' } }, 8000);
      if (!res.ok) throw new Error(`mapbox geocode HTTP ${res.status}`);

      const body = (await res.json()) as {
        features?: Array<{
          properties?: {
            name?: string;
            full_address?: string;
            place_formatted?: string;
            coordinates?: { latitude?: number; longitude?: number };
          };
        }>;
      };

      const out: PlaceResult[] = [];
      for (const feature of body.features ?? []) {
        const props = feature.properties ?? {};
        const lat = props.coordinates?.latitude;
        const lon = props.coordinates?.longitude;
        if (typeof lat !== 'number' || typeof lon !== 'number') continue;
        out.push({
          name: props.name ?? props.full_address ?? 'Unnamed place',
          address: props.full_address ?? props.place_formatted ?? null,
          lat,
          lon,
        });
      }
      return out;
    },
  };
}
