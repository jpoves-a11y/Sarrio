import { analyze, type Slope } from "../analysis";
import { distance } from "../geo";
import { cumulativeMide, mide, routeEstimate } from "../routeEstimate";
import type { TrackPoint } from "../types";
import type { GeoPoint, MarkedRoute, TrailDifficulty, TrailPlace } from "./data";
import { isStart, routeLabel } from "./data";
import type { DesignedRoute, Waypoint } from "./design";
import { DIFFICULTIES, routeDistance, type RouteStats, type Surface, type WayKind } from "./labels";
import type { SegmentInfo } from "./router";

/**
 * Todo lo que se sabe de una ruta diseñada (port de `RouteAnalysis.swift`): cifras, tiempo MIDE,
 * repartos del terreno, avisos por importancia y sitios útiles con su km.
 */

/** «5 h 20 min», «45 min» (`RouteFormat.duration`). */
export function routeDuration(seconds: number): string {
  const minutes = Math.round(seconds / 60);
  if (minutes < 60) return `${minutes} min`;
  return minutes % 60 === 0 ? `${Math.floor(minutes / 60)} h` : `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
}

/** Un aviso sobre la ruta, del más importante al menos. */
export type RouteWarning =
  | { kind: "missingPath"; count: number }
  | { kind: "alpine"; difficulty: TrailDifficulty; meters: number }
  | { kind: "privateWay"; meters: number; names: string[] }
  | { kind: "offTrail"; meters: number }
  | { kind: "poorlyMarked"; meters: number }
  | { kind: "roads"; meters: number }
  | { kind: "long"; seconds: number }
  | { kind: "noWater" };

export function warningTitle(w: RouteWarning): string {
  switch (w.kind) {
    case "missingPath":
      return w.count === 1
        ? "Un tramo no tiene camino: va en línea recta. Mueve el punto o revísalo."
        : `${w.count} tramos no tienen camino: van en línea recta. Mueve los puntos o revísalos.`;
    case "alpine": {
      const d = DIFFICULTIES[w.difficulty]!;
      return `${routeDistance(w.meters)} de ${d.code} o más: ${d.title.toLowerCase()}.`;
    }
    case "privateWay": {
      const which = w.names.length ? ` (${w.names.join(", ")})` : "";
      return `Pasa ${routeDistance(w.meters)} por caminos privados${which}. Puede que no se pueda pasar.`;
    }
    case "offTrail":
      return `${routeDistance(w.meters)} campo a través, sin sendero.`;
    case "poorlyMarked":
      return `${routeDistance(w.meters)} de sendero poco marcado.`;
    case "roads":
      return `${routeDistance(w.meters)} por carretera.`;
    case "long":
      return `Jornada larga: unas ${routeDuration(w.seconds)} de marcha, sin paradas.`;
    case "noWater":
      return "No hay fuentes en la ruta según OpenStreetMap: lleva agua de sobra.";
  }
}

/** Un sitio útil junto a la ruta, con el punto kilométrico. */
export interface PlaceOnRoute {
  place: TrailPlace;
  /** Metros desde la salida. */
  along: number;
  /** Metros desde la ruta. */
  offset: number;
}

export interface Share<K> {
  key: K;
  meters: number;
}

export interface RouteAnalysis {
  /** La ruta cada 25 m con la altitud del relieve (y la oficial en las cimas). */
  track: TrackPoint[];
  /** Cómo es cada tramo de `track`. */
  trackSegments: SegmentInfo[];
  distance: number;
  gain: number;
  loss: number;
  minElevation: number | null;
  maxElevation: number | null;
  /** Tiempo MIDE, sin paradas. */
  duration: number;
  /** Tiempo y distancia desde la salida hasta cada punto de paso. */
  waypointTimes: number[];
  waypointDistances: number[];
  kinds: Share<WayKind>[];
  surfaces: Share<Surface>[];
  difficulties: Share<TrailDifficulty | null>[];
  slopes: { flat: number; easy: number; moderate: number; hard: number; veryHard: number };
  steepest: Slope | null;
  privateMeters: number;
  privateNames: string[];
  offTrailMeters: number;
  missingMeters: number;
  roadMeters: number;
  poorlyMarkedMeters: number;
  /** Metros por ruta señalizada (índice en `routes`). */
  markedRoutes: Share<number>[];
  routes: MarkedRoute[];
  places: PlaceOnRoute[];
  warnings: RouteWarning[];
}

export function analyzeRoute(route: DesignedRoute, waypoints: Waypoint[], places: TrailPlace[], elevation: (lat: number, lon: number) => number | null): RouteAnalysis {
  // 1. Cada 25 m, con lo que es cada tramo
  const dense: GeoPoint[] = route.points.length ? [route.points[0]!] : [];
  const info: SegmentInfo[] = [];
  const index: number[] = [0];
  route.segments.forEach((segment, i) => {
    const a = route.points[i]!, b = route.points[i + 1]!;
    const d = distance(a.lat, a.lon, b.lat, b.lon);
    const steps = Math.max(1, Math.ceil(d / 25 - 1e-3));
    for (let k = 1; k <= steps; k++) {
      const t = k / steps;
      dense.push({ lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t });
      info.push(segment);
    }
    index.push(dense.length - 1);
  });
  const heights = dense.map((p) => elevation(p.lat, p.lon));
  // La altitud oficial en las cimas (el relieve de 30 m las rebaja)
  waypoints.forEach((w, k) => {
    if (k < route.waypointIndices.length && w.ele != null && route.waypointIndices[k]! < index.length) heights[index[route.waypointIndices[k]!]!] = w.ele;
  });
  const track: TrackPoint[] = dense.map((p, i) => (heights[i] == null ? { lat: p.lat, lon: p.lon } : { lat: p.lat, lon: p.lon, ele: heights[i]! }));

  // 2. Cifras
  const estimate = routeEstimate(track);
  const known = heights.filter((h): h is number => h != null);
  const cumulative = cumulativeMide(track, 3);
  const waypointTimes: number[] = [], waypointDistances: number[] = [];
  for (const wi of route.waypointIndices) {
    if (wi >= index.length) continue;
    const i = index[wi]!;
    if (i >= cumulative.distance.length) continue;
    waypointTimes.push(mide(cumulative.distance[i]!, cumulative.gain[i]!, cumulative.loss[i]!));
    waypointDistances.push(cumulative.distance[i]!);
  }

  // 3. Repartos
  const byKind = new Map<WayKind, number>(), bySurface = new Map<Surface, number>(), byDifficulty = new Map<TrailDifficulty | null, number>();
  const byRoute = new Map<number, number>();
  let privateM = 0, offTrail = 0, missing = 0, road = 0, poorly = 0, alpine = 0;
  const names: string[] = [];
  const add = <K>(m: Map<K, number>, k: K, v: number) => m.set(k, (m.get(k) ?? 0) + v);
  info.forEach((s, k) => {
    const m = distance(dense[k]!.lat, dense[k]!.lon, dense[k + 1]!.lat, dense[k + 1]!.lon);
    add(byKind, s.kind, m);
    if (s.kind !== "offTrail") {
      add(bySurface, s.surface, m);
      add(byDifficulty, s.difficulty, m);
    }
    for (const r of s.routes) add(byRoute, r, m);
    if (s.access === "restricted") {
      privateM += m;
      if (s.name && !names.includes(s.name)) names.push(s.name);
    }
    if (s.kind === "offTrail") {
      if (s.missing) missing += m;
      else offTrail += m;
    }
    if (s.kind === "road") road += m;
    if (s.poorlyMarked) poorly += m;
    if ((s.difficulty ?? 1) >= 4) alpine += m;
  });
  const shares = <K>(m: Map<K, number>) => [...m].map(([key, meters]) => ({ key, meters }));

  const slopeAnalysis = analyze(track);

  // 4. Sitios útiles a menos de 150 m (el primer paso por ellos)
  const onRoute: PlaceOnRoute[] = [];
  for (const place of places) {
    if (isStart(place.kind)) continue;
    let best: { offset: number; i: number } | null = null;
    dense.forEach((p, i) => {
      const d = distance(p.lat, p.lon, place.point.lat, place.point.lon);
      if (d <= 150 && d < (best?.offset ?? Infinity) - 10) best = { offset: d, i };
    });
    const found = best as { offset: number; i: number } | null;
    if (found && found.i < cumulative.distance.length) onRoute.push({ place, along: cumulative.distance[found.i]!, offset: found.offset });
  }
  onRoute.sort((a, b) => a.along - b.along);

  // 5. Avisos
  const warnings: RouteWarning[] = [];
  if (route.issues.length) warnings.push({ kind: "missingPath", count: route.issues.length });
  const hardest = [...byDifficulty.keys()].filter((d): d is TrailDifficulty => d != null).reduce<TrailDifficulty | null>((m, d) => (m == null || d > m ? d : m), null);
  if (hardest != null && hardest >= 4) warnings.push({ kind: "alpine", difficulty: hardest, meters: alpine });
  if (privateM >= 10) warnings.push({ kind: "privateWay", meters: privateM, names: names.slice(0, 2) });
  if (offTrail > 100) warnings.push({ kind: "offTrail", meters: offTrail });
  if (poorly > 300) warnings.push({ kind: "poorlyMarked", meters: poorly });
  if (road > 500) warnings.push({ kind: "roads", meters: road });
  if (estimate.duration > 8 * 3_600) warnings.push({ kind: "long", seconds: estimate.duration });
  if (estimate.duration > 4 * 3_600 && !onRoute.some((p) => p.place.kind === "water")) warnings.push({ kind: "noWater" });

  return {
    track,
    trackSegments: info,
    distance: estimate.distance,
    gain: estimate.elevationGain,
    loss: estimate.elevationLoss,
    minElevation: known.length ? Math.min(...known) : null,
    maxElevation: known.length ? Math.max(...known) : null,
    duration: estimate.duration,
    waypointTimes,
    waypointDistances,
    kinds: shares(byKind).sort((a, b) => b.meters - a.meters),
    surfaces: shares(bySurface).sort((a, b) => b.meters - a.meters),
    difficulties: shares(byDifficulty).sort((a, b) => (a.key ?? 0) - (b.key ?? 0)),
    slopes: slopeAnalysis.buckets,
    steepest: slopeAnalysis.hardest,
    privateMeters: privateM,
    privateNames: names.slice(0, 2),
    offTrailMeters: offTrail,
    missingMeters: missing,
    roadMeters: road,
    poorlyMarkedMeters: poorly,
    markedRoutes: shares(byRoute).sort((a, b) => b.meters - a.meters),
    routes: route.routes,
    places: onRoute,
    warnings,
  };
}

/** El resumen que se guarda con la ruta (`RouteAnalysis.stats`). */
export function routeStats(a: RouteAnalysis): RouteStats {
  const r = Math.round;
  const sum = <K extends string>(shares: { key: K; meters: number }[]) => {
    const out: Record<string, number> = {};
    for (const s of shares) out[s.key] = (out[s.key] ?? 0) + r(s.meters);
    return out;
  };
  const marked: Record<string, number> = {};
  for (const s of a.markedRoutes) {
    const route = a.routes[s.key];
    if (route) marked[routeLabel(route)] = (marked[routeLabel(route)] ?? 0) + r(s.meters);
  }
  return {
    distance: r(a.distance),
    gain: r(a.gain),
    loss: r(a.loss),
    minElevation: a.minElevation != null ? r(a.minElevation) : null,
    maxElevation: a.maxElevation != null ? r(a.maxElevation) : null,
    duration: r(a.duration),
    kinds: sum(a.kinds),
    surfaces: sum(a.surfaces),
    difficulties: sum(a.difficulties.map((d) => ({ key: d.key != null ? DIFFICULTIES[d.key]!.code : "none", meters: d.meters }))),
    slopes: { flat: r(a.slopes.flat), easy: r(a.slopes.easy), moderate: r(a.slopes.moderate), hard: r(a.slopes.hard), veryHard: r(a.slopes.veryHard) },
    privateMeters: r(a.privateMeters),
    offTrailMeters: r(a.offTrailMeters + a.missingMeters),
    roadMeters: r(a.roadMeters),
    poorlyMarkedMeters: r(a.poorlyMarkedMeters),
    markedRoutes: marked,
    warnings: a.warnings.map(warningTitle),
    places: a.places.slice(0, 20).map((p) => ({ kind: p.place.kind, name: p.place.name, km: Math.round(p.along / 100) / 10 })),
  };
}
