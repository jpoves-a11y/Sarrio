import { boundingBox, boxContains, distance, expandBox } from "./geo";
import type { Peak, TrackPoint } from "./types";

/** Una cumbre detectada en una ruta, con el punto (y su índice) más cercano a la cima. */
export interface DetectedSummit {
  peak: Peak;
  pointIndex: number;
  closestPoint: TrackPoint;
  distance: number;
}

/**
 * Qué picos se han coronado (como `PeakDetector.swift`): algún punto a ≤ 40 m de la cima y con
 * altitud a ≤ 50 m de la de OSM; sin altitud en la ruta o en el pico, a ≤ 25 m.
 */
export const DETECTOR = { maxHorizontalDistance: 40, strictHorizontalDistance: 25, maxElevationDelta: 50 };

export function detectSummits(track: TrackPoint[], candidates: Peak[], opts = DETECTOR): DetectedSummit[] {
  const raw = boundingBox(track);
  if (!raw) return [];
  const box = expandBox(raw, opts.maxHorizontalDistance);
  const nearby = candidates.filter((p) => boxContains(box, p.lat, p.lon));
  if (nearby.length === 0) return [];

  const summits: DetectedSummit[] = [];
  const seen = new Set<number>();
  for (const peak of nearby) {
    if (seen.has(peak.id)) continue;
    seen.add(peak.id);
    let best: { index: number; distance: number } | null = null;
    for (let i = 0; i < track.length; i++) {
      const point = track[i]!;
      const d = distance(point.lat, point.lon, peak.lat, peak.lon);
      if (d > opts.maxHorizontalDistance) continue;
      const passes =
        point.ele == null || peak.ele == null ? d <= opts.strictHorizontalDistance : Math.abs(point.ele - peak.ele) <= opts.maxElevationDelta;
      if (passes && d < (best?.distance ?? Infinity)) best = { index: i, distance: d };
    }
    if (best) summits.push({ peak, pointIndex: best.index, closestPoint: track[best.index]!, distance: best.distance });
  }
  // Orden cronológico (si hay horas) o por distancia
  return summits.sort((a, b) => {
    const ta = a.closestPoint.time;
    const tb = b.closestPoint.time;
    if (ta != null && tb != null) return ta - tb;
    return a.distance - b.distance;
  });
}
