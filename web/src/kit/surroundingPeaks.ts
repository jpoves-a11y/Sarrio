import { boundingBox, boxContains, distance, expandBox } from "./geo";
import type { Peak } from "./types";

export interface GeoPoint {
  lat: number;
  lon: number;
}

/**
 * Los picos que se ven alrededor de una ruta o de una cima, para nombrarlos en el mapa 3D (port de
 * `SurroundingPeaks.swift`): los más altos y cercanos, sin amontonarse ni repetir las cumbres de la
 * salida. Cada 100 m de distancia a la ruta cuentan como 10 m menos de altitud.
 */
export function surroundingPeaks(
  candidates: Peak[],
  route: GeoPoint[],
  { excluding = [] as GeoPoint[], margin = 2500, limit = 12, spacing = 600, summitClearance = 250 } = {},
): Peak[] {
  if (!route.length || limit <= 0) return [];
  const step = Math.max(1, Math.floor(route.length / 200));
  const probe: GeoPoint[] = [];
  for (let i = 0; i < route.length; i += step) probe.push(route[i]!);
  probe.push(route[route.length - 1]!);
  const raw = boundingBox(probe);
  if (!raw) return [];
  const box = expandBox(raw, margin);

  const scored: { peak: Peak; ele: number; score: number }[] = [];
  for (const peak of candidates) {
    const ele = peak.ele;
    const name = peak.nameEs ?? peak.name;
    if (ele == null || !name.trim() || !boxContains(box, peak.lat, peak.lon)) continue;
    if (excluding.some((s) => distance(s.lat, s.lon, peak.lat, peak.lon) < summitClearance)) continue;
    let nearest = Infinity;
    for (const p of probe) {
      nearest = Math.min(nearest, distance(p.lat, p.lon, peak.lat, peak.lon));
      if (nearest < 50) break;
    }
    if (nearest > margin) continue;
    scored.push({ peak, ele, score: ele - nearest * 0.1 });
  }
  const chosen: { peak: Peak; ele: number }[] = [];
  for (const c of scored.sort((a, b) => (a.score !== b.score ? b.score - a.score : a.peak.id - b.peak.id))) {
    if (chosen.length >= limit) break;
    if (!chosen.some((x) => distance(x.peak.lat, x.peak.lon, c.peak.lat, c.peak.lon) < spacing)) chosen.push(c);
  }
  return chosen.sort((a, b) => (a.ele !== b.ele ? b.ele - a.ele : a.peak.id - b.peak.id)).map((x) => x.peak);
}
