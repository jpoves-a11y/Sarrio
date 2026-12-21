import { pointDistance } from "./geo";
import type { TrackPoint } from "./types";

/**
 * La pendiente a lo largo de una ruta para colorear su línea (port de `SlopeGradient.swift`):
 * `samples + 1` paradas a intervalos iguales; la pendiente de cada una es la media de una ventana
 * centrada de `window` metros. Vacío si la ruta no trae al menos dos altitudes.
 */
export type SlopeClass = 0 | 1 | 2 | 3 | 4;

/** Llano (<5 %), suave (5-10), media (10-20), dura (20-30) y muy dura (≥30). */
export function slopeClass(grade: number): SlopeClass {
  const g = Math.abs(grade);
  return g < 5 ? 0 : g < 10 ? 1 : g < 20 ? 2 : g < 30 ? 3 : 4;
}

export interface SlopeStop {
  progress: number;
  grade: number;
}

export function slopeStops(distances: number[], elevations: (number | null | undefined)[], samples = 120, window = 50): SlopeStop[] {
  const known: { d: number; e: number }[] = [];
  for (let i = 0; i < distances.length; i++) {
    const e = elevations[i];
    if (e != null) known.push({ d: distances[i]!, e });
  }
  const total = distances.at(-1);
  if (samples <= 0 || known.length < 2 || total == null || total <= 1) return [];
  const half = Math.max(window, total / samples) / 2;
  const elevation = (d: number): number => {
    if (d <= known[0]!.d) return known[0]!.e;
    const last = known[known.length - 1]!;
    if (d >= last.d) return last.e;
    let low = 0, high = known.length - 1;
    while (high - low > 1) {
      const mid = (low + high) >> 1;
      if (known[mid]!.d <= d) low = mid;
      else high = mid;
    }
    const a = known[low]!, b = known[high]!;
    const span = b.d - a.d;
    return span > 0 ? a.e + ((b.e - a.e) * (d - a.d)) / span : a.e;
  };
  const out: SlopeStop[] = [];
  for (let i = 0; i <= samples; i++) {
    const progress = i / samples;
    const d = total * progress;
    const from = Math.max(0, d - half), to = Math.min(total, d + half);
    const grade = to - from >= 1 ? ((elevation(to) - elevation(from)) / (to - from)) * 100 : 0;
    out.push({ progress, grade });
  }
  return out;
}

/** Para un tramo de GPS tal cual. */
export function slopeStopsForTrack(track: TrackPoint[], samples = 120, window = 50): SlopeStop[] {
  if (track.length < 2) return [];
  const distances = [0];
  for (let i = 1; i < track.length; i++) distances.push(distances[i - 1]! + pointDistance(track[i - 1]!, track[i]!));
  return slopeStops(distances, track.map((p) => p.ele), samples, window);
}

/** Colores de las clases (los de `SlopeClass.color` en la app y los del perfil). */
export const SLOPE_COLORS = ["#8cbf73", "#d9c74d", "#f29433", "#e65429", "#b31f24"] as const;

/**
 * Expresión `line-gradient` de Mapbox sobre `line-progress` (la fuente necesita `lineMetrics: true`).
 * Cambios de color nítidos entre clases, como en la app.
 */
export function slopeGradientExpression(stops: SlopeStop[]): unknown[] | null {
  if (stops.length < 2) return null;
  const expr: unknown[] = ["interpolate", ["linear"], ["line-progress"]];
  let last = -1;
  for (const s of stops) {
    if (s.progress <= last) continue;
    expr.push(s.progress, SLOPE_COLORS[slopeClass(s.grade)]);
    last = s.progress;
  }
  return expr.length >= 7 ? expr : null;
}
