import { localName, parseISODate, sax } from "./xml";
import { emptyClues, TrackParseError, type ParsedTrack, type TrackPoint } from "./types";

/** GPX 1.0/1.1: `trkpt` y, si no hay, `rtept` (como `GPXParser.swift`). */
export function parseGPX(xml: string): ParsedTrack {
  const points: TrackPoint[] = [];
  const routePoints: TrackPoint[] = [];
  let current: TrackPoint | null = null;
  let currentIsRoute = false;
  let text = "";
  let name: string | undefined;
  let inTrackOrMetadata = false;
  const clues = emptyClues();

  try {
    sax(xml, {
      open(raw, attrs) {
        text = "";
        const tag = localName(raw);
        if (tag === "trkpt" || tag === "rtept") {
          const lat = Number(attrs.lat);
          const lon = Number(attrs.lon);
          if (attrs.lat != null && attrs.lon != null && Number.isFinite(lat) && Number.isFinite(lon)) {
            current = { lat, lon };
            currentIsRoute = tag === "rtept";
          }
        } else if (tag === "trk" || tag === "metadata") {
          inTrackOrMetadata = true;
        } else if (tag === "gpx") {
          if (attrs.creator) clues.creator = attrs.creator;
        } else if (tag === "link") {
          if (attrs.href) clues.links.push(attrs.href);
        } else if (tag === "hr" || tag === "heartrate") clues.sensors.add("heartRate");
        else if (tag === "cad" || tag === "cadence") clues.sensors.add("cadence");
        else if (tag === "power" || tag === "PowerInWatts" || tag === "watts") clues.sensors.add("power");
        else if (tag === "atemp" || tag === "wtemp" || tag === "temp" || tag === "temperature") clues.sensors.add("temperature");
      },
      text(v) {
        text += v;
      },
      close(raw) {
        const value = text.trim();
        switch (localName(raw)) {
          case "ele": {
            const e = Number(value);
            if (current && value !== "" && Number.isFinite(e)) current.ele = e;
            else if (current) delete current.ele;
            break;
          }
          case "time":
            if (current) current.time = parseISODate(value);
            break;
          case "name":
            if (current == null && inTrackOrMetadata && name == null && value) name = value;
            break;
          case "trkpt":
          case "rtept":
            if (current) (currentIsRoute ? routePoints : points).push(current);
            current = null;
            break;
        }
        text = "";
      },
    });
  } catch (e) {
    throw new TrackParseError("invalidXML", (e as Error).message);
  }
  const pts = points.length ? points : routePoints;
  if (!pts.length) throw new TrackParseError("noPoints");
  for (const p of pts) if (p.time === undefined) delete p.time;
  // Solo una ruta (`rte`), sin track: un recorrido para seguir
  if (!points.length) clues.kind = "course";
  return { name, points: pts, clues };
}
