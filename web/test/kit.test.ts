import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { boundingBox, distance, elevationGain, geohash, geohashCells, simplify } from "../src/kit/geo";
import { detectSummits } from "../src/kit/peakDetector";
import { sportFromStrava, uploadable } from "../src/kit/sport";
import { csvRows, filesSource, NotStravaExport, parseCSV, readExport, readTrack, trackFormat, zipSource, activitySport } from "../src/kit/stravaExport";
import { fingerprint, parseTrackFile, sniffFormat } from "../src/kit/trackFile";
import { parseGPX } from "../src/kit/gpx";
import { parseTCX } from "../src/kit/tcx";
import { parseFIT } from "../src/kit/fit";
import { buildUpload } from "../src/kit/upload";
import { decompress, ZipArchive, ZipError } from "../src/kit/zip";
import { durationS, startTime, TrackParseError, type Peak, type TrackPoint } from "../src/kit/types";

// Los mismos archivos de prueba que SarrioKit: el port tiene que leerlos igual que la app.
const FIXTURES = path.join(__dirname, "../../ios/Packages/SarrioKit/Tests/SarrioKitTests/Fixtures");
const fixture = (name: string) => new Uint8Array(fs.readFileSync(path.join(FIXTURES, name)));
const blob = (name: string) => new Blob([fixture(name)]);
const text = (s: string) => new TextEncoder().encode(s);

const aneto: Peak = { id: 1, name: "Aneto", ele: 3404, lat: 42.6311, lon: 0.6569 };
const maladeta: Peak = { id: 2, name: "Maladeta", ele: 3308, lat: 42.6467, lon: 0.6378 };
const farAway: Peak = { id: 3, name: "Mulhacén", ele: 3479, lat: 37.0531, lon: -3.3114 };
const start = 1_784_000_000_000;

describe("geometría (Geo.swift)", () => {
  it("geohash como el backend y la app", () => {
    expect(geohash(57.64911, 10.40744, 11)).toBe("u4pruydqqvj");
    expect(geohash(42.6311, 0.6569)).toBe("sp86w");
  });

  it("distancia de un grado de latitud", () => {
    expect(Math.abs(distance(0, 0, 1, 0) - 111_195)).toBeLessThan(100);
  });

  it("Douglas-Peucker conserva los extremos y los puntos forzados", () => {
    const line: TrackPoint[] = Array.from({ length: 50 }, (_, i) => ({ lat: 42 + i * 0.0001, lon: 0 }));
    expect(simplify(line, 5)).toEqual([line[0], line[49]]);
    expect(simplify(line, 5, [17, 33])).toEqual([line[0], line[17], line[33], line[49]]);
  });

  it("celdas que cubren una caja", () => {
    const box = boundingBox([{ lat: 42.62, lon: 0.63 }, { lat: 42.65, lon: 0.66 }])!;
    expect(geohashCells(box).has("sp86")).toBe(true);
  });
});

describe("GPX, TCX y FIT", () => {
  it("lee el GPX del Aneto", () => {
    const track = parseGPX(new TextDecoder().decode(fixture("aneto.gpx")));
    expect(track.name).toBe("Aneto desde La Besurta");
    expect(track.points).toHaveLength(6);
    expect(track.points[3]!.ele).toBe(3398);
    expect(startTime(track)).toBeDefined();
    expect(elevationGain(track.points)).toBe(1498);
  });

  it("un GPX sin puntos no vale", () => {
    expect(() => parseGPX('<gpx version="1.1"></gpx>')).toThrow(TrackParseError);
    expect(() => parseGPX("<gpx><trk>")).toThrow(TrackParseError);
  });

  const tcx = `<?xml version="1.0" encoding="UTF-8"?>
<TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
  <Activities>
    <Activity Sport="Running">
      <Id>2026-07-14T05:00:00Z</Id>
      <Lap StartTime="2026-07-14T05:00:00Z">
        <Track>
          <Trackpoint><Time>2026-07-14T05:00:00Z</Time>
            <Position><LatitudeDegrees>42.6476</LatitudeDegrees><LongitudeDegrees>0.6626</LongitudeDegrees></Position>
            <AltitudeMeters>1900</AltitudeMeters></Trackpoint>
          <Trackpoint><Time>2026-07-14T05:00:05Z</Time><HeartRateBpm><Value>120</Value></HeartRateBpm></Trackpoint>
          <Trackpoint><Time>2026-07-14T08:00:00.500Z</Time>
            <Position><LatitudeDegrees>42.6312</LatitudeDegrees><LongitudeDegrees>0.657</LongitudeDegrees></Position>
            <AltitudeMeters>3398</AltitudeMeters></Trackpoint>
        </Track>
      </Lap>
      <Notes>Aneto &amp; Maladeta</Notes>
    </Activity>
  </Activities>
</TrainingCenterDatabase>`;

  it("lee los Trackpoint con posición de un TCX", () => {
    const track = parseTCX(tcx);
    expect(track.points).toHaveLength(2);
    expect(track.points[1]!.ele).toBe(3398);
    expect(track.sport).toBe("running");
    expect(track.name).toBe("Aneto & Maladeta");
    expect(durationS(track)).toBe(3 * 3600 + 0.5);
    expect(sniffFormat(text(tcx))).toBe("tcx");
    expect(parseTrackFile(text(tcx)).points).toHaveLength(2);
  });

  /** FIT pequeño en memoria (como `FITWriter` en los tests de la app). */
  class FITWriter {
    body: number[] = [];
    constructor(readonly bigEndian = false) {}
    bytes(value: number, size: number) {
      const le = Array.from({ length: size }, (_, k) => Math.floor(value / 256 ** k) % 256);
      return this.bigEndian ? le.reverse() : le;
    }
    define(local: number, global: number, fields: [number, number, number][], developer: [number, number, number][] = []) {
      this.body.push(0x40 | (developer.length ? 0x20 : 0) | local);
      this.body.push(0, this.bigEndian ? 1 : 0, ...this.bytes(global, 2), fields.length);
      for (const f of fields) this.body.push(...f);
      if (developer.length) {
        this.body.push(developer.length);
        for (const f of developer) this.body.push(...f);
      }
    }
    data(local: number, values: [number, number][]) {
      this.body.push(local);
      for (const [v, s] of values) this.body.push(...this.bytes(v, s));
    }
    compressed(local: number, offset: number, values: [number, number][]) {
      this.body.push(0x80 | (local << 5) | (offset & 0x1f));
      for (const [v, s] of values) this.body.push(...this.bytes(v, s));
    }
    file() {
      const size = this.body.length;
      const header = [14, 0x20, 0x08, 0x08, size & 0xff, (size >> 8) & 0xff, (size >> 16) & 0xff, (size >> 24) & 0xff, ...text(".FIT"), 0, 0];
      return new Uint8Array([...header, ...this.body, 0, 0]);
    }
  }
  const semicircles = (deg: number) => Math.round(deg / (180 / 2_147_483_648)) >>> 0;
  const fitTime = (ms: number) => ms / 1000 - 631_065_600;

  function sampleFIT(bigEndian = false) {
    const w = new FITWriter(bigEndian);
    w.define(0, 20, [[253, 4, 0x86], [0, 4, 0x85], [1, 4, 0x85], [78, 4, 0x86]]);
    w.data(0, [[fitTime(start), 4], [semicircles(42.6476), 4], [semicircles(0.6626), 4], [(1900 + 500) * 5, 4]]);
    w.data(0, [[fitTime(start) + 3600, 4], [semicircles(42.6312), 4], [semicircles(0.657), 4], [(3398 + 500) * 5, 4]]);
    // Punto sin GPS: se ignora
    w.data(0, [[fitTime(start) + 3700, 4], [0x7fffffff, 4], [0x7fffffff, 4], [0xffffffff, 4]]);
    w.define(1, 18, [[253, 4, 0x86], [5, 1, 0], [6, 1, 0]]);
    w.data(1, [[fitTime(start) + 3800, 4], [17, 1], [0, 1]]);
    return w.file();
  }

  it("lee los record y el deporte de un FIT", () => {
    const track = parseFIT(sampleFIT());
    expect(track.points).toHaveLength(2);
    expect(Math.abs(track.points[1]!.lat - 42.6312)).toBeLessThan(1e-6);
    expect(Math.abs(track.points[1]!.lon - 0.657)).toBeLessThan(1e-6);
    expect(track.points[1]!.ele).toBe(3398);
    expect(track.points[0]!.time).toBe(start);
    expect(track.sport).toBe("hiking");
    expect(sniffFormat(sampleFIT())).toBe("fit");
  });

  it("FIT big endian, encadenados y con coordenadas negativas", () => {
    expect(parseFIT(sampleFIT(true)).points[0]!.ele).toBe(1900);
    const two = new Uint8Array([...sampleFIT(), ...sampleFIT()]);
    expect(parseFIT(two).points).toHaveLength(4);
    const w = new FITWriter();
    w.define(0, 20, [[0, 4, 0x85], [1, 4, 0x85]]);
    w.data(0, [[semicircles(-33.5), 4], [semicircles(-70.25), 4]]);
    const p = parseFIT(w.file()).points[0]!;
    expect(p.lat).toBeCloseTo(-33.5, 6);
    expect(p.lon).toBeCloseTo(-70.25, 6);
  });

  it("hora comprimida y campos de desarrollador", () => {
    const w = new FITWriter();
    const t0 = fitTime(start);
    w.define(0, 20, [[253, 4, 0x86], [0, 4, 0x85], [1, 4, 0x85], [2, 2, 0x84]], [[0, 2, 0]]);
    w.data(0, [[t0, 4], [semicircles(42), 4], [semicircles(0.5), 4], [(1000 + 500) * 5, 2], [0xbeef, 2]]);
    w.define(1, 20, [[0, 4, 0x85], [1, 4, 0x85]]);
    w.compressed(1, (t0 + 10) & 0x1f, [[semicircles(42.001), 4], [semicircles(0.501), 4]]);
    const track = parseFIT(w.file());
    expect(track.points).toHaveLength(2);
    expect(track.points[0]!.ele).toBe(1000);
    expect(track.points[1]!.time).toBe(start + 10_000);
  });

  it("rechaza basura", () => {
    expect(() => parseFIT(new Uint8Array(40).fill(7))).toThrow(TrackParseError);
  });
});

describe("cumbres (PeakDetector.swift)", () => {
  it("detecta el Aneto pero no los picos de al lado", () => {
    const track = parseGPX(new TextDecoder().decode(fixture("aneto.gpx")));
    const summits = detectSummits(track.points, [aneto, maladeta, farAway]);
    expect(summits.map((s) => s.peak.name)).toEqual(["Aneto"]);
    expect(summits[0]!.distance).toBeLessThan(40);
  });

  it("no vale pasar por debajo de la cima", () => {
    expect(detectSummits([{ lat: 42.6312, lon: 0.6568, ele: 3100 }], [aneto])).toEqual([]);
  });

  it("sin altitud exige estar más cerca", () => {
    expect(detectSummits([{ lat: 42.6312, lon: 0.6569 }], [aneto])).toHaveLength(1);
    expect(detectSummits([{ lat: 42.6314, lon: 0.6569 }], [aneto])).toEqual([]);
  });
});

describe("subida (ActivityUpload.swift)", () => {
  it("simplifica conservando el punto de la cima", () => {
    const points: TrackPoint[] = Array.from({ length: 200 }, (_, i) => ({
      lat: 42.6 + i * 0.0002,
      lon: 0.657,
      ele: 2000 + i * 5,
      time: start + i * 30_000,
    }));
    const peak: Peak = { id: 7, name: "Cima", ele: 2600, lat: points[120]!.lat, lon: 0.657 };
    const summits = detectSummits(points, [peak]);
    expect(summits).toHaveLength(1);
    const body = buildUpload({ name: "Test", points }, summits, { externalId: "file:x" });
    expect(body.track.length).toBeLessThan(10);
    expect(body.track.some((p) => p[0] === points[120]!.lat)).toBe(true);
    expect(body.startAt).toBe(start);
    expect(body.track.at(-1)![3]).toBe(199 * 30);
    expect(body.ascents).toEqual([{ peakId: 7, summitedAt: points[120]!.time }]);
    expect(body.sportType).toBe("hiking");
    expect(body.durationS).toBe(199 * 30);
    expect(body.title).toBe("Test");
  });

  it("huella FNV-1a de 64 bits igual que en la app", () => {
    // Vectores de referencia de FNV-1a (los mismos en el test de Swift)
    expect(fingerprint(text(""))).toBe("cbf29ce484222325-0");
    expect(fingerprint(text("a"))).toBe("af63dc4c8601ec8c-1");
    expect(fingerprint(text("foobar"))).toBe("85944171f73967e8-6");
    // Y contra una implementación con BigInt en datos largos
    const data = fixture("aneto.gpx");
    let h = 0xcbf29ce484222325n;
    for (const b of data) h = ((h ^ BigInt(b)) * 0x100000001b3n) & 0xffffffffffffffffn;
    expect(fingerprint(data)).toBe(`${h.toString(16).padStart(16, "0")}-${data.length}`);
  });

  it("solo salidas de montaña (SportType.uploadable)", () => {
    const track = (gain: number): TrackPoint[] =>
      Array.from({ length: 51 }, (_, i) => ({ lat: 42 + i * 0.0009, lon: 0.5, ele: 1000 + (gain * i) / 50 }));
    expect(uploadable("hiking", [])).toBe("hiking");
    expect(uploadable("mountaineering", [])).toBe("mountaineering");
    expect(uploadable("trail_running", [])).toBe("trail_running");
    expect(uploadable("cycling", track(800))).toBeNull();
    expect(uploadable("walking", track(50))).toBeNull();
    expect(uploadable("running", track(40))).toBeNull();
    expect(uploadable("running", track(600))).toBe("trail_running");
    expect(uploadable("running", [], 8_000, 50)).toBeNull();
    expect(uploadable(undefined, track(100))).toBe("other");
    expect(uploadable("other", [])).toBe("other");
  });
});

describe("ZIP y exportación de Strava (StravaExport.swift)", () => {
  it("descomprime gzip", async () => {
    const expected = fixture("inflate.txt");
    expect(await decompress(fixture("inflate-l9.txt.gz"), "gzip")).toEqual(expected);
    expect(await decompress(fixture("inflate-l0.txt.gz"), "gzip")).toEqual(expected);
  });

  it("lista y lee las entradas", async () => {
    const zip = await ZipArchive.open(blob("strava-export.zip"));
    expect(zip.entries.map((e) => e.path)).toEqual(["activities.csv", "activities/", "activities/111.gpx.gz", "activities/222.tcx", "media/foto.jpg"]);
    const stored = zip.entry("activities/111.gpx.gz")!;
    expect(stored.method).toBe(0);
    expect(await decompress(await zip.data(stored), "gzip")).toEqual(fixture("aneto.gpx"));
    const csv = new TextDecoder().decode(await zip.data(zip.entry("activities.csv")!));
    expect(csv).toContain("Aneto por La Besurta");
  });

  it("rechaza lo que no es un ZIP", async () => {
    await expect(ZipArchive.open(blob("aneto.gpx"))).rejects.toBeInstanceOf(ZipError);
    await expect(ZipArchive.open(new Blob([]))).rejects.toBeInstanceOf(ZipError);
  });

  it("lee las actividades del CSV", async () => {
    const source = zipSource(await ZipArchive.open(blob("strava-export.zip")));
    const activities = await readExport(source);
    // Sin archivo (pesas) o con el archivo ausente: fuera
    expect(activities.map((a) => a.id)).toEqual(["111", "222"]);
    expect(activities[0]!.name).toBe("Aneto por La Besurta");
    expect(activitySport(activities[0]!)).toBe("hiking");
    expect(activitySport(activities[1]!)).toBe("running");

    const gpx = await readTrack(source, activities[0]!);
    expect(gpx.format).toBe("gpx");
    expect(parseTrackFile(gpx.data, gpx.format).points.length).toBeGreaterThanOrEqual(4);
    // El TCX trae espacios antes de <?xml: se quitan
    const tcx = await readTrack(source, activities[1]!);
    expect(tcx.format).toBe("tcx");
    expect(tcx.data[0]).toBe("<".charCodeAt(0));
    expect(parseTrackFile(tcx.data, tcx.format).points).toHaveLength(2);
  });

  it("sin CSV, todos los archivos de actividad; sin ninguno, no es una exportación", async () => {
    const loose = await readExport(zipSource(await ZipArchive.open(blob("loose-files.zip"))));
    expect(loose.map((a) => a.path)).toEqual(["Mis rutas/aneto.gpx"]);
    await expect(readExport(zipSource(await ZipArchive.open(blob("no-activities.zip"))))).rejects.toBeInstanceOf(NotStravaExport);
    expect(trackFormat("activities/1.fit.gz")).toBe("fit");
    expect(trackFormat("notas.txt")).toBeNull();
  });

  it("también con la carpeta ya descomprimida", async () => {
    const zip = await ZipArchive.open(blob("strava-export.zip"));
    const files = await Promise.all(
      zip.entries.filter((e) => !e.path.endsWith("/")).map(async (e) => ({ path: `export_123/${e.path}`, file: new Blob([(await zip.data(e)) as BlobPart]) })),
    );
    const activities = await readExport(filesSource(files));
    expect(activities.map((a) => a.id)).toEqual(["111", "222"]);
    expect(activities[0]!.path).toBe("export_123/activities/111.gpx.gz");
  });

  it("CSV con comillas", () => {
    expect(parseCSV('\uFEFFa,b,c\n1,"x, ""y""\nz",3\r\n\n')).toEqual([["a", "b", "c"], ["1", 'x, "y"\nz', "3"]]);
  });

  it("columnas en español o por posición", () => {
    const spanish = "ID de la actividad,Fecha de la actividad,Nombre de la actividad,Tipo de actividad,Nombre del archivo\n9,hoy,Monte Perdido,Senderismo,activities/9.fit.gz\n";
    expect(csvRows(spanish)).toEqual([{ id: "9", name: "Monte Perdido", type: "Senderismo", filename: "activities/9.fit.gz" }]);
    const unknown = "a,b,c,d,e\n7,ayer,Bisaurín,Wandern,activities/7.gpx\n";
    expect(csvRows(unknown)).toEqual([{ id: "7", name: "Bisaurín", type: "Wandern", filename: "activities/7.gpx" }]);
  });

  it("tipos de Strava", () => {
    const cases: [string, string][] = [
      ["Hike", "hiking"], ["Trail Run", "trail_running"], ["Run", "running"], ["Walk", "walking"],
      ["Ride", "cycling"], ["Mountain Bike Ride", "cycling"], ["Backcountry Ski", "backcountry_skiing"],
      ["Alpine Ski", "skiing"], ["Snowshoe", "snowshoeing"], ["Rock Climbing", "climbing"],
      ["Senderismo", "hiking"], ["Carrera por montaña", "trail_running"], ["Bicicleta de montaña", "cycling"],
      ["Esquí de travesía", "backcountry_skiing"], ["Raquetas de nieve", "snowshoeing"], ["Weight Training", "other"],
    ];
    for (const [type, sport] of cases) expect(sportFromStrava(type), type).toBe(sport);
  });
});
