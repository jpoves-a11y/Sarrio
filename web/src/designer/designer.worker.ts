/// <reference lib="webworker" />
import { ElevationModel } from "../kit/elevation";
import { distance } from "../kit/geo";
import { analyzeRoute, routeStats } from "../kit/trails/analysis";
import { routeLabel, tileBox, tilesCovering, type GeoPoint, type TrailData } from "../kit/trails/data";
import { RouteDesigner, type RouteDesign, type Waypoint } from "../kit/trails/design";
import { TrailNetwork, type RouteProfile } from "../kit/trails/router";
import { alternatives, approaches, markedRoutesNear, nearbyPeaks, starts, type PeakLike } from "../kit/trails/suggestions";
import { MAX_SPAN, terrainAround, trailsIn, TrailFailure } from "./sources";
import type { ApproachOption, Bounds, DesignResult, FromWorker, Overlay, OverlayLayer, Requests, ToWorker } from "./protocol";

/**
 * El motor del diseñador (como `DesignerEngine` en la app): descarga la zona (senderos y relieve),
 * monta la red y calcula los diseños fuera del hilo principal. Guarda las etapas ya trazadas: editar
 * un punto solo recalcula lo que toca.
 */

declare const self: DedicatedWorkerGlobalScope;

let data: TrailData = { ways: [], routes: [], places: [] };
let terrain = ElevationModel.empty;
let designer: RouteDesigner | null = null;
let bounds: Bounds | null = null;
let areaLock: Promise<unknown> = Promise.resolve();

const post = (m: FromWorker) => self.postMessage(m);

const span = (b: Bounds) => Math.max(b.north - b.south, b.east - b.west);
const union = (a: Bounds, b: Bounds): Bounds => ({ south: Math.min(a.south, b.south), west: Math.min(a.west, b.west), north: Math.max(a.north, b.north), east: Math.max(a.east, b.east) });

function contains(b: Bounds, p: GeoPoint, margin: number) {
  const dLat = margin / 111_195, dLon = margin / (111_195 * Math.max(0.2, Math.cos((p.lat * Math.PI) / 180)));
  return p.lat >= b.south + dLat && p.lat <= b.north - dLat && p.lon >= b.west + dLon && p.lon <= b.east - dLon;
}

/** La caja de unos puntos con `margin` metros alrededor. */
function around(points: GeoPoint[], margin: number): Bounds | null {
  const first = points[0];
  if (!first) return null;
  let b: Bounds = { south: first.lat, west: first.lon, north: first.lat, east: first.lon };
  for (const p of points) b = union(b, { south: p.lat, west: p.lon, north: p.lat, east: p.lon });
  const dLat = margin / 111_195, dLon = margin / (111_195 * Math.max(0.2, Math.cos((first.lat * Math.PI) / 180)));
  return { south: b.south - dLat, west: b.west - dLon, north: b.north + dLat, east: b.east + dLon };
}

const covers = (points: GeoPoint[], margin: number) => !!bounds && !!designer && points.every((p) => contains(bounds!, p, margin));

/** Descarga los senderos y el relieve de una zona (a la vez) y la monta. */
async function load(area: Bounds): Promise<Overlay> {
  post({ id: -1, progress: { phase: "starting" } });
  const { trails: loaded, relief: model, snapped } = await download(area, true);
  post({ id: -1, progress: { phase: "network" } });
  const network = new TrailNetwork(loaded, (lat, lon) => model.elevation(lat, lon));
  data = loaded;
  terrain = model;
  designer = new RouteDesigner(network);
  bounds = snapped;
  return overlay(loaded, snapped);
}

/**
 * Senderos y relieve de la zona, a la vez: la zona que se va a cargar se sabe antes de pedirla (las
 * teselas de 0,05° que la cubren). Mientras llegan los senderos se enseña su progreso; después, el
 * del relieve (que suele estar ya).
 */
async function download(area: Bounds, report: boolean) {
  // Los senderos llegan por teselas enteras: la zona cargada es la de las teselas
  const snapped = tilesCovering(area).map(tileBox).reduce(union);
  const center = { lat: (snapped.south + snapped.north) / 2, lon: (snapped.west + snapped.east) / 2 };
  const radius = distance(snapped.south, snapped.west, snapped.north, snapped.east) / 2 + 500;
  let trailsDone = false;
  let relief = { done: 0, total: 0 };
  const reliefLoad = terrainAround(center.lat, center.lon, radius, (done, total) => {
    relief = { done, total };
    if (report && trailsDone) post({ id: -1, progress: { phase: "relief", done, total } });
  });
  const trails = await trailsIn(area, (progress) => report && post({ id: -1, progress: { phase: "trails", progress } }));
  trailsDone = true;
  if (report) post({ id: -1, progress: { phase: "relief", ...relief } });
  return { trails, relief: await reliefLoad, snapped };
}

/** La red por capas para el mapa (los privados y las rutas señalizadas, aparte). */
function overlay(d: TrailData, b: Bounds): Overlay {
  const marked = new Set(d.routes.flatMap((r) => r.wayIds));
  const lines: Record<OverlayLayer, [number, number][][]> = { marked: [], path: [], track: [], lane: [], restricted: [] };
  for (const way of d.ways) {
    const h = way.tags.highway;
    const kind = h === "track" ? "track" : ["residential", "unclassified", "service", "tertiary", "living_street", "pedestrian", "cycleway", "secondary", "primary"].includes(h ?? "") ? "lane" : "path";
    const line = way.points.map((p) => [p.lon, p.lat] as [number, number]);
    lines[kind].push(line);
    const access = way.tags.foot ?? way.tags.access;
    if (["private", "no", "customers", "delivery"].includes(access ?? "")) lines.restricted.push(line);
    if (marked.has(way.id)) lines.marked.push(line);
  }
  return { lines, places: d.places, bounds: b };
}

const handlers: { [K in keyof Requests]: (...args: Parameters<Requests[K]>) => Promise<ReturnType<Requests[K]>> | ReturnType<Requests[K]> } = {
  covers,

  /**
   * Solo descargar y guardar (senderos en IndexedDB y relieve en la caché) lo de alrededor de unos
   * puntos, sin montar nada: para que al abrir el diseñador ya esté. Comparte turno con `ensure`, así
   * que el diseñador nunca pide dos veces la misma zona.
   */
  async prefetch(points, margin) {
    const run = areaLock.then(async () => {
      const area = around(points, margin);
      if (!area || span(area) > MAX_SPAN) return;
      await download(area, true);
    });
    areaLock = run.catch(() => {});
    await run;
  },

  /** Descarga la zona si los puntos se salen de la que hay (hasta unos 38 km de lado). Una carga a la vez. */
  async ensure(points, margin) {
    const run = areaLock.then(async (): Promise<Overlay | null> => {
      if (covers(points, Math.min(margin, 400))) return null;
      const needed = around(points, margin > 400 ? margin : points.length === 1 ? 5_000 : 3_000);
      if (!needed) return null;
      let area = needed;
      if (bounds && span(union(bounds, needed)) <= 0.34) area = union(bounds, needed);
      if (span(area) > MAX_SPAN) throw new TrailFailure("tooLarge");
      return load(area);
    });
    areaLock = run.catch(() => {});
    return run;
  },

  compute(design: RouteDesign, peaks: PeakLike[]): DesignResult | null {
    if (!designer) return null;
    const route = designer.compute(design);
    const analysis = analyzeRoute(route, design.waypoints, data.places, (lat, lon) => terrain.elevation(lat, lon));
    const chosen = new Set(design.waypoints.flatMap((w) => (w.peakId != null ? [w.peakId] : [])));
    return {
      points: route.points,
      waypointIndices: route.waypointIndices,
      returnStart: route.returnStart,
      issues: route.issues,
      analysis,
      stats: { ...routeStats(analysis), ending: design.ending, profile: design.profile },
      alternatives: alternatives(design, route, designer),
      nearbyPeaks: nearbyPeaks(peaks, route, chosen),
    };
  },

  approaches(destination: Waypoint, profile: RouteProfile): ApproachOption[] {
    if (!designer) return [];
    return approaches(destination, data.places, designer, profile).map((a) => {
      const analysis = analyzeRoute(a.route, a.design.waypoints, data.places, (lat, lon) => terrain.elevation(lat, lon));
      const hardest = analysis.difficulties.reduce<number | null>((m, d) => (d.key != null && d.meters > 50 && (m == null || d.key > m) ? d.key : m), null);
      return {
        id: a.place.id,
        place: a.place,
        design: a.design,
        outbound: a.outbound,
        duration: analysis.duration,
        distance: analysis.distance,
        gain: analysis.gain,
        hardest,
        marked: analysis.markedRoutes.slice(0, 2).flatMap((m) => (analysis.routes[m.key] ? [routeLabel(analysis.routes[m.key]!)] : [])),
        track: analysis.track,
      };
    });
  },

  starts(target, profile) {
    return designer ? starts(target, data.places, designer.router, profile) : [];
  },

  markedRoutes(point) {
    return markedRoutesNear(point, data);
  },

  elevation(point) {
    return terrain.elevation(point.lat, point.lon);
  },
};

self.onmessage = async (e: MessageEvent<ToWorker>) => {
  const { id, type, args } = e.data;
  try {
    const result = await (handlers[type] as (...a: unknown[]) => unknown)(...args);
    post({ id, ok: true, result });
  } catch (err) {
    post({ id, ok: false, error: err instanceof Error ? err.message : String(err) });
  }
};
