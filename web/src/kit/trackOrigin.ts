import { pointDistance } from "./geo";
import { emptyClues, type ParsedTrack, type Sensor } from "./types";

/**
 * ¿Una salida hecha o una ruta para hacer? (port de `TrackOrigin.swift`): lo que el archivo dice de
 * sí mismo y cómo son sus horas. Referencias: un GPX de Wikiloc (horas estiradas a 0,3 km/h, un
 * punto cada 55 m) y uno de Strava grabado por el reloj (un punto por segundo, con temperatura).
 */
export type Verdict = "done" | "planned" | "unsure";
export type OriginReason = "noTimes" | "course" | "impossibleSpeed" | "future" | "sensors" | "routeSite" | "activityFile" | "recorded" | "none";

export interface OriginReading {
  verdict: Verdict;
  reason: OriginReason;
  site: string | null;
  pointCount: number;
  pointSpacing: number;
  distance: number;
  duration: number | null;
  averageSpeed: number | null;
  interval: number | null;
  sensors: Set<Sensor>;
  start: number | null;
}

const ROUTE_SITES: [string, string][] = [
  ["wikiloc", "Wikiloc"], ["komoot", "Komoot"], ["alltrails", "AllTrails"], ["outdooractive", "Outdooractive"],
  ["gaiagps", "Gaia GPS"], ["mapy.cz", "Mapy.com"], ["mapy.com", "Mapy.com"], ["openrunner", "Openrunner"],
  ["plotaroute", "Plotaroute"], ["ridewithgps", "Ride with GPS"], ["caltopo", "CalTopo"], ["visorando", "Visorando"],
  ["trailforks", "Trailforks"], ["bikemap", "Bikemap"], ["routeyou", "RouteYou"], ["viewranger", "ViewRanger"],
  ["onthegomap", "On The Go Map"], ["footpath", "Footpath"], ["utagawavtt", "UtagawaVTT"],
];
const PLAUSIBLE = [0.5, 60] as const;
const RECORDING_INTERVAL = 30;

const median = (values: number[]) => (values.length ? [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)]! : null);

export function readOrigin(track: ParsedTrack, now = Date.now()): OriginReading {
  const clues = track.clues ?? emptyClues();
  const points = track.points;
  const gaps: number[] = [];
  for (let i = 1; i < points.length; i++) gaps.push(pointDistance(points[i - 1]!, points[i]!));
  const distance = gaps.reduce((s, g) => s + g, 0);
  const times = points.filter((p) => p.time != null).map((p) => p.time!);
  const intervals: number[] = [];
  for (let i = 1; i < times.length; i++) if (times[i]! > times[i - 1]!) intervals.push((times[i]! - times[i - 1]!) / 1000);
  const duration = times.length >= 2 ? (times.at(-1)! - times[0]!) / 1000 : null;
  const speed = duration != null && duration > 60 ? (distance / duration) * 3.6 : null;
  const interval = median(intervals);
  const haystack = [clues.creator ?? "", ...clues.links].join(" ").toLowerCase();
  const site = ROUTE_SITES.find(([m]) => haystack.includes(m))?.[1] ?? null;
  const plausible = (v: number) => v >= PLAUSIBLE[0] && v <= PLAUSIBLE[1];

  const hasTimes = times.length * 2 >= points.length && times.length >= 2;
  let verdict: Verdict, reason: OriginReason;
  if (!hasTimes) [verdict, reason] = ["planned", "noTimes"];
  else if (clues.kind === "course") [verdict, reason] = ["planned", "course"];
  else if (speed != null && distance > 1000 && !plausible(speed)) [verdict, reason] = ["planned", "impossibleSpeed"];
  else if (times[0]! > now + 3_600_000) [verdict, reason] = ["planned", "future"];
  else if (clues.sensors.size) [verdict, reason] = ["done", "sensors"];
  else if (site) [verdict, reason] = ["planned", "routeSite"];
  else if (clues.kind === "activity") [verdict, reason] = ["done", "activityFile"];
  else if (interval != null && interval <= RECORDING_INTERVAL && speed != null && plausible(speed)) [verdict, reason] = ["done", "recorded"];
  else [verdict, reason] = ["unsure", "none"];

  return {
    verdict,
    reason,
    site,
    pointCount: points.length,
    pointSpacing: median(gaps) ?? 0,
    distance,
    duration,
    averageSpeed: speed,
    interval,
    sensors: clues.sensors,
    start: times[0] ?? null,
  };
}

/** La razón en una frase, para la tarjeta que pregunta o confirma (como la app). */
export function originReasonText(r: OriginReading): string {
  switch (r.reason) {
    case "noTimes": return r.site ? `Viene de ${r.site} y no trae horas: parece una ruta para hacer.` : "No trae horas: parece una ruta para hacer.";
    case "course": return "Es un recorrido para seguir, no una salida grabada.";
    case "impossibleSpeed": return r.site ? `Viene de ${r.site} y sus horas no son de una salida real.` : "Sus horas no son de una salida real.";
    case "future": return "Tiene fecha del futuro: parece una ruta para hacer.";
    case "sensors": return "Trae datos del reloj (pulso, cadencia…): es una salida hecha.";
    case "routeSite": return `Viene de ${r.site}: parece una ruta para hacer.`;
    case "activityFile": return "Es una actividad grabada.";
    case "recorded": return "Está grabada punto a punto: es una salida hecha.";
    default: return "No está claro si la has hecho o si la quieres hacer.";
  }
}
