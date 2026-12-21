import { pointDistance } from "./geo";
import type { TrackPoint } from "./types";

/**
 * Análisis de una salida a partir de su ruta (port de `ActivityAnalysis.swift`): pendientes,
 * tramo más duro, velocidad vertical, mejor subida de 15 min, tiempo en movimiento y parciales.
 */
export interface Slope {
  start: number;
  length: number;
  grade: number;
}

export interface Split {
  km: number;
  seconds: number | null;
  gain: number;
  loss: number;
}

export interface Analysis {
  slopes: Slope[];
  buckets: { flat: number; easy: number; moderate: number; hard: number; veryHard: number };
  hardest: Slope | null;
  rates: { time: number; rate: number }[];
  bestClimb15: number | null;
  movingSeconds: number | null;
  stoppedSeconds: number | null;
  splits: Split[];
}

export function analyze(points: TrackPoint[]): Analysis {
  const pts = points.filter((p) => p.ele != null);
  const cum = [0];
  for (let i = 1; i < pts.length; i++) cum.push(cum[i - 1]! + pointDistance(pts[i - 1]!, pts[i]!));

  // Pendientes en tramos de ~100 m
  const slopes: Slope[] = [];
  let startIdx = 0;
  for (let i = 1; i < pts.length; i++) {
    if (!(cum[i]! - cum[startIdx]! >= 100 || i === pts.length - 1)) continue;
    const len = cum[i]! - cum[startIdx]!;
    if (len < 20) continue;
    const rise = pts[i]!.ele! - pts[startIdx]!.ele!;
    slopes.push({ start: cum[startIdx]!, length: len, grade: (rise / len) * 100 });
    startIdx = i;
  }

  const buckets = { flat: 0, easy: 0, moderate: 0, hard: 0, veryHard: 0 };
  for (const s of slopes) {
    const g = Math.abs(s.grade);
    if (g < 5) buckets.flat += s.length;
    else if (g < 10) buckets.easy += s.length;
    else if (g < 20) buckets.moderate += s.length;
    else if (g < 30) buckets.hard += s.length;
    else buckets.veryHard += s.length;
  }

  // Tramo más duro: ~500 m seguidos con más pendiente media (subiendo)
  let hardest: Slope | null = null;
  for (let i = 0; i < slopes.length; i++) {
    let len = 0, rise = 0, j = i;
    while (j < slopes.length && len < 500) {
      len += slopes[j]!.length;
      rise += (slopes[j]!.grade / 100) * slopes[j]!.length;
      j++;
    }
    if (len < 300) continue;
    const grade = (rise / len) * 100;
    if (grade > (hardest?.grade ?? 0)) hardest = { start: slopes[i]!.start, length: len, grade };
  }

  const timed = pts.filter((p) => p.time != null);
  if (timed.length < 2) {
    return { slopes, buckets, hardest, rates: [], bestClimb15: null, movingSeconds: null, stoppedSeconds: null, splits: splits(pts, cum, null) };
  }
  const t0 = timed[0]!.time!;
  const secs = timed.map((p) => (p.time! - t0) / 1000);

  // Velocidad vertical en ventanas de 5 min
  const rates: Analysis["rates"] = [];
  let w = 0;
  for (let i = 1; i < timed.length; i++) {
    if (!(secs[i]! - secs[w]! >= 300 || i === timed.length - 1)) continue;
    const dt = secs[i]! - secs[w]!;
    if (dt < 60) continue;
    const de = timed[i]!.ele! - timed[w]!.ele!;
    rates.push({ time: (secs[i]! + secs[w]!) / 2, rate: Math.max(-3000, Math.min(3000, (de / dt) * 3600)) });
    w = i;
  }

  // Mejor tramo de 15 min subiendo
  let best: number | null = null;
  let j = 0;
  for (let i = 0; i < timed.length; i++) {
    while (j < timed.length && secs[j]! - secs[i]! < 900) j++;
    if (j >= timed.length) break;
    const rate = ((timed[j]!.ele! - timed[i]!.ele!) / (secs[j]! - secs[i]!)) * 3600;
    if (rate > (best ?? 0)) best = Math.min(3000, rate);
  }

  // En movimiento: a más de 0,3 m/s y sin huecos largos
  let moving = 0, stopped = 0;
  for (let i = 1; i < timed.length; i++) {
    const dt = secs[i]! - secs[i - 1]!;
    if (dt <= 0) continue;
    const v = pointDistance(timed[i - 1]!, timed[i]!) / dt;
    if (v >= 0.3 && dt < 600) moving += dt;
    else stopped += dt;
  }
  const timedCum = [0];
  for (let i = 1; i < timed.length; i++) timedCum.push(timedCum[i - 1]! + pointDistance(timed[i - 1]!, timed[i]!));
  return { slopes, buckets, hardest, rates, bestClimb15: best, movingSeconds: moving, stoppedSeconds: stopped, splits: splits(timed, timedCum, secs) };
}

/** Parciales por km (el último, si es parcial, solo si pasa de 300 m). */
function splits(pts: TrackPoint[], cum: number[], times: number[] | null): Split[] {
  const total = cum.at(-1) ?? 0;
  if (pts.length < 2 || total < 300) return [];
  const out: Split[] = [];
  let km = 1, startIdx = 0, gain = 0, loss = 0;
  for (let i = 1; i < pts.length; i++) {
    const de = (pts[i]!.ele ?? 0) - (pts[i - 1]!.ele ?? 0);
    if (de > 0) gain += de;
    else loss -= de;
    const isLast = i === pts.length - 1;
    if (cum[i]! >= km * 1000 || isLast) {
      const length = cum[i]! - cum[startIdx]!;
      if (!isLast || length >= 300 || out.length === 0) {
        out.push({ km, seconds: times ? times[i]! - times[startIdx]! : null, gain: Math.round(gain), loss: Math.round(loss) });
      }
      km++;
      startIdx = i;
      gain = 0;
      loss = 0;
    }
  }
  return out;
}

/** Color de la pendiente, como `SlopeClass.color` en la app: verde, amarillo, naranja, rojo y granate. */
export function slopeColor(grade: number): string {
  const g = Math.abs(grade);
  if (g < 5) return "#8cbf73";
  if (g < 10) return "#d9c74d";
  if (g < 20) return "#f29433";
  if (g < 30) return "#e65429";
  return "#b31f24";
}
