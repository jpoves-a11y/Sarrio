import { elevationGain, trackDistance } from "./geo";
import type { SportType, TrackPoint } from "./types";

/** Deportes como `SportType.swift`. */
export const SPORT_TITLES: Record<SportType, string> = {
  hiking: "Senderismo",
  mountaineering: "Montañismo",
  trail_running: "Trail running",
  running: "Carrera",
  walking: "Caminata",
  cycling: "Ciclismo",
  backcountry_skiing: "Esquí de montaña",
  skiing: "Esquí",
  snowshoeing: "Raquetas",
  climbing: "Escalada",
  other: "Actividad",
};

export const sportTitle = (s: string | null | undefined) => SPORT_TITLES[(s ?? "other") as SportType] ?? "Actividad";

const MOUNTAIN = new Set<SportType>(["hiking", "trail_running", "mountaineering", "snowshoeing", "backcountry_skiing", "climbing"]);
export const isMountain = (s: SportType) => MOUNTAIN.has(s);

/** Una carrera con más de 25 m de desnivel positivo por km es trail. */
export function refined(sport: SportType, distance?: number, gain?: number): SportType {
  if (sport !== "running" || distance == null || distance <= 1000 || gain == null) return sport;
  return gain / (distance / 1000) > 25 ? "trail_running" : "running";
}

/**
 * Con qué deporte se sube una salida de una exportación, o null si no es de montaña.
 * La carrera con mucho desnivel cuenta como trail; sin deporte conocido, se sube.
 */
export function uploadable(sport: SportType | undefined, points: TrackPoint[], distance?: number, gain?: number): SportType | null {
  if (sport == null || sport === "other") return sport ?? "other";
  let result: SportType = sport;
  if (sport === "running") {
    const has = points.length >= 2;
    result = refined(sport, distance ?? (has ? trackDistance(points) : undefined), gain ?? (has ? elevationGain(points) : undefined));
  }
  return isMountain(result) ? result : null;
}

/** Deporte FIT (`sport`, `sub_sport` del mensaje `session`). */
export function sportFromFit(sport: number, subSport?: number): SportType {
  switch (sport) {
    case 1: return subSport === 3 ? "trail_running" : "running";
    case 2: case 21: return "cycling";
    case 11: return "walking";
    case 12: return "backcountry_skiing";
    case 13: case 14: return subSport === 37 ? "backcountry_skiing" : "skiing";
    case 16: return "mountaineering";
    case 17: return "hiking";
    case 31: return "climbing";
    case 35: return "snowshoeing";
    default: return "other";
  }
}

/** Atributo `Sport` de TCX. */
export function sportFromTcx(s: string): SportType {
  switch (s.toLowerCase()) {
    case "running": return "running";
    case "biking": return "cycling";
    default: return "other";
  }
}

/** Tipo de actividad de Strava, en inglés o español («Hike», «Senderismo», «Carrera por montaña»…). */
export function sportFromStrava(type: string): SportType {
  const t = type.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  const has = (...words: string[]) => words.some((w) => t.includes(w));
  if (has("backcountry", "travesia", "skimo", "ski touring", "esqui de montana")) return "backcountry_skiing";
  if (has("snowshoe", "raqueta")) return "snowshoeing";
  if (has("climb", "escalada")) return "climbing";
  if (has("hike", "hiking", "senderismo", "excursion")) return "hiking";
  if (has("ride", "bike", "cycl", "bici", "cicl")) return "cycling";
  if (has("trail", "por montana")) return "trail_running";
  if (has("ski", "esqui", "snowboard")) return "skiing";
  if (has("run", "carrera", "correr")) return "running";
  if (has("walk", "camin", "paseo")) return "walking";
  return "other";
}
