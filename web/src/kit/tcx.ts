import { sportFromTcx } from "./sport";
import { localName, parseISODate, sax } from "./xml";
import { TrackParseError, type ParsedTrack, type SportType, type TrackPoint } from "./types";

/** TCX (Training Center XML): `Trackpoint` con posición, altitud y hora (como `TCXParser.swift`). */
export function parseTCX(xml: string): ParsedTrack {
  const points: TrackPoint[] = [];
  let text = "";
  let lat: number | undefined, lon: number | undefined, ele: number | undefined, time: number | undefined;
  let inTrackpoint = false;
  let sport: SportType | undefined;
  let notes: string | undefined;
  const num = (v: string) => (v !== "" && Number.isFinite(Number(v)) ? Number(v) : undefined);

  try {
    sax(xml, {
      open(raw, attrs) {
        text = "";
        const tag = localName(raw);
        if (tag === "Trackpoint") {
          inTrackpoint = true;
          lat = lon = ele = time = undefined;
        } else if (tag === "Activity" && sport == null && attrs.Sport != null) {
          sport = sportFromTcx(attrs.Sport);
        }
      },
      text(v) {
        text += v;
      },
      close(raw) {
        const value = text.trim();
        const tag = localName(raw);
        if (inTrackpoint) {
          if (tag === "LatitudeDegrees") lat = num(value);
          else if (tag === "LongitudeDegrees") lon = num(value);
          else if (tag === "AltitudeMeters") ele = num(value);
          else if (tag === "Time") time = parseISODate(value);
        } else if (tag === "Notes" && notes == null && value) {
          notes = value;
        }
        if (tag === "Trackpoint") {
          // Los puntos sin posición (pulso en cinta) se ignoran
          if (lat != null && lon != null) {
            const p: TrackPoint = { lat, lon };
            if (ele != null) p.ele = ele;
            if (time != null) p.time = time;
            points.push(p);
          }
          inTrackpoint = false;
        }
        text = "";
      },
    });
  } catch (e) {
    throw new TrackParseError("invalidXML", (e as Error).message);
  }
  if (!points.length) throw new TrackParseError("noPoints");
  return { name: notes, points, sport };
}
