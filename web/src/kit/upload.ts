import { elevationGain, simplify, trackDistance } from "./geo";
import type { DetectedSummit } from "./peakDetector";
import { refined } from "./sport";
import { durationS, startTime, type ParsedTrack, type SportType } from "./types";

/** Cuerpo de `POST /v1/activities` (como `ActivityUpload.swift`). */
export interface ActivityUploadBody {
  source: "file";
  externalId: string;
  sportType: string;
  title?: string;
  startAt: number;
  durationS?: number;
  distanceM: number;
  elevGainM: number;
  /** `[[lat, lon, ele | null, t | null]]`, con `t` en segundos desde `startAt`. */
  track: (number | null)[][];
  ascents: { peakId: number; summitedAt: number }[];
}

/** Douglas-Peucker a 3 m: conserva la forma y reduce los puntos entre 5 y 10 veces. */
export const SIMPLIFY_TOLERANCE = 3;

export function buildUpload(
  parsed: ParsedTrack,
  summits: DetectedSummit[],
  opts: { externalId: string; sport?: SportType; title?: string; now?: number },
): ActivityUploadBody {
  const start = startTime(parsed) ?? opts.now ?? Date.now();
  const kept = simplify(parsed.points, SIMPLIFY_TOLERANCE, summits.map((s) => s.pointIndex));
  const distanceM = Math.round(trackDistance(parsed.points));
  const elevGainM = Math.round(elevationGain(parsed.points));
  const duration = durationS(parsed);
  const body: ActivityUploadBody = {
    source: "file",
    externalId: opts.externalId,
    // Una carrera con mucho desnivel es trail
    sportType: refined(opts.sport ?? parsed.sport ?? "hiking", distanceM, elevGainM),
    startAt: Math.round(start),
    distanceM,
    elevGainM,
    track: kept.map((p) => [
      Math.round(p.lat * 1e6) / 1e6,
      Math.round(p.lon * 1e6) / 1e6,
      p.ele == null ? null : Math.round(p.ele * 10) / 10,
      p.time == null ? null : Math.round(Math.max(0, (p.time - start) / 1000)),
    ]),
    ascents: summits.map((s) => ({ peakId: s.peak.id, summitedAt: Math.round(s.closestPoint.time ?? start) })),
  };
  const title = opts.title ?? parsed.name;
  if (title) body.title = title.slice(0, 120);
  if (duration != null) body.durationS = Math.round(duration);
  return body;
}
