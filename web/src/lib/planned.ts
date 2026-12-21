import type { PlannedRouteDetail } from "../api/types";
import type { TrackPoint } from "../kit/types";
import { segmentsFrom } from "./track";

/** Mañana a las 8:00 (o hoy, si aún no son las 8), como en la app. */
export function defaultDeparture(now = new Date()): number {
  const at8 = new Date(now);
  at8.setHours(8, 0, 0, 0);
  if (at8.getTime() > now.getTime()) return at8.getTime();
  at8.setDate(at8.getDate() + 1);
  return at8.getTime();
}

/** Los puntos de una ruta por hacer (sin horas). */
export const plannedPoints = (d: PlannedRouteDetail): TrackPoint[] =>
  segmentsFrom(d.track, 0)
    .flat()
    .map(({ lat, lon, ele }) => (ele == null ? { lat, lon } : { lat, lon, ele }));
