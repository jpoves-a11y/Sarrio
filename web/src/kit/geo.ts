import type { ParsedTrack, TrackPoint } from "./types";

/** Geometría de SarrioKit (`Geo.swift`): mismas fórmulas para dar los mismos resultados. */
export const EARTH_RADIUS = 6_371_008.8;

export function distance(aLat: number, aLon: number, bLat: number, bLon: number): number {
  const r = Math.PI / 180;
  const dLat = (bLat - aLat) * r;
  const dLon = (bLon - aLon) * r;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(aLat * r) * Math.cos(bLat * r) * Math.sin(dLon / 2) ** 2;
  return 2 * EARTH_RADIUS * Math.asin(Math.min(1, Math.sqrt(h)));
}

export const pointDistance = (a: TrackPoint, b: TrackPoint) => distance(a.lat, a.lon, b.lat, b.lon);

export interface BoundingBox {
  minLat: number;
  minLon: number;
  maxLat: number;
  maxLon: number;
}

export function boundingBox(points: TrackPoint[]): BoundingBox | null {
  if (points.length === 0) return null;
  let minLat = Infinity, minLon = Infinity, maxLat = -Infinity, maxLon = -Infinity;
  for (const p of points) {
    if (p.lat < minLat) minLat = p.lat;
    if (p.lat > maxLat) maxLat = p.lat;
    if (p.lon < minLon) minLon = p.lon;
    if (p.lon > maxLon) maxLon = p.lon;
  }
  return { minLat, minLon, maxLat, maxLon };
}

/** Amplía la caja `meters` metros en cada dirección. */
export function expandBox(box: BoundingBox, meters: number): BoundingBox {
  const dLat = meters / 111_320;
  const midLat = (box.minLat + box.maxLat) / 2;
  const dLon = meters / (111_320 * Math.max(Math.cos((midLat * Math.PI) / 180), 0.01));
  return { minLat: box.minLat - dLat, maxLat: box.maxLat + dLat, minLon: box.minLon - dLon, maxLon: box.maxLon + dLon };
}

export const boxContains = (b: BoundingBox, lat: number, lon: number) =>
  lat >= b.minLat && lat <= b.maxLat && lon >= b.minLon && lon <= b.maxLon;

const BASE32 = "0123456789bcdefghjkmnpqrstuvwxyz";

/** Geohash compatible con el backend y la app (el Aneto es `sp86w`). */
export function geohash(lat: number, lon: number, precision = 5): string {
  let latR: [number, number] = [-90, 90];
  let lonR: [number, number] = [-180, 180];
  let hash = "";
  let bit = 0;
  let ch = 0;
  let even = true;
  while (hash.length < precision) {
    if (even) {
      const mid = (lonR[0] + lonR[1]) / 2;
      if (lon >= mid) { ch = (ch << 1) | 1; lonR = [mid, lonR[1]]; } else { ch <<= 1; lonR = [lonR[0], mid]; }
    } else {
      const mid = (latR[0] + latR[1]) / 2;
      if (lat >= mid) { ch = (ch << 1) | 1; latR = [mid, latR[1]]; } else { ch <<= 1; latR = [latR[0], mid]; }
    }
    even = !even;
    if (++bit === 5) {
      hash += BASE32[ch];
      bit = 0;
      ch = 0;
    }
  }
  return hash;
}

/** Celdas geohash que cubren la caja (muestreo en rejilla, como `Geo.geohashCells`). */
export function geohashCells(box: BoundingBox, precision = 4): Set<string> {
  const step = 0.08;
  const cells = new Set<string>();
  for (let lat = box.minLat; lat <= box.maxLat + step; lat += step) {
    for (let lon = box.minLon; lon <= box.maxLon + step; lon += step) {
      cells.add(geohash(Math.min(lat, box.maxLat), Math.min(lon, box.maxLon), precision));
    }
  }
  return cells;
}

function perpendicularDistance(p: TrackPoint, a: TrackPoint, b: TrackPoint): number {
  const kx = 111_320 * Math.cos((a.lat * Math.PI) / 180);
  const ky = 110_540;
  const bx = (b.lon - a.lon) * kx, by = (b.lat - a.lat) * ky;
  const px = (p.lon - a.lon) * kx, py = (p.lat - a.lat) * ky;
  const len2 = bx * bx + by * by;
  if (len2 <= 0) return Math.hypot(px, py);
  const t = Math.max(0, Math.min(1, (px * bx + py * by) / len2));
  return Math.hypot(px - t * bx, py - t * by);
}

/**
 * Douglas-Peucker (tolerancia en metros). Los índices de `keeping` se conservan siempre
 * (los puntos más cercanos a cada cumbre). Mismo orden de trabajo que `Geo.simplify`.
 */
export function simplify(points: TrackPoint[], tolerance: number, keeping: Iterable<number> = []): TrackPoint[] {
  if (points.length <= 2) return points;
  const keep = new Array<boolean>(points.length).fill(false);
  const anchors = [...new Set([0, points.length - 1, ...[...keeping].filter((i) => i >= 0 && i < points.length)])].sort((a, b) => a - b);
  for (const i of anchors) keep[i] = true;
  const stack: [number, number][] = [];
  for (let k = 0; k + 1 < anchors.length; k++) if (anchors[k + 1]! - anchors[k]! > 1) stack.push([anchors[k]!, anchors[k + 1]!]);
  while (stack.length) {
    const [start, end] = stack.pop()!;
    let maxDist = 0;
    let index = start;
    for (let i = start + 1; i < end; i++) {
      const d = perpendicularDistance(points[i]!, points[start]!, points[end]!);
      if (d > maxDist) { maxDist = d; index = i; }
    }
    if (maxDist > tolerance) {
      keep[index] = true;
      if (index - start > 1) stack.push([start, index]);
      if (end - index > 1) stack.push([index, end]);
    }
  }
  return points.filter((_, i) => keep[i]);
}

/** Distancia total de la ruta. */
export function trackDistance(points: TrackPoint[]): number {
  let d = 0;
  for (let i = 1; i < points.length; i++) d += pointDistance(points[i - 1]!, points[i]!);
  return d;
}

/** Desnivel positivo con histéresis para el ruido (como `ParsedTrack.elevationGain`). */
export function elevationGain(points: TrackPoint[], threshold = 3): number {
  let gain = 0;
  let ref: number | undefined;
  for (const p of points) {
    if (p.ele == null) continue;
    if (ref == null) { ref = p.ele; continue; }
    if (p.ele - ref >= threshold) { gain += p.ele - ref; ref = p.ele; } else if (ref - p.ele >= threshold) ref = p.ele;
  }
  return gain;
}

export const parsedDistance = (t: ParsedTrack) => trackDistance(t.points);
