import { distance } from "../geo";
import { routeEstimate } from "../routeEstimate";
import type { GeoPoint, MarkedRoute, TrailData, TrailPlace } from "./data";
import { chained, isStart, placeTitle } from "./data";
import type { DesignedRoute, RouteDesign, Waypoint } from "./design";
import { metersWhere, routeDistance, RouteDesigner, waypoint } from "./design";
import type { RouteProfile, TrailRouter } from "./router";
import { densify, OFF_TRAIL_SPEED } from "./router";

/**
 * Ideas para una ruta (port de `RouteSuggestions.swift`): desde dónde salir, rutas hasta un destino,
 * cimas que quedan cerca, otra vuelta, evitar los caminos privados y rutas señalizadas.
 */

const dist = (a: GeoPoint, b: GeoPoint) => distance(a.lat, a.lon, b.lat, b.lon);

/** Lo que se tarda andando desde cada salida de la zona hasta el destino (un solo cálculo hacia atrás). */
function rankStarts(router: TrailRouter, target: GeoPoint, places: TrailPlace[], profile: RouteProfile, limit?: number) {
  const times = router.timesToward(target, profile, 500, limit);
  const ranked: { place: TrailPlace; time: number }[] = [];
  if (!times.size) return ranked;
  for (const place of places) {
    if (!isStart(place.kind)) continue;
    const near = router.network.nearest(place.point, 300, 4, profile);
    const options = near.flatMap((n) => {
      const t = times.get(n.node);
      return t == null ? [] : [t + n.distance / OFF_TRAIL_SPEED];
    });
    if (options.length) ranked.push({ place, time: Math.min(...options) });
  }
  return ranked.sort((a, b) => a.time - b.time);
}

export interface Start {
  place: TrailPlace;
  /** Tiempo MIDE andando hasta el destino. */
  duration: number;
  distance: number;
  gain: number;
}

/** Los mejores sitios para salir hacia `target`, por el tiempo andando hasta allí. */
export function starts(target: GeoPoint, places: TrailPlace[], router: TrailRouter, profile: RouteProfile, limit = 3): Start[] {
  const ranked = rankStarts(router, target, places, profile);
  // Un aparcamiento puede venir dos veces (como punto y como área): uno por sitio
  const picked: TrailPlace[] = [];
  for (const c of ranked) {
    if (picked.some((p) => dist(p.point, c.place.point) < 150)) continue;
    picked.push(c.place);
    if (picked.length === limit) break;
  }
  return picked.map((place) => {
    const result = router.leg(place.point, target, profile, 300);
    if (!result.ok) {
      const d = dist(place.point, target);
      return { place, duration: d / OFF_TRAIL_SPEED, distance: d, gain: 0 };
    }
    const track = result.leg.points.map((p, i) => {
      const ele = result.leg.elevations[i];
      return ele == null ? { lat: p.lat, lon: p.lon } : { lat: p.lat, lon: p.lon, ele };
    });
    const e = routeEstimate(track);
    return { place, duration: e.duration, distance: e.distance, gain: e.elevationGain };
  });
}

/** Una manera de llegar al destino: sale de un aparcamiento o inicio de sendero y vuelve por el mismo camino. */
export interface Approach {
  place: TrailPlace;
  /** Lista para editar: la salida, el destino y vuelta por el mismo camino. */
  design: RouteDesign;
  route: DesignedRoute;
  /** La ida (de la salida al destino), para dibujarla. */
  outbound: GeoPoint[];
}

/**
 * Hasta `limit` rutas al destino desde las salidas de la zona, distintas entre sí: cada una sale de
 * otro sitio (a más de `spacing` m) y comparte como mucho `maxShared` de su ida con las ya elegidas.
 */
export function approaches(
  destination: Waypoint,
  places: TrailPlace[],
  designer: RouteDesigner,
  profile: RouteProfile,
  o: { limit?: number; spacing?: number; maxShared?: number; attempts?: number } = {},
): Approach[] {
  const { limit = 3, spacing = 1_000, maxShared = 0.5, attempts = 10 } = o;
  // Las cimas grandes piden jornadas largas: salidas hasta a 10 h andando
  const ranked = rankStarts(designer.router, destination, places, profile, 10 * 3_600);
  const chosen: Approach[] = [];
  let tried = 0;
  for (const candidate of ranked) {
    if (chosen.length >= limit || tried >= attempts) break;
    const p = candidate.place.point;
    if (chosen.some((c) => dist(c.place.point, p) < spacing)) continue;
    // Al lado del destino no es una ruta
    if (dist(p, destination) < 300) continue;
    tried++;
    const start = waypoint(p, candidate.place.kind === "parking" ? "parking" : "start", { name: placeTitle(candidate.place) });
    const plan: RouteDesign = { waypoints: [start, destination], ending: "sameWay", profile };
    const route = designer.compute(plan);
    if (route.issues.length || route.returnStart == null) continue;
    const outbound = route.points.slice(0, route.returnStart + 1);
    if (chosen.some((c) => shared(outbound, c.outbound) > maxShared)) continue;
    chosen.push({ place: candidate.place, design: plan, route, outbound });
  }
  return chosen;
}

/** La parte de `line` (por longitud) que va a menos de `within` metros de `other`. */
export function shared(line: GeoPoint[], other: GeoPoint[], within = 25): number {
  const a = densify(line, 20), b = densify(other, 20);
  if (a.length < 2 || !b.length) return 0;
  const near = a.filter((p) => b.some((q) => dist(q, p) < within)).length;
  return near / a.length;
}

/**
 * Dónde poner la etiqueta de cada línea: el punto de su tramo central (del 25 % al 75 %) más lejos de
 * `avoid` y de las etiquetas ya puestas.
 */
export function labelPoints(lines: GeoPoint[][], avoid: GeoPoint[]): GeoPoint[] {
  const placed: GeoPoint[] = [];
  for (const line of lines) {
    const dense = densify(line, 40);
    if (!dense.length) {
      placed.push(line[0] ?? avoid[0] ?? { lat: 0, lon: 0 });
      continue;
    }
    const lo = Math.floor((dense.length - 1) * 0.25), hi = Math.max(lo, Math.floor((dense.length - 1) * 0.75));
    let best = dense[Math.floor((lo + hi) / 2)]!, score = -1;
    for (let i = lo; i <= hi; i++) {
      const p = dense[i]!;
      const d = Math.min(Infinity, ...[...avoid, ...placed].map((q) => dist(q, p)));
      if (d > score) {
        best = p;
        score = d;
      }
    }
    placed.push(best);
  }
  return placed;
}

export interface PeakLike {
  id: number;
  name: string;
  nameEs?: string | null;
  ele: number | null;
  lat: number;
  lon: number;
}

export interface NearbyPeak<P extends PeakLike = PeakLike> {
  peak: P;
  /** Metros desde la ruta. */
  distance: number;
  /** Dónde meterla en `waypoints` para pasar por ella en orden. */
  insertAt: number;
}

/** Picos a menos de `within` m de la ruta que no están en ella. */
export function nearbyPeaks<P extends PeakLike>(peaks: P[], route: DesignedRoute, excluding: Set<number>, within = 400, limit = 3): NearbyPeak<P>[] {
  if (route.points.length < 2) return [];
  const outboundEnd = route.returnStart ?? route.points.length - 1;
  const result: NearbyPeak<P>[] = [];
  for (const peak of peaks) {
    if (excluding.has(peak.id)) continue;
    let best = { distance: Infinity, segment: 0 };
    for (let i = 0; i < route.points.length - 1; i++) {
      const d = distanceToSegment(peak, route.points[i]!, route.points[i + 1]!);
      if (d < best.distance) best = { distance: d, segment: i };
    }
    if (best.distance > within || best.distance <= 40) continue;
    let insertAt: number;
    if (best.segment >= outboundEnd) insertAt = route.waypointIndices.length;
    else {
      const i = route.waypointIndices.findIndex((w) => w > best.segment);
      insertAt = i < 0 ? route.waypointIndices.length : i;
    }
    result.push({ peak, distance: best.distance, insertAt: Math.max(1, insertAt) });
  }
  return result.sort((a, b) => (b.peak.ele ?? 0) - (a.peak.ele ?? 0)).slice(0, limit);
}

/** Variantes que merece la pena proponer: volver por otro camino o sin pasar por privados (metros de más). */
export type Alternative = { kind: "otherWayBack"; extra: number } | { kind: "avoidPrivate"; extra: number };

export function alternatives(design: RouteDesign, route: DesignedRoute, designer: RouteDesigner): Alternative[] {
  if (design.waypoints.length < 2 || route.issues.length) return [];
  const found: Alternative[] = [];
  if (design.ending === "sameWay" && route.returnStart != null) {
    const other = designer.compute({ ...design, ending: "otherWay" });
    if (!other.issues.length && other.returnStart != null) {
      const outbound = route.points.slice(0, route.returnStart + 1);
      const back = other.points.slice(other.returnStart);
      const sharedCount = back.filter((p) => outbound.some((q) => dist(q, p) < 15)).length;
      if (sharedCount < 0.6 * back.length) found.push({ kind: "otherWayBack", extra: routeDistance(other) - routeDistance(route) });
    }
  }
  const privateNow = metersWhere(route, (s) => s.access === "restricted");
  if (!design.profile.avoidPrivate && privateNow >= 10) {
    const other = designer.compute({ ...design, profile: { ...design.profile, avoidPrivate: true } });
    const privateThen = metersWhere(other, (s) => s.access === "restricted");
    if (!other.issues.length && privateThen < privateNow - 10) found.push({ kind: "avoidPrivate", extra: routeDistance(other) - routeDistance(route) });
  }
  return found;
}

export interface NearbyRoute {
  route: MarkedRoute;
  line: GeoPoint[];
  length: number;
  /** Metros desde el punto hasta la ruta. */
  distance: number;
}

/** Las rutas señalizadas que pasan cerca de un punto. */
export function markedRoutesNear(point: GeoPoint, data: TrailData, within = 2_000, limit = 4): NearbyRoute[] {
  const result: NearbyRoute[] = [];
  for (const route of data.routes) {
    const line = chained(route, data.ways);
    if (line.length < 2) continue;
    const d = Math.min(...line.map((p) => dist(p, point)));
    if (d > within) continue;
    result.push({ route, line, length: routeDistance({ points: line }), distance: d });
  }
  return result.sort((a, b) => a.distance - b.distance).slice(0, limit);
}

/** Distancia de un punto a un tramo (en un plano local, sobra para unos cientos de metros). */
export function distanceToSegment(p: GeoPoint, a: GeoPoint, b: GeoPoint): number {
  const k = Math.cos((p.lat * Math.PI) / 180);
  const ax = (a.lon - p.lon) * k * 111_195, ay = (a.lat - p.lat) * 111_195;
  const bx = (b.lon - p.lon) * k * 111_195, by = (b.lat - p.lat) * 111_195;
  const dx = bx - ax, dy = by - ay;
  const length2 = dx * dx + dy * dy;
  const t = length2 > 0 ? Math.min(1, Math.max(0, -(ax * dx + ay * dy) / length2)) : 0;
  const x = ax + t * dx, y = ay + t * dy;
  return Math.sqrt(x * x + y * y);
}
