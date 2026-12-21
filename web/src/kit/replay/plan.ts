import { distance as geoDistance, pointDistance } from "../geo";
import type { TrackPoint } from "../types";

/**
 * La ruta preparada para el vuelo (port de `ReplayPlan.swift`, basado en el replay de KM2):
 * remuestreada a intervalos iguales y suavizada, con la distancia de cada punto, la altitud y una
 * copia mucho más suave para la cámara. Las cumbres de la salida, situadas a lo largo de la ruta.
 */
export interface GeoPoint {
  lat: number;
  lon: number;
}

export const MAX_POINTS = 900;

export class ReplayPlan {
  private constructor(
    readonly points: GeoPoint[],
    readonly elevations: (number | null)[],
    readonly cumulative: number[],
    readonly cameraPoints: GeoPoint[],
    readonly length: number,
    readonly center: GeoPoint,
    /** Lado mayor de la caja de la ruta, en metros. */
    readonly extent: number,
    /** Metros hasta el punto más cercano a cada cumbre, en orden. */
    readonly summitDistances: number[],
  ) {}

  static create(track: TrackPoint[], summits: GeoPoint[] = []): ReplayPlan | null {
    const usable = track.filter((p) => Math.abs(p.lat) <= 90 && Math.abs(p.lon) <= 180 && !(p.lat === 0 && p.lon === 0));
    const valid = withoutKnots(usable);
    if (valid.length < 2) return null;

    const raw = [0];
    for (let i = 1; i < valid.length; i++) raw.push(raw[i - 1]! + pointDistance(valid[i - 1]!, valid[i]!));
    const rawLength = raw.at(-1)!;
    if (!(rawLength > 1)) return null;

    // 1. Remuestreo cada `spacing` metros
    const spacing = Math.max(4, rawLength / (MAX_POINTS - 1));
    const resampled: GeoPoint[] = [];
    const resampledEle: (number | null)[] = [];
    let segment = 0;
    for (let target = 0; target < rawLength; target += spacing) {
      while (segment < valid.length - 2 && raw[segment + 1]! < target) segment++;
      const a = valid[segment]!, b = valid[segment + 1]!;
      const span = raw[segment + 1]! - raw[segment]!;
      const f = span > 0 ? (target - raw[segment]!) / span : 0;
      resampled.push({ lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f });
      resampledEle.push(a.ele != null && b.ele != null ? a.ele + (b.ele - a.ele) * f : (a.ele ?? b.ele ?? null));
    }
    const last = valid[valid.length - 1]!;
    resampled.push({ lat: last.lat, lon: last.lon });
    resampledEle.push(last.ele ?? null);

    // 2. Media móvil de ~40 m (los extremos quietos); la altitud, de ~60 m
    const smoothed = movingAveragePoints(resampled, Math.max(1, Math.round(20 / spacing)));
    const smoothedEle = movingAverageValues(resampledEle, Math.max(1, Math.round(30 / spacing)));

    const distances = [0];
    for (let i = 1; i < smoothed.length; i++) distances.push(distances[i - 1]! + geoDistance(smoothed[i - 1]!.lat, smoothed[i - 1]!.lon, smoothed[i]!.lat, smoothed[i]!.lon));
    const total = distances.at(-1)!;
    if (!(total > 1)) return null;

    let minLat = Infinity, maxLat = -Infinity, minLon = Infinity, maxLon = -Infinity;
    for (const p of smoothed) {
      minLat = Math.min(minLat, p.lat);
      maxLat = Math.max(maxLat, p.lat);
      minLon = Math.min(minLon, p.lon);
      maxLon = Math.max(maxLon, p.lon);
    }
    const midLat = (minLat + maxLat) / 2;
    const height = (maxLat - minLat) * 111_320;
    const width = (maxLon - minLon) * 111_320 * Math.cos((midLat * Math.PI) / 180);

    // 3. El camino de la cámara: media móvil de ±2,5 % de la ruta (70-380 m), con sumas prefijas;
    //    la ventana se estrecha en los extremos para empezar y acabar sobre la ruta
    const cameraHalf = Math.max(1, Math.round(Math.min(380, Math.max(70, total * 0.025)) / spacing));
    const prefixLat = [0], prefixLon = [0];
    for (const p of smoothed) {
      prefixLat.push(prefixLat.at(-1)! + p.lat);
      prefixLon.push(prefixLon.at(-1)! + p.lon);
    }
    const camera: GeoPoint[] = [];
    for (let i = 0; i < smoothed.length; i++) {
      const half = Math.min(cameraHalf, i, smoothed.length - 1 - i);
      const from = i - half, to = i + half;
      const n = to - from + 1;
      camera.push({ lat: (prefixLat[to + 1]! - prefixLat[from]!) / n, lon: (prefixLon[to + 1]! - prefixLon[from]!) / n });
    }

    const summitDistances = summits
      .map((s) => {
        let best = 0, bestD = Infinity;
        smoothed.forEach((p, i) => {
          const d = geoDistance(p.lat, p.lon, s.lat, s.lon);
          if (d < bestD) {
            bestD = d;
            best = i;
          }
        });
        return distances[best]!;
      })
      .sort((a, b) => a - b);

    return new ReplayPlan(smoothed, smoothedEle, distances, camera, total, { lat: midLat, lon: (minLon + maxLon) / 2 }, Math.max(height, width, 200), summitDistances);
  }

  private segment(d: number): number {
    let low = 0, high = this.cumulative.length - 1;
    while (high - low > 1) {
      const mid = (low + high) >> 1;
      if (this.cumulative[mid]! <= d) low = mid;
      else high = mid;
    }
    return low;
  }

  private fraction(d: number): { i: number; j: number; f: number } {
    const x = Math.min(Math.max(0, d), this.length);
    const i = this.segment(x);
    const j = Math.min(i + 1, this.cumulative.length - 1);
    const span = this.cumulative[j]! - this.cumulative[i]!;
    return { i, j, f: span > 0 ? (x - this.cumulative[i]!) / span : 0 };
  }

  private interpolate(along: GeoPoint[], d: number): GeoPoint {
    const { i, j, f } = this.fraction(d);
    return { lat: along[i]!.lat + (along[j]!.lat - along[i]!.lat) * f, lon: along[i]!.lon + (along[j]!.lon - along[i]!.lon) * f };
  }

  /** Dónde está el montañero tras `d` metros. */
  coordinate(d: number): GeoPoint {
    return this.interpolate(this.points, d);
  }

  /** Altitud tras `d` metros (null sin datos). */
  elevation(d: number): number | null {
    const { i, j, f } = this.fraction(d);
    const a = this.elevations[i], b = this.elevations[j];
    if (a == null) return b ?? null;
    if (b == null) return a;
    return a + (b - a) * f;
  }

  /** Desnivel positivo hasta `d` (histéresis de 3 m). */
  elevationGain(d: number): number {
    const last = this.segment(Math.min(Math.max(0, d), this.length));
    let gain = 0;
    let ref: number | null = null;
    for (let k = 0; k <= last; k++) {
      const e = this.elevations[k];
      if (e == null) continue;
      if (ref == null) {
        ref = e;
        continue;
      }
      if (e - ref >= 3) {
        gain += e - ref;
        ref = e;
      } else if (ref - e >= 3) ref = e;
    }
    return gain;
  }

  /** Dónde mira la cámara cuando el montañero va por `d`. */
  cameraCoordinate(d: number): GeoPoint {
    return this.interpolate(this.cameraPoints, d);
  }

  /** Rumbo de la cámara: por la ruta suavizada, mirando bastante por delante. */
  cameraBearing(d: number): number {
    return bearing(this.cameraCoordinate(d - 100), this.cameraCoordinate(d + 350));
  }
}

export function bearing(from: GeoPoint, to: GeoPoint): number {
  const r = Math.PI / 180;
  const lat1 = from.lat * r, lat2 = to.lat * r;
  const dLon = (to.lon - from.lon) * r;
  const y = Math.sin(dLon) * Math.cos(lat2);
  const x = Math.cos(lat1) * Math.sin(lat2) - Math.sin(lat1) * Math.cos(lat2) * Math.cos(dLon);
  const deg = (Math.atan2(y, x) * 180) / Math.PI;
  return deg < 0 ? deg + 360 : deg;
}

function movingAveragePoints(values: GeoPoint[], half: number): GeoPoint[] {
  if (values.length <= 2 * half + 1) return values;
  const out = values.slice();
  for (let i = 1; i < values.length - 1; i++) {
    const from = Math.max(0, i - half), to = Math.min(values.length - 1, i + half);
    let lat = 0, lon = 0;
    for (let k = from; k <= to; k++) {
      lat += values[k]!.lat;
      lon += values[k]!.lon;
    }
    const n = to - from + 1;
    out[i] = { lat: lat / n, lon: lon / n };
  }
  return out;
}

function movingAverageValues(values: (number | null)[], half: number): (number | null)[] {
  if (values.length <= 2 * half + 1) return values;
  return values.map((_, i) => {
    let sum = 0, n = 0;
    for (let k = Math.max(0, i - half); k <= Math.min(values.length - 1, i + half); k++) {
      const v = values[k];
      if (v != null) {
        sum += v;
        n++;
      }
    }
    return n ? sum / n : null;
  });
}

/**
 * La ruta sin los «nudos» del GPS (paradas, mala señal): se quitan los puntos a menos de 3 m del
 * último guardado y se corta el tramo que vuelve a menos de 12 m de un punto de los últimos 100 m
 * tras recorrer más de 25 m y el triple de su dispersión, sin alejarse más de 20 m. Igual que KM2.
 */
export function withoutKnots(track: TrackPoint[]): TrackPoint[] {
  if (track.length <= 2) return track;
  const kx = Math.cos((track[0]!.lat * Math.PI) / 180) * 111_320;
  const ky = 110_574;
  const flat = (p: TrackPoint) => ({ x: p.lon * kx, y: p.lat * ky });
  const gap = (a: { x: number; y: number }, b: { x: number; y: number }) => Math.hypot(a.x - b.x, a.y - b.y);

  const kept = [track[0]!];
  const keptFlat = [flat(track[0]!)];
  const along = [0];
  for (const p of track.slice(1)) {
    const point = flat(p);
    if (gap(point, keptFlat.at(-1)!) < 3) continue;
    const here = along.at(-1)! + gap(keptFlat.at(-1)!, point);
    let cut: number | null = null;
    for (let j = keptFlat.length - 2; j >= 0 && here - along[j]! <= 100; j--) {
      const back = gap(keptFlat[j]!, point);
      const path = here - along[j]!;
      if (back < 12 && path > 25) {
        let spread = back;
        for (let k = j + 1; k < keptFlat.length; k++) spread = Math.max(spread, gap(keptFlat[k]!, keptFlat[j]!));
        if (spread <= 20 && path > 3 * spread) cut = j;
      }
    }
    if (cut != null) {
      kept.length = cut + 1;
      keptFlat.length = cut + 1;
      along.length = cut + 1;
    }
    const end = keptFlat.at(-1)!;
    if (gap(point, end) < 3) continue;
    along.push(along.at(-1)! + gap(end, point));
    kept.push(p);
    keptFlat.push(point);
  }
  if (kept.length >= 2) kept[kept.length - 1] = track[track.length - 1]!;
  return kept;
}
