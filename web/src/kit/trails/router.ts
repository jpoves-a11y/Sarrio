import { distance } from "../geo";
import type { GeoPoint, TrailData, TrailDifficulty, TrailWay, WayAccess } from "./data";
import { wayInfo } from "./data";
import type { Surface, WayKind } from "./labels";

/**
 * La red de senderos y el trazado a pie (port de `TrailRouter.swift`): A* con la fórmula de Tobler,
 * etapa a etapa, con el perfil elegido. Una etapa sin camino se dibuja recta y avisa.
 */

/** Cómo es un tramo de la ruta. */
export interface SegmentInfo {
  kind: WayKind;
  surface: Surface;
  access: WayAccess;
  difficulty: TrailDifficulty | null;
  poorlyMarked: boolean;
  /** Índices en `TrailNetwork.routes`. */
  routes: number[];
  name: string | null;
  /** Etapa sin camino: va en línea recta. */
  missing: boolean;
}

const segment = (kind: WayKind, missing = false): SegmentInfo => ({
  kind,
  surface: "unknown",
  access: "open",
  difficulty: null,
  poorlyMarked: false,
  routes: [],
  name: null,
  missing,
});
export const OFF_TRAIL: SegmentInfo = segment("offTrail");
export const MISSING_PATH: SegmentInfo = segment("offTrail", true);

/** Cómo se quiere trazar: hasta qué dificultad, y qué evitar o preferir. */
export interface RouteProfile {
  /** Lo más difícil que se acepta (por defecto T4). */
  maxDifficulty: TrailDifficulty;
  /** Las carreteras cuentan como 1,6 veces más largas. */
  avoidRoads: boolean;
  /** Las rutas señalizadas cuentan como un 15 % más cortas. */
  preferMarked: boolean;
  /** Los caminos privados cuentan como 10 veces más largos (por defecto se pasa y se avisa). */
  avoidPrivate: boolean;
}

export const defaultProfile = (): RouteProfile => ({ maxDifficulty: 4, avoidRoads: true, preferMarked: true, avoidPrivate: false });
export const profileKey = (p: RouteProfile) => `${p.maxDifficulty}${+p.avoidRoads}${+p.preferMarked}${+p.avoidPrivate}`;

const allows = (profile: RouteProfile, info: SegmentInfo) => (info.difficulty ?? 1) <= profile.maxDifficulty;

/** Cuánto más lento (o más «caro») es un tramo que un sendero normal. */
function factor(profile: RouteProfile, info: SegmentInfo): number {
  let f: number;
  switch (info.kind) {
    case "path":
    case "offTrail":
      f = 1;
      break;
    case "track":
      f = 1.05;
      break;
    case "steps":
      f = 1.15;
      break;
    case "lane":
      f = 1.25;
      break;
    case "road":
      f = profile.avoidRoads ? 2.1 : 1.3;
      break;
    case "viaFerrata":
      f = 1.4;
      break;
  }
  if (profile.preferMarked && info.routes.length) f *= 0.85;
  if (info.poorlyMarked) f *= 1.1;
  if (profile.avoidPrivate && info.access === "restricted") f *= 10;
  return f;
}
const minimumFactor = (p: RouteProfile) => (p.preferMarked ? 0.85 : 1);

interface Edge {
  to: number;
  length: number;
  /** Índice en `attributes`. */
  info: number;
}

/** Los senderos como grafo: cada nodo de OSM con su altitud y cada tramo con su longitud y atributos. */
export class TrailNetwork {
  readonly lats: number[] = [];
  readonly lons: number[] = [];
  readonly elevations: (number | null)[] = [];
  /** Los atributos de cada camino (los tramos de un mismo camino los comparten). */
  readonly attributes: SegmentInfo[] = [];
  readonly adjacency: Edge[][] = [];
  readonly routes: TrailData["routes"];

  /** `elevation`: la altitud de un punto (del relieve); `null` si no se sabe. */
  constructor(data: TrailData | { ways: TrailWay[]; routes?: TrailData["routes"] }, elevation: (lat: number, lon: number) => number | null) {
    this.routes = data.routes ?? [];
    const routesOfWay = new Map<number, number[]>();
    this.routes.forEach((route, index) => {
      for (const way of route.wayIds) {
        const list = routesOfWay.get(way) ?? [];
        if (!list.includes(index)) list.push(index);
        routesOfWay.set(way, list);
      }
    });
    const index = new Map<number, number>();
    const node = (id: number, p: GeoPoint) => {
      const found = index.get(id);
      if (found != null) return found;
      const i = this.lats.length;
      index.set(id, i);
      this.lats.push(p.lat);
      this.lons.push(p.lon);
      this.elevations.push(elevation(p.lat, p.lon));
      this.adjacency.push([]);
      return i;
    };
    for (const way of data.ways) {
      const info = this.attributes.length;
      const w = wayInfo(way);
      this.attributes.push({
        kind: w.kind,
        surface: w.surface,
        access: w.access,
        difficulty: w.difficulty,
        poorlyMarked: w.poorlyMarked,
        routes: routesOfWay.get(way.id) ?? [],
        name: w.name,
        missing: false,
      });
      for (let k = 0; k < way.nodeIds.length - 1; k++) {
        const a = node(way.nodeIds[k]!, way.points[k]!), b = node(way.nodeIds[k + 1]!, way.points[k + 1]!);
        if (a === b) continue;
        const pa = way.points[k]!, pb = way.points[k + 1]!;
        const length = distance(pa.lat, pa.lon, pb.lat, pb.lon);
        this.adjacency[a]!.push({ to: b, length, info });
        this.adjacency[b]!.push({ to: a, length, info });
      }
    }
  }

  get nodeCount() {
    return this.lats.length;
  }
  get isEmpty() {
    return this.lats.length === 0;
  }
  coordinate(i: number): GeoPoint {
    return { lat: this.lats[i]!, lon: this.lons[i]! };
  }

  /** Los nodos más cercanos a un punto, hasta `radius` metros, con algún tramo que el perfil permite. */
  nearest(p: GeoPoint, radius: number, limit: number, profile: RouteProfile): { node: number; distance: number }[] {
    const found: { node: number; distance: number }[] = [];
    const latSpan = radius / 111_195;
    for (let i = 0; i < this.lats.length; i++) {
      if (Math.abs(this.lats[i]! - p.lat) > latSpan) continue;
      const d = distance(p.lat, p.lon, this.lats[i]!, this.lons[i]!);
      if (d > radius || !this.adjacency[i]!.some((e) => allows(profile, this.attributes[e.info]!))) continue;
      found.push({ node: i, distance: d });
    }
    return found.sort((a, b) => a.distance - b.distance).slice(0, limit);
  }
}

export type LegFailure = "fromTooFar" | "toTooFar" | "unreachable";

/** Una etapa: sus puntos, cómo es cada tramo, la altitud de los nodos y los tramos de la red que usa. */
export interface Leg {
  points: GeoPoint[];
  segments: SegmentInfo[];
  elevations: (number | null)[];
  edges: number[];
}

export type LegResult = { ok: true; leg: Leg } | { ok: false; failure: LegFailure };

/** Velocidad máxima de Tobler (6 km/h, bajando un 5 %) y campo a través (2 km/h). */
export const MAX_SPEED = 6_000 / 3_600;
export const OFF_TRAIL_SPEED = 2_000 / 3_600;

/** Fórmula de Tobler (m/s): 6 km/h bajando un 5 %, más despacio cuanto más empinado. */
export const toblerSpeed = (slope: number) => (6_000 / 3_600) * Math.exp(-3.5 * Math.abs(slope + 0.05));

/** Clave de un tramo de la red (sin orden). */
export const edgeKey = (a: number, b: number) => (a < b ? a * 67_108_864 + b : b * 67_108_864 + a);

export class TrailRouter {
  constructor(readonly network: TrailNetwork) {}

  /** Una etapa de `from` a `to` por los senderos. `penalized`: tramos que cuentan el triple. */
  leg(from: GeoPoint, to: GeoPoint, profile: RouteProfile, fromRadius = 700, toRadius = 500, penalized: Set<number> = new Set()): LegResult {
    const net = this.network;
    const starts = net.nearest(from, fromRadius, 8, profile);
    if (!starts.length) return { ok: false, failure: "fromTooFar" };
    const goals = net.nearest(to, toRadius, 8, profile);
    if (!goals.length) return { ok: false, failure: "toTooFar" };
    const path = this.search(starts, goals, to, profile, penalized);
    if (!path) return { ok: false, failure: "unreachable" };

    const points: GeoPoint[] = [from], segments: SegmentInfo[] = [], elevations: (number | null)[] = [null], edges: number[] = [];
    const add = (p: GeoPoint, info: SegmentInfo, elevation: number | null) => {
      const last = points.at(-1)!;
      if (distance(last.lat, last.lon, p.lat, p.lon) < 0.5) return;
      points.push(p);
      segments.push(info);
      elevations.push(elevation);
    };
    const first = path.nodes[0]!;
    add(net.coordinate(first), OFF_TRAIL, net.elevations[first]!);
    for (let k = 1; k < path.nodes.length; k++) {
      const n = path.nodes[k]!;
      add(net.coordinate(n), net.attributes[path.infos[k]!]!, net.elevations[n]!);
      edges.push(edgeKey(path.nodes[k - 1]!, n));
    }
    add(to, OFF_TRAIL, null);
    return { ok: true, leg: { points, segments, elevations, edges } };
  }

  /** Una etapa en línea recta (campo a través, o sin camino). */
  static straight(from: GeoPoint, to: GeoPoint, missing = false): Leg {
    return { points: [from, to], segments: [missing ? MISSING_PATH : OFF_TRAIL], elevations: [null, null], edges: [] };
  }

  /**
   * A* desde varios nodos de salida (con su tramo campo a través) hasta cualquiera de los nodos cerca
   * del destino. El destino es un nodo virtual al que se llega campo a través.
   */
  private search(
    starts: { node: number; distance: number }[],
    goals: { node: number; distance: number }[],
    target: GeoPoint,
    profile: RouteProfile,
    penalized: Set<number>,
  ): { nodes: number[]; infos: number[] } | null {
    const net = this.network;
    const n = net.nodeCount;
    const finish = n;
    const goalDistance = new Map<number, number>();
    for (const g of goals) goalDistance.set(g.node, Math.min(goalDistance.get(g.node) ?? Infinity, g.distance));
    const reach = Math.max(0, ...goals.map((g) => g.distance));
    const fastest = MAX_SPEED / minimumFactor(profile);
    const cost = new Float64Array(n + 1).fill(Infinity);
    const previous = new Int32Array(n + 1).fill(-1);
    const arrival = new Int32Array(n).fill(-1);
    const heap = new MinHeap();
    const heuristic = (i: number) =>
      i >= n ? 0 : Math.max(0, distance(net.lats[i]!, net.lons[i]!, target.lat, target.lon) - reach) / fastest;

    for (const s of starts) {
      const g = s.distance / OFF_TRAIL_SPEED;
      if (g < cost[s.node]!) {
        cost[s.node] = g;
        heap.push(g + heuristic(s.node), s.node);
      }
    }
    for (;;) {
      const top = heap.pop();
      if (!top) break;
      const [f, u] = top;
      if (u === finish) break;
      if (f > cost[u]! + heuristic(u) + 1e-9) continue;
      const d = goalDistance.get(u);
      if (d != null) {
        const g = cost[u]! + d / OFF_TRAIL_SPEED;
        if (g < cost[finish]!) {
          cost[finish] = g;
          previous[finish] = u;
          heap.push(g, finish);
        }
      }
      for (const edge of net.adjacency[u]!) {
        const info = net.attributes[edge.info]!;
        if (!allows(profile, info)) continue;
        let t = this.time(u, edge.to, edge.length) * factor(profile, info);
        if (penalized.size && penalized.has(edgeKey(u, edge.to))) t *= 3;
        const g = cost[u]! + t;
        if (g < cost[edge.to]!) {
          cost[edge.to] = g;
          previous[edge.to] = u;
          arrival[edge.to] = edge.info;
          heap.push(g + heuristic(edge.to), edge.to);
        }
      }
    }
    if (!Number.isFinite(cost[finish]!) || previous[finish]! < 0) return null;
    const nodes: number[] = [];
    for (let i = previous[finish]!; i >= 0; i = previous[i]!) nodes.push(i);
    nodes.reverse();
    return { nodes, infos: nodes.map((i) => arrival[i]!) };
  }

  /**
   * Segundos andando desde cada nodo hasta `target` (Dijkstra hacia atrás desde los nodos cerca del
   * destino), hasta `limit` segundos: para ordenar las salidas.
   */
  timesToward(target: GeoPoint, profile: RouteProfile, radius = 500, limit = 6 * 3_600): Map<number, number> {
    const net = this.network;
    const goals = net.nearest(target, radius, 8, profile);
    const cost = new Map<number, number>();
    const heap = new MinHeap();
    for (const g of goals) {
      const c = g.distance / OFF_TRAIL_SPEED;
      if (c < (cost.get(g.node) ?? Infinity)) {
        cost.set(g.node, c);
        heap.push(c, g.node);
      }
    }
    for (;;) {
      const top = heap.pop();
      if (!top) break;
      const [c, u] = top;
      if (c > (cost.get(u) ?? Infinity)) continue;
      if (c > limit) break;
      for (const edge of net.adjacency[u]!) {
        const info = net.attributes[edge.info]!;
        if (!allows(profile, info)) continue;
        // Se anda de `edge.to` hacia `u` (hacia el destino)
        const g = c + this.time(edge.to, u, edge.length) * factor(profile, info);
        if (g < (cost.get(edge.to) ?? Infinity)) {
          cost.set(edge.to, g);
          heap.push(g, edge.to);
        }
      }
    }
    return cost;
  }

  /** Segundos para recorrer un tramo: Tobler con la pendiente (si se sabe la altitud de los dos extremos). */
  time(a: number, b: number, length: number): number {
    let slope = 0;
    const ea = this.network.elevations[a], eb = this.network.elevations[b];
    if (length > 1 && ea != null && eb != null) slope = Math.max(-1, Math.min(1, (eb - ea) / length));
    return length / toblerSpeed(slope);
  }
}

/** Puntos cada `spacing` metros como mucho. */
export function densify(points: GeoPoint[], spacing = 25): GeoPoint[] {
  if (!points.length) return [];
  const out = [points[0]!];
  for (let i = 1; i < points.length; i++) {
    const a = points[i - 1]!, b = points[i]!;
    const d = distance(a.lat, a.lon, b.lat, b.lon);
    const steps = Math.ceil(d / spacing - 1e-3);
    for (let k = 1; k < steps; k++) {
      const t = k / steps;
      out.push({ lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t });
    }
    out.push(b);
  }
  return out;
}

/** Montículo binario mínimo (prioridad, nodo). */
class MinHeap {
  private p: number[] = [];
  private v: number[] = [];

  push(priority: number, value: number) {
    const p = this.p, v = this.v;
    p.push(priority);
    v.push(value);
    let i = p.length - 1;
    while (i > 0) {
      const parent = (i - 1) >> 1;
      if (!(p[i]! < p[parent]!)) break;
      [p[i], p[parent]] = [p[parent]!, p[i]!];
      [v[i], v[parent]] = [v[parent]!, v[i]!];
      i = parent;
    }
  }

  pop(): [number, number] | null {
    const p = this.p, v = this.v;
    if (!p.length) return null;
    const top: [number, number] = [p[0]!, v[0]!];
    const lp = p.pop()!, lv = v.pop()!;
    if (p.length) {
      p[0] = lp;
      v[0] = lv;
      let i = 0;
      for (;;) {
        const l = 2 * i + 1, r = l + 1;
        let m = i;
        if (l < p.length && p[l]! < p[m]!) m = l;
        if (r < p.length && p[r]! < p[m]!) m = r;
        if (m === i) break;
        [p[i], p[m]] = [p[m]!, p[i]!];
        [v[i], v[m]] = [v[m]!, v[i]!];
        i = m;
      }
    }
    return top;
  }
}
