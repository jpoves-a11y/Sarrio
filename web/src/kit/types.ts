/** Punto de una ruta GPS (como `TrackPoint` de SarrioKit). `time` en ms desde 1970. */
export interface TrackPoint {
  lat: number;
  lon: number;
  ele?: number;
  time?: number;
}

export type SportType =
  | "hiking"
  | "mountaineering"
  | "trail_running"
  | "running"
  | "walking"
  | "cycling"
  | "backcountry_skiing"
  | "skiing"
  | "snowshoeing"
  | "climbing"
  | "other";

export type Sensor = "heartRate" | "cadence" | "power" | "temperature";

/** Lo que un archivo cuenta de sí mismo (como `TrackClues`): para saber si es una salida o una ruta para hacer. */
export interface TrackClues {
  /** La app o web que lo creó (el `creator` del GPX, el autor del TCX). */
  creator?: string;
  links: string[];
  sensors: Set<Sensor>;
  /** `activity`: grabada (FIT, TCX); `course`: un recorrido para seguir (curso o ruta GPX). */
  kind?: "activity" | "course";
}

export const emptyClues = (): TrackClues => ({ links: [], sensors: new Set() });

/** Lo que se lee de un GPX, FIT o TCX (como `ParsedTrack`). */
export interface ParsedTrack {
  name?: string;
  points: TrackPoint[];
  sport?: SportType;
  clues?: TrackClues;
}

export interface Peak {
  id: number;
  name: string;
  nameEs?: string | null;
  ele?: number | null;
  lat: number;
  lon: number;
  range?: string | null;
}

export class TrackParseError extends Error {
  constructor(readonly kind: "invalidXML" | "invalidFIT" | "unsupportedFormat" | "noPoints", detail = "") {
    super(`${kind}${detail ? `: ${detail}` : ""}`);
  }
}

/** Inicio, fin, duración, distancia y desnivel de una ruta (como `ParsedTrack` en Swift). */
export const startTime = (t: ParsedTrack) => t.points.find((p) => p.time != null)?.time;
export const endTime = (t: ParsedTrack) => {
  for (let i = t.points.length - 1; i >= 0; i--) if (t.points[i]!.time != null) return t.points[i]!.time;
  return undefined;
};
export function durationS(t: ParsedTrack): number | undefined {
  const a = startTime(t);
  const b = endTime(t);
  return a != null && b != null && b > a ? (b - a) / 1000 : undefined;
}
