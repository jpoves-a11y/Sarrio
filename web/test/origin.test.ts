import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { parseTrackFile } from "../src/kit/trackFile";
import { readOrigin } from "../src/kit/trackOrigin";
import { mide, plannedRouteBody, routeEstimate, suggestsPlanned, timed, timeToReach } from "../src/kit/routeEstimate";
import { sunrise, sunset } from "../src/kit/replay/sun";
import { parseGPX } from "../src/kit/gpx";
import { detectSummits } from "../src/kit/peakDetector";
import type { TrackPoint } from "../src/kit/types";

// Port de TrackOriginTests.swift y RouteEstimateTests.swift: mismos casos y resultados que la app.
const enc = (s: string) => new TextEncoder().encode(s);
const iso = (ms: number) => new Date(ms).toISOString().replace(".000", "");

/** GPX de prueba: `count` puntos hacia el norte, cada `spacing` m y, si hay hora, cada `step` s. */
function gpx(o: { creator: string; link?: string; count: number; spacing: number; step: number | null; start?: number; extensions?: string; route?: boolean }) {
  const start = o.start ?? 1_797_327_202_000;
  let body = "";
  for (let i = 0; i < o.count; i++) {
    const lat = 42 + (i * o.spacing) / 111_195;
    const time = o.step != null ? `<time>${iso(start + i * o.step * 1000)}</time>` : "";
    const ext = o.extensions ? `<extensions><gpxtpx:TrackPointExtension>${o.extensions}</gpxtpx:TrackPointExtension></extensions>` : "";
    const tag = o.route ? "rtept" : "trkpt";
    body += `<${tag} lat="${lat}" lon="0.5"><ele>${1500 + i}</ele>${time}${ext}</${tag}>\n`;
  }
  const meta = o.link ? `<metadata><link href="${o.link}"><text>Ruta</text></link></metadata>` : "";
  const container = o.route ? `<rte>${body}</rte>` : `<trk><name>Prueba</name><trkseg>${body}</trkseg></trk>`;
  return enc(`<?xml version="1.0" encoding="UTF-8"?>
<gpx creator="${o.creator}" version="1.1" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
${meta}${container}
</gpx>`);
}

const now = 1_797_508_800_000; // 17-12-2026

describe("TrackOrigin", () => {
  it("una ruta de Wikiloc es para hacer", () => {
    const track = parseTrackFile(gpx({ creator: "Wikiloc - https://www.wikiloc.com", link: "https://www.wikiloc.com/hiking-trails/moncayo-1", count: 60, spacing: 55, step: 640 }));
    expect(track.clues!.creator).toBe("Wikiloc - https://www.wikiloc.com");
    expect(track.clues!.links).toEqual(["https://www.wikiloc.com/hiking-trails/moncayo-1"]);
    const r = readOrigin(track, now);
    expect(r.verdict).toBe("planned");
    expect(r.reason).toBe("impossibleSpeed");
    expect(r.site).toBe("Wikiloc");
    expect(r.averageSpeed!).toBeLessThan(0.5);
  });

  it("una salida grabada es hecha", () => {
    const track = parseTrackFile(gpx({ creator: "StravaGPX", count: 600, spacing: 0.8, step: 1, extensions: "<gpxtpx:atemp>25</gpxtpx:atemp>" }));
    expect([...track.clues!.sensors]).toEqual(["temperature"]);
    const r = readOrigin(track, now);
    expect(r.verdict).toBe("done");
    expect(r.reason).toBe("sensors");
    expect(r.interval).toBe(1);
    const plain = parseTrackFile(gpx({ creator: "StravaGPX", count: 600, spacing: 0.8, step: 1 }));
    expect(readOrigin(plain, now).verdict).toBe("done");
    expect(readOrigin(plain, now).reason).toBe("recorded");
  });

  it("planificadores, rutas y fechas futuras son para hacer", () => {
    const komoot = readOrigin(parseTrackFile(gpx({ creator: "https://www.komoot.de", count: 50, spacing: 40, step: null })), now);
    expect(komoot.verdict).toBe("planned");
    expect(komoot.reason).toBe("noTimes");
    expect(komoot.site).toBe("Komoot");
    const route = parseTrackFile(gpx({ creator: "OsmAnd", count: 50, spacing: 5, step: 5, route: true }));
    expect(route.clues!.kind).toBe("course");
    expect(readOrigin(route, now).verdict).toBe("planned");
    const future = parseTrackFile(gpx({ creator: "Planificador", count: 300, spacing: 3, step: 3, start: now + 7 * 86_400_000 }));
    expect(readOrigin(future, now).reason).toBe("future");
    const alltrails = parseTrackFile(gpx({ creator: "AllTrails", count: 300, spacing: 5, step: 5 }));
    expect(readOrigin(alltrails, now).verdict).toBe("planned");
    expect(readOrigin(alltrails, now).reason).toBe("routeSite");
  });

  it("horas escasas: no se sabe", () => {
    expect(readOrigin(parseTrackFile(gpx({ creator: "Desconocido", count: 120, spacing: 70, step: 60 })), now).verdict).toBe("unsure");
  });

  it("cursos y actividades de TCX", () => {
    const tcx = (body: string) => enc(`<?xml version="1.0"?><TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">${body}</TrainingCenterDatabase>`);
    const points = Array.from({ length: 120 }, (_, i) => {
      const mm = String(Math.floor(i / 60)).padStart(2, "0"), ss = String(i % 60).padStart(2, "0");
      return `<Trackpoint><Time>2026-12-15T09:${mm}:${ss}Z</Time><Position><LatitudeDegrees>${42 + i * 0.00001}</LatitudeDegrees><LongitudeDegrees>0.5</LongitudeDegrees></Position><HeartRateBpm><Value>120</Value></HeartRateBpm></Trackpoint>`;
    }).join("");
    const activity = parseTrackFile(tcx(`<Activities><Activity Sport="Other"><Lap><Track>${points}</Track></Lap></Activity></Activities>`));
    expect(activity.clues!.kind).toBe("activity");
    expect([...activity.clues!.sensors]).toEqual(["heartRate"]);
    expect(readOrigin(activity, now).verdict).toBe("done");
    const course = parseTrackFile(tcx(`<Courses><Course><Name>Aneto</Name><Track>${points}</Track></Course></Courses>`));
    expect(course.clues!.kind).toBe("course");
    expect(readOrigin(course, now).verdict).toBe("planned");
  });
});

describe("RouteEstimate (MIDE)", () => {
  const line = (elevations: (number | null)[], step = 1000, times = false): TrackPoint[] =>
    elevations.map((e, i) => {
      const p: TrackPoint = { lat: 42 + (i * step) / 111_195, lon: 0.5 };
      if (e != null) p.ele = e;
      if (times) p.time = 1_780_000_000_000 + i * 600_000;
      return p;
    });

  it("llano: la distancia a 4 km/h", () => {
    const e = routeEstimate(line(Array(11).fill(1000)));
    expect(Math.abs(e.distance - 10_000)).toBeLessThan(5);
    expect(Math.abs(e.duration - 2.5 * 3600)).toBeLessThan(10);
  });

  it("la subida suma la mitad del tiempo menor", () => {
    const e = routeEstimate(line([1000, 1200, 1400, 1600, 1800, 2000]));
    expect(Math.abs(e.elevationGain - 1000)).toBeLessThan(0.1);
    expect(e.elevationLoss).toBe(0);
    expect(Math.abs(e.duration - 3.125 * 3600)).toBeLessThan(10);
  });

  it("bajar es más rápido que subir y el ruido no cuenta", () => {
    const up = routeEstimate(line([1000, 1600]));
    const down = routeEstimate(line([1600, 1000]));
    expect(down.elevationLoss).toBe(600);
    expect(down.duration).toBeLessThan(up.duration);
    expect(routeEstimate(line([1000, 1002, 1000, 1002, 1000])).elevationGain).toBe(0);
  });

  it("tiempo hasta un punto de la ruta", () => {
    const points = line([1000, 1200, 1400, 1200, 1000]);
    const t = timeToReach(points[2]!.lat, points[2]!.lon, points)!;
    expect(Math.abs(t - mide(2000, 400, 0))).toBeLessThan(10);
    expect(t).toBeLessThan(routeEstimate(points).duration);
  });

  it("sugiere «para hacer» sin horas o con fechas futuras", () => {
    expect(suggestsPlanned({ points: line([1000, 1100]) })).toBe(true);
    expect(suggestsPlanned({ points: line([1000, 1100], 1000, true) }, 1_800_000_000_000)).toBe(false);
    expect(suggestsPlanned({ points: line([1000, 1100], 1000, true) }, 1_700_000_000_000)).toBe(true);
    expect(suggestsPlanned({ points: [] })).toBe(false);
  });

  it("la ruta por hacer no lleva horas y guarda sus cimas", () => {
    const fixture = path.join(__dirname, "../../ios/Packages/SarrioKit/Tests/SarrioKitTests/Fixtures/aneto.gpx");
    const parsed = parseGPX(fs.readFileSync(fixture, "utf8"));
    const summits = detectSummits(parsed.points, [{ id: 1, name: "Aneto", ele: 3404, lat: 42.6311, lon: 0.6569 }]);
    const body = plannedRouteBody(parsed, summits, { externalId: "file:x" });
    expect(body.peakIds).toEqual([1]);
    expect(body.title).toBe("Aneto desde La Besurta");
    expect(body.track.every((p) => p.length === 3)).toBe(true);
    expect(body.sportType).toBe("hiking");
    expect(body.elevGainM).toBeGreaterThan(1000);
  });
});

describe("GPX para descargar", () => {
  it("se vuelve a leer igual", async () => {
    const { toGPX } = await import("../src/kit/gpxExport");
    const pts: TrackPoint[] = [
      { lat: 42.6, lon: 0.65, ele: 2000, time: 1_784_000_000_000 },
      { lat: 42.61, lon: 0.66, ele: 2100.5, time: 1_784_000_600_000 },
    ];
    const text = toGPX({ name: "Aneto & Maladeta", segments: [pts], withTimes: true });
    const back = parseGPX(text);
    expect(back.name).toBe("Aneto & Maladeta");
    expect(back.points).toEqual(pts);
    expect(back.clues!.creator).toBe("Sarrio");
    expect(parseGPX(toGPX({ name: "Sin horas", segments: [pts] })).points[1]!.time).toBeUndefined();
  });
});

describe("RouteNavigator: horas de paso y luz", () => {
  it("timed: la hora MIDE de cada punto, creciente, y el total", () => {
    const t0 = Date.UTC(2026, 5, 21, 6);
    const points: TrackPoint[] = Array.from({ length: 30 }, (_, i) => ({ lat: 42.6 + i * 0.001, lon: 0.65, ele: 1800 + i * 20 }));
    const out = timed(points, t0);
    expect(out[0]!.time).toBe(t0);
    expect(Math.abs((out.at(-1)!.time! - t0) / 1000 - routeEstimate(points).duration)).toBeLessThan(1);
    expect(out.every((p, i) => i === 0 || p.time! >= out[i - 1]!.time!)).toBe(true);
  });

  it("sale y se pone el sol en Jaca en junio (hora de Madrid)", () => {
    const madrid = 120; // CEST
    const day = Date.UTC(2026, 5, 21, 7); // 9:00 en Madrid
    const jaca = { lat: 42.57, lon: -0.55 };
    const local = (ms: number) => new Date(ms + madrid * 60_000);
    const set = local(sunset(jaca, day, madrid)!);
    expect(set.getUTCHours()).toBe(21);
    expect(set.getUTCMinutes()).toBeGreaterThanOrEqual(40);
    expect(set.getUTCMinutes()).toBeLessThanOrEqual(55);
    const rise = local(sunrise(jaca, day, madrid)!);
    expect(rise.getUTCHours()).toBe(6);
    expect(rise.getUTCMinutes()).toBeGreaterThanOrEqual(20);
    expect(rise.getUTCMinutes()).toBeLessThanOrEqual(40);
  });
});
