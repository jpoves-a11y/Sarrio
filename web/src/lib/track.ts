import type { TrackJSON } from "../api/types";
import { pointDistance } from "../kit/geo";
import type { TrackPoint } from "../kit/types";

/** La ruta de `GET /v1/activities/:id` (segmentos `[lat, lon, ele?, t?]`, `t` en s) como puntos. */
export function segmentsFrom(track: TrackJSON, startAt: number): TrackPoint[][] {
  return track.map((seg) =>
    seg
      .filter((p) => p[0] != null && p[1] != null)
      .map((p) => {
        const out: TrackPoint = { lat: p[0]!, lon: p[1]! };
        if (p[2] != null) out.ele = p[2];
        if (p[3] != null) out.time = startAt + p[3] * 1000;
        return out;
      }),
  );
}

/** Distancia acumulada de cada punto (m). */
export function cumulative(points: TrackPoint[]): number[] {
  const out = [0];
  for (let i = 1; i < points.length; i++) out.push(out[i - 1]! + pointDistance(points[i - 1]!, points[i]!));
  return out;
}
