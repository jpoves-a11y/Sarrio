import { pointDistance, simplify } from "./geo";
import type { DetectedSummit } from "./peakDetector";
import type { ParsedTrack, SportType, TrackPoint } from "./types";
import { SIMPLIFY_TOLERANCE } from "./upload";

/**
 * Cifras de una ruta por hacer con el método MIDE (port de `RouteEstimate.swift`): 4 km/h en llano,
 * 400 m/h subiendo y 600 m/h bajando; el tiempo es el mayor entre el horizontal y el vertical más
 * la mitad del menor.
 */
const FLAT = 4000 / 3600;
const CLIMB = 400 / 3600;
const DESCENT = 600 / 3600;

export interface RouteEstimate {
  distance: number;
  elevationGain: number;
  elevationLoss: number;
  /** Segundos, según MIDE. */
  duration: number;
}

export function mide(distance: number, gain: number, loss: number): number {
  const horizontal = distance / FLAT;
  const vertical = gain / CLIMB + loss / DESCENT;
  return Math.max(horizontal, vertical) + Math.min(horizontal, vertical) / 2;
}

/** Distancia, desnivel positivo y negativo acumulados en cada punto (histéresis para el ruido). */
export function cumulativeMide(points: TrackPoint[], threshold = 3) {
  const distance = new Array<number>(points.length).fill(0);
  const gain = distance.slice();
  const loss = distance.slice();
  let ref: number | undefined;
  for (let i = 0; i < points.length; i++) {
    if (i > 0) {
      distance[i] = distance[i - 1]! + pointDistance(points[i - 1]!, points[i]!);
      gain[i] = gain[i - 1]!;
      loss[i] = loss[i - 1]!;
    }
    const e = points[i]!.ele;
    if (e == null) continue;
    if (ref == null) {
      ref = e;
      continue;
    }
    if (e - ref >= threshold) {
      gain[i] = gain[i]! + (e - ref);
      ref = e;
    } else if (ref - e >= threshold) {
      loss[i] = loss[i]! + (ref - e);
      ref = e;
    }
  }
  return { distance, gain, loss };
}

export function routeEstimate(points: TrackPoint[], threshold = 3): RouteEstimate {
  const c = cumulativeMide(points, threshold);
  const distance = c.distance.at(-1) ?? 0, elevationGain = c.gain.at(-1) ?? 0, elevationLoss = c.loss.at(-1) ?? 0;
  return { distance, elevationGain, elevationLoss, duration: mide(distance, elevationGain, elevationLoss) };
}

/** Segundos desde la salida hasta el punto de la ruta más cercano a `lat, lon`. */
export function timeToReach(lat: number, lon: number, points: TrackPoint[], threshold = 3): number | null {
  if (!points.length) return null;
  let index = 0, best = Infinity;
  points.forEach((p, i) => {
    const d = pointDistance(p, { lat, lon });
    if (d < best) {
      best = d;
      index = i;
    }
  });
  const c = cumulativeMide(points, threshold);
  return mide(c.distance[index]!, c.gain[index]!, c.loss[index]!);
}

/**
 * Los puntos de la ruta con la hora MIDE a la que pasarías por cada uno saliendo a `departure` (ms),
 * para el vuelo 3D de una ruta por hacer (`RouteEstimate.timed`).
 */
export function timed(points: TrackPoint[], departure: number, threshold = 3): TrackPoint[] {
  const c = cumulativeMide(points, threshold);
  return points.map((p, i) => ({ ...p, time: departure + mide(c.distance[i]!, c.gain[i]!, c.loss[i]!) * 1000 }));
}

/** ¿Parece una ruta para hacer? Sin horas, con pocas o con fechas futuras (solo sugiere). */
export function suggestsPlanned(track: ParsedTrack, now = Date.now()): boolean {
  if (!track.points.length) return false;
  const times = track.points.filter((p) => p.time != null).map((p) => p.time!);
  if (times.length < track.points.length * 0.5) return true;
  return times[0]! > now + 3_600_000;
}

/** Cuerpo de `POST /v1/routes` (como `PlannedRouteUpload`): ruta simplificada sin horas y sus cimas. */
export interface PlannedRouteBody {
  externalId: string;
  title?: string;
  sportType: string;
  distanceM: number;
  elevGainM: number;
  elevLossM: number;
  track: (number | null)[][];
  peakIds: number[];
  origin?: "designed";
  waypoints?: unknown[];
  stats?: unknown;
}

export function plannedRouteBody(parsed: ParsedTrack, summits: DetectedSummit[], opts: { externalId: string; title?: string; sport?: SportType }): PlannedRouteBody {
  const estimate = routeEstimate(parsed.points);
  const kept = simplify(parsed.points, SIMPLIFY_TOLERANCE, summits.map((s) => s.pointIndex));
  const sport = opts.sport ?? (parsed.sport && parsed.sport !== "other" ? parsed.sport : "hiking");
  const body: PlannedRouteBody = {
    externalId: opts.externalId,
    sportType: sport,
    distanceM: Math.round(estimate.distance),
    elevGainM: Math.round(estimate.elevationGain),
    elevLossM: Math.round(estimate.elevationLoss),
    track: kept.map((p) => [Math.round(p.lat * 1e6) / 1e6, Math.round(p.lon * 1e6) / 1e6, p.ele == null ? null : Math.round(p.ele * 10) / 10]),
    peakIds: summits.map((s) => s.peak.id),
  };
  const title = opts.title ?? parsed.name;
  if (title) body.title = title.slice(0, 120);
  return body;
}
