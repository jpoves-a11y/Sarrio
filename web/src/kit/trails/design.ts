import { distance } from "../geo";
import type { GeoPoint, MarkedRoute } from "./data";
import type { Leg, LegFailure, LegResult, RouteProfile, SegmentInfo, TrailNetwork } from "./router";
import { defaultProfile, profileKey, TrailRouter } from "./router";

/**
 * Una ruta diseñada (port de `RouteDesign.swift`): sus puntos de paso en orden (el primero es la
 * salida), cómo se vuelve y el perfil de trazado. Se guarda así para poder editarla después.
 */

/** Ida y vuelta por el mismo camino, circular (vuelta por otro camino si lo hay) o solo ida. */
export type Ending = "sameWay" | "otherWay" | "none";
export const ENDING_TITLES: Record<Ending, string> = { sameWay: "Ida y vuelta", otherWay: "Circular", none: "Solo ida" };

/** Cómo se llega a un punto desde el anterior. */
export type LegMode = "trails" | "straight";
export type WaypointKind = "start" | "summit" | "via" | "parking";

export interface Waypoint {
  id: string;
  lat: number;
  lon: number;
  kind: WaypointKind;
  name: string | null;
  peakId: number | null;
  /** Altitud oficial (las cimas). */
  ele: number | null;
  /** Cómo se llega aquí desde el punto anterior (el primero no lo usa). */
  mode: LegMode;
}

const newId = () =>
  typeof crypto !== "undefined" && "randomUUID" in crypto ? crypto.randomUUID().toUpperCase() : Math.random().toString(36).slice(2);

export function waypoint(point: GeoPoint, kind: WaypointKind, o: { name?: string | null; peakId?: number | null; ele?: number | null; mode?: LegMode } = {}): Waypoint {
  return { id: newId(), lat: point.lat, lon: point.lon, kind, name: o.name ?? null, peakId: o.peakId ?? null, ele: o.ele ?? null, mode: o.mode ?? "trails" };
}

/** Tolerante con lo que guarda el servidor (sin id o sin modo). */
export function readWaypoints(raw: unknown): Waypoint[] {
  if (!Array.isArray(raw)) return [];
  return raw.flatMap((w) => {
    if (!w || typeof w.lat !== "number" || typeof w.lon !== "number") return [];
    const kind: WaypointKind = ["start", "summit", "via", "parking"].includes(w.kind) ? w.kind : "via";
    return [
      {
        id: typeof w.id === "string" ? w.id : newId(),
        lat: w.lat,
        lon: w.lon,
        kind,
        name: typeof w.name === "string" ? w.name : null,
        peakId: Number.isInteger(w.peakId) ? w.peakId : null,
        ele: typeof w.ele === "number" ? w.ele : null,
        mode: w.mode === "straight" ? "straight" : "trails",
      },
    ];
  });
}

export interface RouteDesign {
  waypoints: Waypoint[];
  ending: Ending;
  profile: RouteProfile;
}

export const emptyDesign = (): RouteDesign => ({ waypoints: [], ending: "otherWay", profile: defaultProfile() });

/** La ruta calculada: sus puntos, cómo es cada tramo y dónde se llega a cada punto de paso. */
export interface DesignedRoute {
  points: GeoPoint[];
  /** Un tramo por cada par de puntos seguidos. */
  segments: SegmentInfo[];
  /** Altitud de los nodos de la red (`null` en los tramos campo a través). */
  elevations: (number | null)[];
  /** Índice en `points` donde se llega a cada punto de paso (el primero, 0). */
  waypointIndices: number[];
  /** Índice donde empieza la vuelta (`null` sin vuelta). */
  returnStart: number | null;
  /** Etapas sin camino (van en línea recta). `leg`: la que llega al punto `leg` (`waypoints.length`: la vuelta). */
  issues: { leg: number; failure: LegFailure }[];
  routes: MarkedRoute[];
}

export const routeDistance = (r: { points: GeoPoint[] }) => {
  let total = 0;
  for (let i = 1; i < r.points.length; i++) total += distance(r.points[i - 1]!.lat, r.points[i - 1]!.lon, r.points[i]!.lat, r.points[i]!.lon);
  return total;
};

/** Metros por tramos que cumplen algo. */
export function metersWhere(r: DesignedRoute, condition: (s: SegmentInfo) => boolean): number {
  let total = 0;
  r.segments.forEach((s, i) => {
    if (condition(s)) total += distance(r.points[i]!.lat, r.points[i]!.lon, r.points[i + 1]!.lat, r.points[i + 1]!.lon);
  });
  return total;
}

function append(route: DesignedRoute, leg: Leg) {
  if (!route.points.length) {
    route.points = leg.points.slice();
    route.elevations = leg.elevations.slice();
    route.segments = leg.segments.slice();
    return;
  }
  // La etapa empieza donde acabó la anterior
  route.points.push(...leg.points.slice(1));
  route.elevations.push(...leg.elevations.slice(1));
  route.segments.push(...leg.segments);
}

/**
 * Calcula rutas diseñadas sobre una red de senderos. Guarda las etapas ya trazadas: al mover un punto
 * solo se recalculan las dos etapas que tocan con él.
 */
export class RouteDesigner {
  readonly router: TrailRouter;
  private cache = new Map<string, LegResult>();

  constructor(network: TrailNetwork) {
    this.router = new TrailRouter(network);
  }

  get network() {
    return this.router.network;
  }

  /** Cuántas etapas hay guardadas. */
  get cachedLegs() {
    return this.cache.size;
  }

  compute(design: RouteDesign): DesignedRoute {
    const route: DesignedRoute = { points: [], segments: [], elevations: [], waypointIndices: [], returnStart: null, issues: [], routes: this.network.routes };
    const waypoints = design.waypoints;
    const first = waypoints[0];
    if (!first) return route;
    route.points = [{ lat: first.lat, lon: first.lon }];
    route.elevations = [null];
    route.waypointIndices = [0];
    if (this.cache.size > 400) this.cache.clear();

    const used: number[] = [];
    for (let i = 1; i < waypoints.length; i++) {
      const from = waypoints[i - 1]!, to = waypoints[i]!;
      const result = this.cachedLeg(from, to, to.mode, design.profile, i === 1 ? 700 : 500);
      let leg: Leg;
      if (result.ok) leg = result.leg;
      else {
        route.issues.push({ leg: i, failure: result.failure });
        leg = TrailRouter.straight(from, to, true);
      }
      used.push(...leg.edges);
      append(route, leg);
      route.waypointIndices.push(route.points.length - 1);
    }

    if (waypoints.length < 2) return route;
    if (design.ending === "sameWay") {
      // Exactamente el mismo camino, al revés
      route.returnStart = route.points.length - 1;
      route.points.push(...route.points.slice(0, -1).reverse());
      route.elevations.push(...route.elevations.slice(0, -1).reverse());
      route.segments.push(...route.segments.slice().reverse());
    } else if (design.ending === "otherWay") {
      route.returnStart = route.points.length - 1;
      const last = waypoints.at(-1)!, start = waypoints[0]!;
      const result = this.router.leg(last, start, design.profile, 500, 700, new Set(used));
      if (result.ok) append(route, result.leg);
      else {
        route.issues.push({ leg: waypoints.length, failure: result.failure });
        append(route, TrailRouter.straight(last, start, true));
      }
    }
    return route;
  }

  private cachedLeg(from: GeoPoint, to: GeoPoint, mode: LegMode, profile: RouteProfile, fromRadius: number): LegResult {
    const key = `${from.lat},${from.lon}|${to.lat},${to.lon}|${mode}|${profileKey(profile)}|${fromRadius}`;
    const cached = this.cache.get(key);
    if (cached) return cached;
    const a = { lat: from.lat, lon: from.lon }, b = { lat: to.lat, lon: to.lon };
    const result: LegResult = mode === "straight" ? { ok: true, leg: TrailRouter.straight(a, b) } : this.router.leg(a, b, profile, fromRadius);
    this.cache.set(key, result);
    return result;
  }
}

/**
 * Un diseño que sigue una ruta señalizada: sale de su principio, pasa por un punto cada `spacing`
 * metros (para que el trazado no se salga de ella) y acaba en su final.
 */
export function following(line: GeoPoint[], name: string | null, spacing = 1_500, profile = defaultProfile()): RouteDesign {
  const first = line[0];
  if (!first) return { waypoints: [], ending: "none", profile };
  const waypoints = [waypoint(first, "start", { name })];
  let sinceLast = 0;
  for (let i = 1; i < line.length; i++) {
    const a = line[i - 1]!, b = line[i]!;
    sinceLast += distance(a.lat, a.lon, b.lat, b.lon);
    if (sinceLast >= spacing) {
      waypoints.push(waypoint(b, "via"));
      sinceLast = 0;
    }
  }
  const last = line.at(-1)!;
  if (sinceLast > 50) waypoints.push(waypoint(last, "via"));
  return { waypoints, ending: "none", profile };
}
