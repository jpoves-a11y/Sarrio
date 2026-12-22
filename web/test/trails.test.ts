import { describe, expect, it } from "vitest";
import { distance } from "../src/kit/geo";
import { analyzeRoute, routeDuration, routeStats, warningTitle } from "../src/kit/trails/analysis";
import {
  accessOf,
  chained,
  decodeOverpass,
  expectedSize,
  isPaid,
  mergeTrailData,
  OverpassError,
  overpassQuery,
  placeTitle,
  surfaceOf,
  tileAt,
  tileBox,
  tileKey,
  tileRectangles,
  tilesCovering,
  wayInfo,
  wayKind,
  type GeoPoint,
  type MarkedRoute,
  type TrailData,
  type TrailPlace,
  type TrailTile,
  type TrailWay,
} from "../src/kit/trails/data";
import { following, metersWhere, readWaypoints, routeDistance, RouteDesigner, waypoint, type Ending, type RouteDesign } from "../src/kit/trails/design";
import { routeDistance as fmtDistance } from "../src/kit/trails/labels";
import { defaultProfile, densify, toblerSpeed, TrailNetwork, TrailRouter, type RouteProfile } from "../src/kit/trails/router";
import { alternatives, approaches, labelPoints, nearbyPeaks, shared, starts } from "../src/kit/trails/suggestions";

// Port de RouteDesignerTests.swift y TrailTilesTests.swift, con los mismos valores esperados.

const meter = 1 / 111_195;
const cosLat = Math.cos((42 * Math.PI) / 180);

/** Un punto a `north` m al norte y `east` m al este de (42, 0.5). */
const at = (north: number, east = 0): GeoPoint => ({ lat: 42 + north * meter, lon: 0.5 + (east * meter) / cosLat });

/** Un camino con un nodo cada 100 m a lo largo de las esquinas dadas (metros norte, este). */
function way(id: number, firstNode: number, corners: [number, number][], tags: Record<string, string>): TrailWay {
  const points: GeoPoint[] = [];
  for (let c = 1; c < corners.length; c++) {
    const a = corners[c - 1]!, b = corners[c]!;
    const length = Math.hypot(b[0] - a[0], b[1] - a[1]);
    const steps = Math.max(1, Math.trunc(length / 100));
    for (let k = 0; k < steps; k++) {
      const t = k / steps;
      points.push(at(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t));
    }
  }
  const last = corners.at(-1)!;
  points.push(at(last[0], last[1]));
  return { id, nodeIds: points.map((_, i) => firstNode + i), points, tags };
}

/** Une dos caminos por sus extremos. */
function share(a: TrailWay, b: TrailWay) {
  b.nodeIds[0] = a.nodeIds[0]!;
  b.nodeIds[b.nodeIds.length - 1] = a.nodeIds.at(-1)!;
}

const rising = (lat: number) => 1_000 + (0.2 * (lat - 42)) / meter;
const flat = () => 1_000;

/** La cima a 2 km al norte, 400 m más arriba: una canal directa (T5) y una pista que da la vuelta (3,6 km). */
function summitData(): TrailData {
  const direct = way(1, 100, [[0, 0], [2_000, 0]], { highway: "path", sac_scale: "demanding_alpine_hiking" });
  const track = way(2, 200, [[0, 0], [0, 800], [2_000, 800], [2_000, 0]], { highway: "track", tracktype: "grade2" });
  share(direct, track);
  return { ways: [direct, track], routes: [], places: [] };
}

function design(points: GeoPoint[], ending: Ending = "sameWay", profile: RouteProfile = defaultProfile()): RouteDesign {
  return { waypoints: points.map((p, i) => waypoint(p, i === 0 ? "start" : "summit", { name: i === 0 ? null : `Cima ${i}` })), ending, profile };
}

const place = (id: string, kind: TrailPlace["kind"], point: GeoPoint, name: string | null, tags: Record<string, string> = {}): TrailPlace => ({ id, kind, point, name, tags });
const d = (a: GeoPoint, b: GeoPoint) => distance(a.lat, a.lon, b.lat, b.lon);

describe("RouteDesigner", () => {
  it("respeta la dificultad máxima", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const safe = designer.compute(design([at(0), at(2_000)]));
    expect(Math.abs(routeDistance(safe) - 7_200)).toBeLessThan(20);
    const climbing = designer.compute(design([at(0), at(2_000)], "sameWay", { ...defaultProfile(), maxDifficulty: 6 }));
    expect(Math.abs(routeDistance(climbing) - 4_000)).toBeLessThan(20);
  });

  it("finales: circular, solo ida e ida y vuelta", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const profile = { ...defaultProfile(), maxDifficulty: 6 as const };
    const loop = designer.compute(design([at(0), at(2_000)], "otherWay", profile));
    expect(Math.abs(routeDistance(loop) - 5_600)).toBeLessThan(20);
    expect(loop.returnStart).not.toBeNull();
    const oneWay = designer.compute(design([at(0), at(2_000)], "none"));
    expect(Math.abs(routeDistance(oneWay) - 3_600)).toBeLessThan(20);
    expect(oneWay.returnStart).toBeNull();
    const back = designer.compute(design([at(0), at(2_000)], "sameWay"));
    expect(back.points[0]).toEqual(back.points.at(-1));
  });

  it("pasa por caminos privados, avisa y ofrece la alternativa", () => {
    const fence = way(1, 100, [[0, 0], [1_000, 0]], { highway: "track", access: "private", name: "Finca Las Eras" });
    const detour = way(2, 200, [[0, 0], [0, 400], [1_000, 400], [1_000, 0]], { highway: "track" });
    share(fence, detour);
    const designer = new RouteDesigner(new TrailNetwork({ ways: [fence, detour], routes: [], places: [] }, flat));
    const plan = design([at(0), at(1_000)], "none");
    const route = designer.compute(plan);
    expect(Math.abs(routeDistance(route) - 1_000)).toBeLessThan(10);

    const analysis = analyzeRoute(route, plan.waypoints, [], flat);
    expect(Math.abs(analysis.privateMeters - 1_000)).toBeLessThan(10);
    expect(analysis.privateNames).toEqual(["Finca Las Eras"]);
    expect(analysis.warnings.some((w) => w.kind === "privateWay")).toBe(true);

    const alts = alternatives(plan, route, designer);
    expect(alts[0]?.kind).toBe("avoidPrivate");
    expect(Math.abs(alts[0]!.extra - 800)).toBeLessThan(20);

    const around = designer.compute({ ...plan, profile: { ...plan.profile, avoidPrivate: true } });
    expect(metersWhere(around, (s) => s.access === "restricted")).toBeLessThan(1);
  });

  it("prefiere las rutas señalizadas", () => {
    const shortcut = way(1, 100, [[0, 0], [1_000, 0]], { highway: "path" });
    const marked = way(2, 200, [[0, 0], [500, 200], [1_000, 0]], { highway: "path" });
    share(shortcut, marked);
    const gr: MarkedRoute = { id: 11, name: "Senda Pirenaica", ref: "GR 11", network: "nwn", wayIds: [2] };
    const data: TrailData = { ways: [shortcut, marked], routes: [gr], places: [] };
    const designer = new RouteDesigner(new TrailNetwork(data, flat));
    const plan = design([at(0), at(1_000)], "none");
    const route = designer.compute(plan);
    expect(routeDistance(route)).toBeGreaterThan(1_050);
    const analysis = analyzeRoute(route, plan.waypoints, [], flat);
    expect(analysis.routes[analysis.markedRoutes[0]!.key]!.ref).toBe("GR 11");
    const direct = designer.compute(design([at(0), at(1_000)], "none", { ...defaultProfile(), preferMarked: false }));
    expect(Math.abs(routeDistance(direct) - 1_000)).toBeLessThan(10);
  });

  it("reutiliza las etapas que no cambian", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const plan = design([at(0), at(0, 800), at(2_000, 800)], "none");
    designer.compute(plan);
    expect(designer.cachedLegs).toBe(2);
    const moved = at(1_500, 800);
    plan.waypoints[2] = { ...plan.waypoints[2]!, lat: moved.lat, lon: moved.lon };
    designer.compute(plan);
    expect(designer.cachedLegs).toBe(3);
  });

  it("una etapa sin camino va recta y avisa", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const plan = design([at(0), at(9_000, 9_000)], "none");
    const route = designer.compute(plan);
    expect(route.issues).toEqual([{ leg: 1, failure: "toTooFar" }]);
    expect(route.segments.at(-1)!.missing).toBe(true);
    const analysis = analyzeRoute(route, plan.waypoints, [], rising);
    expect(analysis.warnings[0]).toEqual({ kind: "missingPath", count: 1 });
  });

  it("los repartos suman la distancia", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const plan = design([at(-60), at(2_000, -150)], "sameWay");
    const route = designer.compute(plan);
    const analysis = analyzeRoute(route, plan.waypoints, [], rising);
    const kinds = analysis.kinds.reduce((s, k) => s + k.meters, 0);
    expect(Math.abs(kinds - analysis.distance)).toBeLessThan(1);
    expect(analysis.kinds[0]!.key).toBe("track");
    expect(analysis.surfaces[0]!.key).toBe("gravel");
    expect(analysis.offTrailMeters).toBeGreaterThan(300);
    expect(Math.abs(analysis.gain - 400)).toBeLessThan(15);
    expect(analysis.waypointTimes.length).toBe(2);
    expect(analysis.waypointTimes[1]).toBeGreaterThan(0);
    expect(Math.abs(analysis.maxElevation! - 1_400)).toBeLessThan(5);
    const stats = routeStats(analysis);
    expect(stats.kinds.track).toBeDefined();
    expect(JSON.parse(JSON.stringify(stats))).toEqual(stats);
  });

  it("usa la altitud oficial de la cima", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const plan = design([at(0), at(2_000)], "none");
    plan.waypoints[1]!.ele = 1_450;
    const route = designer.compute(plan);
    expect(analyzeRoute(route, plan.waypoints, [], rising).maxElevation).toBe(1_450);
  });

  it("ordena las salidas por el tiempo andando", () => {
    const router = new TrailRouter(new TrailNetwork(summitData(), rising));
    const places = [
      place("far", "parking", at(-80), "Pueblo"),
      place("near", "parking", at(2_000, 900), "Collado", { fee: "yes" }),
      place("near-area", "parking", at(2_030, 900), "Collado"),
      place("water", "water", at(1_000, 800), null),
    ];
    const found = starts(at(2_000), places, router, defaultProfile());
    expect(found.map((s) => s.place.id)).toEqual(["near", "far"]);
    expect(isPaid(found[0]!.place)).toBe(true);
    expect(found[0]!.distance).toBeLessThan(1_100);
    expect(found[1]!.distance).toBeGreaterThan(3_500);
  });

  /** La cima en (0, 0) con caminos desde el norte (3 km), el este (2,5 km), el sur (3,5 km, pista) y un ramal al noreste. */
  function approachData(): [TrailData, TrailPlace[]] {
    const north = way(1, 100, [[3_000, 0], [0, 0]], { highway: "path" });
    const east = way(2, 200, [[0, 2_500], [0, 0]], { highway: "path" });
    const south = way(3, 300, [[-3_500, 0], [0, 0]], { highway: "track" });
    const spur = way(4, 400, [[1_800, 900], [1_800, 0]], { highway: "path" });
    const summitNode = north.nodeIds.at(-1)!;
    east.nodeIds[east.nodeIds.length - 1] = summitNode;
    south.nodeIds[south.nodeIds.length - 1] = summitNode;
    spur.nodeIds[spur.nodeIds.length - 1] = north.nodeIds[12]!;
    const places = [
      place("north", "parking", at(3_000, 0), "Norte"),
      place("east", "parking", at(0, 2_500), "Este"),
      place("east-bis", "parking", at(60, 2_500), "Este 2"),
      place("south", "trailhead", at(-3_500, 0), "Pista del sur"),
      place("spur", "parking", at(1_800, 900), "Collado"),
      place("water", "water", at(1_000, 0), null),
    ];
    return [{ ways: [north, east, south, spur], routes: [], places: [] }, places];
  }

  it("propone rutas variadas hasta un destino", () => {
    const [data, places] = approachData();
    const designer = new RouteDesigner(new TrailNetwork(data, flat));
    const summit = waypoint(at(0, 0), "summit", { name: "Tuca", peakId: 7, ele: 1_000 });
    const found = approaches(summit, places, designer, defaultProfile());
    expect(found.map((a) => a.place.id)).toEqual(["east", "spur", "south"]);
    for (const a of found) {
      expect(a.design.waypoints.length).toBe(2);
      expect(a.design.waypoints[1]!.peakId).toBe(7);
      expect(a.design.ending).toBe("sameWay");
      expect(a.route.issues).toEqual([]);
      expect(a.route.points[0]).toEqual(a.route.points.at(-1));
    }
    expect(found[0]!.design.waypoints[0]!.kind).toBe("parking");
    expect(found[0]!.design.waypoints[0]!.name).toBe("Aparcamiento Este");
    expect(found[2]!.design.waypoints[0]!.kind).toBe("start");
    expect(Math.abs(routeDistance(found[0]!.route) - 5_000)).toBeLessThan(30);
    expect(approaches(summit, places, designer, defaultProfile(), { limit: 1 }).map((a) => a.place.id)).toEqual(["east"]);
    expect(approaches(summit, [], designer, defaultProfile())).toEqual([]);
  });

  it("mide los tramos compartidos", () => {
    const line = [at(0, 0), at(1_000, 0)];
    expect(shared(line, line)).toBe(1);
    expect(shared(line, [at(0, 500), at(1_000, 500)])).toBe(0);
    const half = shared(line, [at(500, 0), at(1_000, 0)]);
    expect(half).toBeGreaterThan(0.45);
    expect(half).toBeLessThan(0.56);
  });

  it("pone las etiquetas lejos del destino y entre sí", () => {
    const summit = at(0, 0);
    const lines = [[at(0, 2_000), summit], [at(2_000, 0), summit]];
    const labels = labelPoints(lines, [summit]);
    expect(labels.length).toBe(2);
    labels.forEach((label, i) => {
      const fromStart = d(lines[i]![0]!, label);
      expect(fromStart).toBeGreaterThanOrEqual(480);
      expect(fromStart).toBeLessThanOrEqual(1_020);
    });
    expect(labelPoints([[]], [summit])).toEqual([summit]);
  });

  it("propone cimas junto a la ruta", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const route = designer.compute(design([at(0), at(2_000)], "sameWay"));
    const peak = (id: number, name: string, ele: number, p: GeoPoint) => ({ id, name, ele, lat: p.lat, lon: p.lon });
    const peaks = [peak(1, "Tuca", 1_300, at(1_000, 1_000)), peak(2, "Lejos", 1_800, at(1_000, 3_000)), peak(3, "Encima", 1_100, at(500, 800))];
    const nearby = nearbyPeaks(peaks, route, new Set());
    expect(nearby.map((n) => n.peak.id)).toEqual([1]);
    expect(Math.abs(nearby[0]!.distance - 200)).toBeLessThan(5);
    expect(nearby[0]!.insertAt).toBe(1);
  });

  it("encuentra los sitios junto a la ruta", () => {
    const designer = new RouteDesigner(new TrailNetwork(summitData(), rising));
    const plan = design([at(0), at(2_000)], "none");
    const route = designer.compute(plan);
    const places = [place("spring", "water", at(500, 820), "Fuente del Hayedo"), place("view", "viewpoint", at(500, 1_200), null)];
    const analysis = analyzeRoute(route, plan.waypoints, places, rising);
    expect(analysis.places.map((p) => p.place.id)).toEqual(["spring"]);
    expect(Math.abs(analysis.places[0]!.along - 1_300)).toBeLessThan(30);
  });

  it("sigue una ruta señalizada", () => {
    const a = way(1, 100, [[0, 0], [2_000, 0]], { highway: "path" });
    const b = way(2, 300, [[4_000, 0], [2_000, 0]], { highway: "path" });
    const route: MarkedRoute = { id: 1, name: null, ref: "PR-HU 12", network: "rwn", wayIds: [1, 2] };
    const line = chained(route, [a, b]);
    expect(line.length).toBe(41);
    expect(d(line.at(-1)!, at(4_000))).toBeLessThan(1);
    const plan = following(line, route.ref);
    expect(plan.waypoints[0]!.kind).toBe("start");
    expect(plan.waypoints.length).toBe(4);
    expect(plan.ending).toBe("none");
  });

  it("lee las etiquetas de cada camino", () => {
    expect(surfaceOf({}, "lane", null)).toBe("paved");
    expect(surfaceOf({ tracktype: "grade2" }, "track", null)).toBe("gravel");
    expect(surfaceOf({}, "path", null)).toBe("unknown");
    expect(surfaceOf({}, "path", 4)).toBe("rock");
    expect(surfaceOf({ surface: "scree" }, "path", null)).toBe("rock");
    expect(accessOf({ access: "private" })).toBe("restricted");
    expect(accessOf({ access: "private", foot: "yes" })).toBe("open");
    expect(accessOf({ foot: "permissive" })).toBe("permissive");
    expect(wayKind("via_ferrata")).toBe("viaFerrata");
    expect(wayInfo({ id: 1, nodeIds: [1, 2], points: [at(0), at(10)], tags: { highway: "via_ferrata" } }).difficulty).toBe(5);
    expect(wayInfo({ id: 2, nodeIds: [1, 2], points: [at(0), at(10)], tags: { highway: "path", trail_visibility: "bad" } }).poorlyMarked).toBe(true);
  });

  it("lee las respuestas de Overpass", () => {
    const json = `{"elements":[
      {"type":"way","id":7,"nodes":[1,2,3],"geometry":[{"lat":42.0,"lon":0.5},{"lat":42.001,"lon":0.5},{"lat":42.002,"lon":0.5}],
       "tags":{"highway":"path","sac_scale":"mountain_hiking","access":"private"}},
      {"type":"way","id":8,"nodes":[4,5,6],"geometry":[{"lat":42.1,"lon":0.5},null,{"lat":42.2,"lon":0.5}],"tags":{"highway":"track"}},
      {"type":"node","id":9,"lat":42.05,"lon":0.51,"tags":{"amenity":"parking","fee":"yes","name":"Agramonte"}},
      {"type":"way","id":10,"center":{"lat":42.06,"lon":0.52},"nodes":[11,12,13,11],"tags":{"amenity":"parking"}},
      {"type":"node","id":14,"lat":42.07,"lon":0.53,"tags":{"natural":"spring","name":"Fuente Fría"}},
      {"type":"relation","id":15,"members":[{"type":"way","ref":7,"role":""},{"type":"node","ref":3,"role":"guidepost"}],
       "tags":{"route":"hiking","ref":"GR 90","name":"Sendero Turístico de Aragón","network":"nwn"}}
    ]}`;
    const data = decodeOverpass(json);
    expect(data.ways.length).toBe(1);
    expect(wayInfo(data.ways[0]!).difficulty).toBe(2);
    expect(wayInfo(data.ways[0]!).access).toBe("restricted");
    expect(data.places.map((p) => p.kind)).toEqual(["parking", "parking", "water"]);
    expect(placeTitle(data.places[0]!)).toBe("Aparcamiento Agramonte");
    expect(isPaid(data.places[0]!)).toBe(true);
    expect(data.routes).toEqual([{ id: 15, name: "Sendero Turístico de Aragón", ref: "GR 90", network: "nwn", wayIds: [7] }]);
    const network = new TrailNetwork(data, () => null);
    expect(network.attributes[0]!.routes).toEqual([0]);
    expect(() => decodeOverpass(`{"elements":[],"remark":"runtime error: Query timed out"}`)).toThrow(OverpassError);
    try {
      decodeOverpass(`{"elements":[],"remark":"runtime error: Query timed out"}`);
    } catch (e) {
      expect((e as OverpassError).kind).toBe("server");
      expect((e as OverpassError).message).toBe("runtime error: Query timed out");
    }
    expect(() => decodeOverpass("<html>")).toThrow(OverpassError);
    const query = overpassQuery([{ south: 41.7, west: -1.9, north: 41.8, east: -1.8 }]);
    expect(query).toContain("41.70000,-1.90000,41.80000,-1.80000");
    expect(query).toContain(`rel["route"="hiking"]`);
  });

  it("Tobler: lo más rápido es bajar un poco", () => {
    expect(Math.abs(toblerSpeed(-0.05) * 3.6 - 6)).toBeLessThan(0.001);
    expect(toblerSpeed(0.3)).toBeLessThan(toblerSpeed(0));
    expect(toblerSpeed(-0.4)).toBeLessThan(toblerSpeed(-0.05));
  });

  it("densifica los tramos largos", () => {
    expect(densify([at(0), at(100)], 25).length).toBe(5);
  });

  it("formatos de distancia y tiempo", () => {
    expect(fmtDistance(347)).toBe("350 m");
    expect(fmtDistance(1_234)).toBe("1,2 km");
    expect(routeDuration(5 * 3_600 + 20 * 60)).toBe("5 h 20 min");
    expect(routeDuration(45 * 60)).toBe("45 min");
    expect(warningTitle({ kind: "alpine", difficulty: 5, meters: 840 })).toBe("840 m de T5 o más: alpinismo exigente.");
  });

  it("lee puntos de paso sin id ni modo", () => {
    const waypoints = readWaypoints(JSON.parse(`[{"id":null,"lat":42.1,"lon":0.5,"kind":"summit","name":"Aneto","peakId":7,"ele":3404,"mode":null}]`));
    expect(waypoints[0]!.mode).toBe("trails");
    expect(waypoints[0]!.peakId).toBe(7);
    expect(readWaypoints(JSON.parse(JSON.stringify(waypoints)))).toEqual(waypoints);
  });
});

describe("TrailTiles", () => {
  const T = (x: number, y: number): TrailTile => ({ x, y });

  it("cubre una caja con las teselas de la rejilla", () => {
    const tiles = tilesCovering({ south: 41.74, west: -1.9, north: 41.84, east: -1.77 });
    expect(new Set(tiles.map((t) => t.y))).toEqual(new Set([834, 835, 836]));
    expect(new Set(tiles.map((t) => t.x))).toEqual(new Set([-38, -37, -36]));
    expect(tiles.length).toBe(9);
    expect(tilesCovering(tileBox(T(10, 20)))).toEqual([T(10, 20)]);
    expect(tileAt(41.7891, -1.8391)).toEqual(T(-37, 835));
  });

  it("junta teselas en pocos rectángulos", () => {
    expect(tileRectangles([T(0, 0), T(1, 0), T(0, 1), T(1, 1)])).toEqual([{ south: 0, west: 0, north: 0.1, east: 0.1 }]);
    expect(tileRectangles([T(0, 0), T(1, 0), T(0, 1)]).length).toBe(2);
    expect(tileRectangles([T(0, 0), T(2, 0)]).length).toBe(2);
    const shape: TrailTile[] = [];
    for (let y = -3; y <= 3; y++) for (let x = -4; x <= 4; x++) if ((x * 7 + y * 3) % 5 !== 0) shape.push(T(x, y));
    const rects = tileRectangles(shape);
    const covered = rects.flatMap(tilesCovering);
    expect(covered.length).toBe(shape.length);
    expect(new Set(covered.map(tileKey))).toEqual(new Set(shape.map(tileKey)));
    expect(rects.length).toBeLessThan(shape.length);
  });

  it("pide todas las cajas con los recuentos primero", () => {
    const query = overpassQuery([
      { south: 41.7, west: -1.9, north: 41.75, east: -1.8 },
      { south: 41.75, west: -1.9, north: 41.8, east: -1.85 },
    ]);
    expect(query).toContain("41.70000,-1.90000,41.75000,-1.80000");
    expect(query).toContain("41.75000,-1.90000,41.80000,-1.85000");
    const count = (s: string) => query.split(s).length - 1;
    expect(count(`way["highway"~"`)).toBe(2);
    expect(count(`rel["route"="hiking"]`)).toBe(2);
    expect(count(`nwr["amenity"="parking"]`)).toBe(2);
    expect(count(`node["natural"="spring"]`)).toBe(2);
    expect(query).toContain(`["footway"!~"^(sidewalk|crossing|traffic_island)$"]`);
    expect(query).toContain(`["service"!~"^(parking_aisle|driveway|drive-through|emergency_access)$"]`);
    expect(query.indexOf(".w out count;")).toBeLessThan(query.indexOf(".w out body geom qt;"));
    // Consulta ligera: se admite antes con los servidores llenos
    expect(query.startsWith("[out:json][timeout:60][maxsize:134217728];")).toBe(true);
  });

  const moncayoHead = `{
  "version": 0.6,
  "generator": "Overpass API 0.7.62.11 87bfad18",
  "osm3s": {
    "timestamp_osm_base": "2026-12-16T21:51:55Z",
    "copyright": "The data included in this document is from www.openstreetmap.org. The data is made available under ODbL."
  },
  "elements": [

{
  "type": "count",
  "id": 0,
  "tags": {
    "nodes": "0",
    "ways": "624",
    "relations": "0",
    "total": "624"
  }
},
{
  "type": "count",
  "id": 0,
  "tags": {
    "nodes": "14778",
    "ways": "0",
    "relations": "0",
    "total": "14778"
  }
},
{
  "type": "count",
  "id": 0,
  "tags": {
    "nodes": "0",
    "ways": "0",
    "relations": "10",
    "total": "10"
  }
},
{
  "type": "way",
  "id": 736775771,
`;

  it("sabe el tamaño con los primeros bytes", () => {
    const size = expectedSize(moncayoHead)!;
    expect(size / 1_242_239).toBeGreaterThan(1);
    expect(size / 1_242_239).toBeLessThan(1.08);
    expect(expectedSize(moncayoHead.slice(0, moncayoHead.indexOf(`"relations": "10"`)))).toBeNull();
    expect(expectedSize("")).toBeNull();
    expect(expectedSize("<html>")).toBeNull();
  });

  it("los recuentos no son sitios; a medias no vale", () => {
    const json = `{"elements":[
      {"type":"count","id":0,"tags":{"nodes":"0","ways":"1","relations":"0","total":"1"}},
      {"type":"count","id":0,"tags":{"nodes":"2","ways":"0","relations":"0","total":"2"}},
      {"type":"way","id":7,"nodes":[1,2],"geometry":[{"lat":42.0,"lon":0.5},{"lat":42.001,"lon":0.5}],"tags":{"highway":"path"}}
    ]}`;
    const data = decodeOverpass(json);
    expect(data.ways.length).toBe(1);
    expect(data.places).toEqual([]);
    const partial = json.replace("]}", `],"remark":"runtime error: Query timed out in \\"query\\" at line 3 after 91 seconds."}`);
    expect(() => decodeOverpass(partial)).toThrow(OverpassError);
  });

  it("junta descargas sin repetir", () => {
    const w = (id: number, nodes: number[]): TrailWay => ({ id, nodeIds: nodes, points: nodes.map((n) => ({ lat: 42 + n / 1_000, lon: 0.5 })), tags: { highway: "path" } });
    const p = (id: string) => place(id, "water", { lat: 42, lon: 0.5 }, null);
    const r = (id: number): MarkedRoute => ({ id, name: null, ref: `PR ${id}`, network: null, wayIds: [1] });
    const a: TrailData = { ways: [w(1, [1, 2]), w(2, [2, 3])], routes: [r(5)], places: [p("node/9")] };
    const b: TrailData = { ways: [w(2, [2, 3]), w(3, [3, 4])], routes: [r(5), r(6)], places: [p("node/9"), p("node/10")] };
    const merged = mergeTrailData([a, b]);
    expect(merged.ways.map((x) => x.id)).toEqual([1, 2, 3]);
    expect(merged.routes.map((x) => x.id)).toEqual([5, 6]);
    expect(merged.places.map((x) => x.id)).toEqual(["node/9", "node/10"]);
    expect(mergeTrailData([a]).ways.length).toBe(2);
    expect(mergeTrailData([]).ways.length).toBe(0);
  });
});
