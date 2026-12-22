import { distance } from "../geo";
import type { PlaceKind, Surface, WayKind } from "./labels";
import { PLACE_KINDS } from "./labels";

/**
 * Lo que trae Overpass de una zona (port de `TrailData.swift` y `TrailTiles.swift`): caminos con su
 * tipo, superficie, acceso, dificultad SAC y si están poco marcados; rutas señalizadas; y sitios
 * útiles (aparcamientos, salidas, fuentes, refugios y miradores).
 */

export interface GeoPoint {
  lat: number;
  lon: number;
}

/** Dificultad SAC: 1 (T1, senderismo) … 6 (T6, escalada). */
export type TrailDifficulty = 1 | 2 | 3 | 4 | 5 | 6;
export type WayAccess = "open" | "permissive" | "restricted";
export type Tags = Record<string, string>;

const SAC: Record<string, TrailDifficulty> = {
  hiking: 1,
  mountain_hiking: 2,
  demanding_mountain_hiking: 3,
  alpine_hiking: 4,
  demanding_alpine_hiking: 5,
  difficult_alpine_hiking: 6,
};
export const difficultyFromSac = (s: string | undefined): TrailDifficulty | null => (s != null ? (SAC[s] ?? null) : null);

export function wayKind(highway: string | undefined): WayKind {
  switch (highway) {
    case "path":
    case "footway":
    case "bridleway":
      return "path";
    case "track":
      return "track";
    case "steps":
      return "steps";
    case "via_ferrata":
      return "viaFerrata";
    case "tertiary":
    case "secondary":
    case "primary":
      return "road";
    default:
      return "lane";
  }
}

/** De `surface`; si no está, de `tracktype` y del tipo de camino (solo cuando es seguro). */
export function surfaceOf(tags: Tags, kind: WayKind, difficulty: TrailDifficulty | null): Surface {
  switch (tags.surface) {
    case "asphalt": case "concrete": case "concrete:plates": case "concrete:lanes": case "paved": case "paving_stones":
    case "sett": case "cobblestone": case "unhewn_cobblestone": case "metal": case "wood": case "chipseal":
      return "paved";
    case "gravel": case "fine_gravel": case "compacted": case "pebblestone": case "shells":
      return "gravel";
    case "dirt": case "earth": case "ground": case "mud": case "sand": case "unpaved": case "woodchips":
      return "dirt";
    case "grass": case "grass_paver":
      return "grass";
    case "rock": case "stone": case "scree": case "bare_rock": case "stepping_stones":
      return "rock";
  }
  if (kind === "road" || kind === "lane") return "paved";
  if (kind === "track") {
    const t = tags.tracktype;
    if (t === "grade1") return "paved";
    if (t === "grade2" || t === "grade3") return "gravel";
    if (t === "grade4" || t === "grade5") return "dirt";
  }
  return (difficulty ?? 1) >= 4 ? "rock" : "unknown";
}

export function accessOf(tags: Tags): WayAccess {
  const value = tags.foot ?? tags.access;
  switch (value) {
    case "private": case "no": case "customers": case "delivery":
      return "restricted";
    case "permissive":
      return "permissive";
    default:
      return "open";
  }
}

/** Un camino de OpenStreetMap con sus nodos. */
export interface TrailWay {
  id: number;
  nodeIds: number[];
  points: GeoPoint[];
  tags: Tags;
}

export const wayInfo = (w: TrailWay) => {
  const kind = wayKind(w.tags.highway);
  const difficulty = difficultyFromSac(w.tags.sac_scale) ?? (kind === "viaFerrata" ? 5 : null);
  return {
    kind,
    difficulty,
    access: accessOf(w.tags),
    surface: surfaceOf(w.tags, kind, difficulty),
    name: w.tags.name ?? null,
    // Sendero con poca o ninguna traza (`trail_visibility`)
    poorlyMarked: ["bad", "horrible", "no"].includes(w.tags.trail_visibility ?? ""),
  };
};

/** Una ruta señalizada (GR, PR, SL…): una relación `route=hiking`. */
export interface MarkedRoute {
  id: number;
  name: string | null;
  ref: string | null;
  /** `iwn`, `nwn`, `rwn` o `lwn`. */
  network: string | null;
  wayIds: number[];
}

/** «GR 11», «PR-HU 12» o su nombre. */
export const routeLabel = (r: MarkedRoute) => r.ref ?? r.name ?? "Ruta señalizada";

/**
 * La ruta entera como una línea: sus caminos en orden, cada uno girado para que empalme con el
 * anterior (y el primero, girado si así empalma mejor con el segundo).
 */
export function chained(route: MarkedRoute, ways: TrailWay[]): GeoPoint[] {
  const byId = new Map<number, TrailWay>();
  for (const w of ways) if (!byId.has(w.id)) byId.set(w.id, w);
  const d = (a: GeoPoint, b: GeoPoint) => distance(a.lat, a.lon, b.lat, b.lon);
  let line: GeoPoint[] = [];
  let pieces = 0;
  for (const id of route.wayIds) {
    const found = byId.get(id)?.points;
    if (!found || found.length < 2) continue;
    let points = found.slice();
    if (!line.length) {
      line = points;
      pieces = 1;
      continue;
    }
    if (pieces === 1) {
      const fromEnd = Math.min(d(line.at(-1)!, points[0]!), d(line.at(-1)!, points.at(-1)!));
      const fromStart = Math.min(d(line[0]!, points[0]!), d(line[0]!, points.at(-1)!));
      if (fromStart < fromEnd) line.reverse();
    }
    const end = line.at(-1)!;
    if (d(end, points.at(-1)!) < d(end, points[0]!)) points.reverse();
    if (d(end, points[0]!) < 1) points = points.slice(1);
    line = line.concat(points);
    pieces++;
  }
  return line;
}

/** Un sitio útil de la zona. */
export interface TrailPlace {
  id: string;
  kind: PlaceKind;
  point: GeoPoint;
  name: string | null;
  tags: Tags;
}

export function placeFromTags(id: string, point: GeoPoint, tags: Tags): TrailPlace | null {
  let kind: PlaceKind;
  if (tags.amenity === "parking") kind = "parking";
  else if (tags.highway === "trailhead") kind = "trailhead";
  else if (tags.natural === "spring" || tags.amenity === "drinking_water") kind = "water";
  else if (tags.tourism === "alpine_hut") kind = "hut";
  else if (tags.tourism === "wilderness_hut") kind = "wildernessHut";
  else if (tags.amenity === "shelter") kind = "shelter";
  else if (tags.tourism === "viewpoint") kind = "viewpoint";
  else return null;
  return { id, kind, point, name: tags.name ?? null, tags };
}

/** Sirve como salida. */
export const isStart = (k: PlaceKind) => k === "parking" || k === "trailhead";
export const isPaid = (p: TrailPlace) => p.tags.fee === "yes";
export const isRestrictedPlace = (p: TrailPlace) => ["private", "customers", "no"].includes(p.tags.access ?? "");
export const placeCapacity = (p: TrailPlace) => (p.tags.capacity != null && /^\d+$/.test(p.tags.capacity) ? Number(p.tags.capacity) : null);

/** «Aparcamiento de Agramonte» o «Fuente». */
export function placeTitle(p: TrailPlace): string {
  if (p.name == null) return PLACE_KINDS[p.kind];
  return p.kind === "parking" && !p.name.toLowerCase().includes("aparcamiento") ? `Aparcamiento ${p.name}` : p.name;
}

export interface TrailData {
  ways: TrailWay[];
  routes: MarkedRoute[];
  places: TrailPlace[];
}

/** Junta los senderos de varias descargas sin repetir caminos, rutas señalizadas ni sitios. */
export function mergeTrailData(parts: TrailData[]): TrailData {
  if (parts.length <= 1) return parts[0] ?? { ways: [], routes: [], places: [] };
  const seenWays = new Set<string>(), seenRoutes = new Set<number>(), seenPlaces = new Set<string>();
  const out: TrailData = { ways: [], routes: [], places: [] };
  for (const part of parts) {
    for (const w of part.ways) {
      const key = `${w.id}:${w.nodeIds[0] ?? 0}:${w.nodeIds.at(-1) ?? 0}:${w.nodeIds.length}`;
      if (!seenWays.has(key)) {
        seenWays.add(key);
        out.ways.push(w);
      }
    }
    for (const r of part.routes) if (!seenRoutes.has(r.id)) (seenRoutes.add(r.id), out.routes.push(r));
    for (const p of part.places) if (!seenPlaces.has(p.id)) (seenPlaces.add(p.id), out.places.push(p));
  }
  return out;
}

// MARK: Rejilla

/** Una caja en grados. */
export interface TrailBox {
  south: number;
  west: number;
  north: number;
  east: number;
}

/** «41.74000,-1.90000,41.84000,-1.77000», como la pide Overpass. */
export const overpassBox = (b: TrailBox) => [b.south, b.west, b.north, b.east].map((v) => v.toFixed(5)).join(",");

/**
 * Teselas de 0,05° (unos 5,5 × 4 km en el Pirineo): lo ya guardado no se vuelve a pedir y lo que
 * falta va en una sola consulta (cada consulta espera su turno en Overpass).
 */
export const TILE_SIZE = 0.05;

export interface TrailTile {
  x: number;
  y: number;
}

export const tileAt = (lat: number, lon: number): TrailTile => ({ x: Math.floor(lon / TILE_SIZE), y: Math.floor(lat / TILE_SIZE) });
export const tileKey = (t: TrailTile) => `${t.x}_${t.y}`;
export const tileBox = (t: TrailTile): TrailBox => ({
  south: t.y * TILE_SIZE,
  west: t.x * TILE_SIZE,
  north: (t.y + 1) * TILE_SIZE,
  east: (t.x + 1) * TILE_SIZE,
});

/** Las teselas que tocan una caja (un borde justo en la rejilla no añade la de al lado). */
export function tilesCovering(box: TrailBox): TrailTile[] {
  const low = tileAt(Math.min(box.north, box.south + 1e-9), Math.min(box.east, box.west + 1e-9));
  const high = tileAt(Math.max(box.south, box.north - 1e-9), Math.max(box.west, box.east - 1e-9));
  const tiles: TrailTile[] = [];
  for (let y = low.y; y <= Math.max(low.y, high.y); y++) for (let x = low.x; x <= Math.max(low.x, high.x); x++) tiles.push({ x, y });
  return tiles;
}

/** Junta teselas en pocos rectángulos (tramos de cada fila, y filas seguidas con los mismos extremos). */
export function tileRectangles(tiles: TrailTile[]): TrailBox[] {
  const rects: { x0: number; x1: number; y0: number; y1: number }[] = [];
  const rows = new Map<number, number[]>();
  const seen = new Set<string>();
  for (const t of tiles) {
    if (seen.has(tileKey(t))) continue;
    seen.add(tileKey(t));
    rows.set(t.y, [...(rows.get(t.y) ?? []), t.x]);
  }
  for (const y of [...rows.keys()].sort((a, b) => a - b)) {
    const xs = rows.get(y)!.sort((a, b) => a - b);
    let start = xs[0]!, end = start;
    const runs: [number, number][] = [];
    for (const x of xs.slice(1)) {
      if (x === end + 1) end = x;
      else {
        runs.push([start, end]);
        start = end = x;
      }
    }
    runs.push([start, end]);
    for (const [x0, x1] of runs) {
      const r = rects.find((r) => r.x0 === x0 && r.x1 === x1 && r.y1 === y - 1);
      if (r) r.y1 = y;
      else rects.push({ x0, x1, y0: y, y1: y });
    }
  }
  return rects.map((r) => ({ south: r.y0 * TILE_SIZE, west: r.x0 * TILE_SIZE, north: (r.y1 + 1) * TILE_SIZE, east: (r.x1 + 1) * TILE_SIZE }));
}

// MARK: Overpass

/**
 * Todo lo de varias cajas en una sola consulta. Empieza con tres recuentos (caminos, sus nodos y
 * rutas señalizadas) para saber con los primeros bytes cuánto va a ocupar. Deja fuera aceras, pasos
 * de cebra y accesos a garajes y aparcamientos. Pide 60 s y 128 MB como mucho: con los servidores
 * llenos, Overpass admite antes las consultas que piden menos (una zona de 0,36° cabe de sobra).
 */
export function overpassQuery(boxes: TrailBox[]): string {
  const highways = "path|footway|track|bridleway|steps|pedestrian|living_street|cycleway|residential|unclassified|service|tertiary|via_ferrata";
  const way = `way["highway"~"^(${highways})$"]["footway"!~"^(sidewalk|crossing|traffic_island)$"]["service"!~"^(parking_aisle|driveway|drive-through|emergency_access)$"]`;
  const placeFilters = [
    `nwr["amenity"="parking"]`,
    `node["highway"="trailhead"]`,
    `node["natural"="spring"]`,
    `node["amenity"="drinking_water"]`,
    `nwr["tourism"~"^(alpine_hut|wilderness_hut)$"]`,
    `nwr["amenity"="shelter"]`,
    `node["tourism"="viewpoint"]`,
  ];
  const ways = boxes.map((b) => `  ${way}(${overpassBox(b)});`).join("\n");
  const routes = boxes.map((b) => `  rel["route"="hiking"](${overpassBox(b)});`).join("\n");
  const places = boxes.flatMap((b) => placeFilters.map((f) => `  ${f}(${overpassBox(b)});`)).join("\n");
  return `[out:json][timeout:60][maxsize:134217728];
(
${ways}
)->.w;
node(w.w)->.n;
(
${routes}
)->.r;
.w out count;
.n out count;
.r out count;
.w out body geom qt;
(
${places}
);
out center qt;
.r out body qt;`;
}

/**
 * Lo que va a ocupar la respuesta (bytes), con los tres recuentos del principio: unos 68 bytes por
 * nodo, 300 por camino y 5 KB por ruta señalizada. Mejor pasarse que quedarse corto. `null` hasta que
 * llegan los tres.
 */
export function expectedSize(prefix: string): number | null {
  const text = prefix.slice(0, 16_384);
  const counts: string[] = [];
  let rest = text;
  while (counts.length < 3) {
    const found = rest.indexOf(`"type": "count"`);
    if (found < 0) break;
    const after = rest.slice(found + `"type": "count"`.length);
    const total = after.indexOf(`"total"`);
    if (total < 0) return null;
    const close = after.indexOf("}", total + `"total"`.length);
    if (close < 0) return null;
    counts.push(after.slice(0, close));
    rest = after.slice(close);
  }
  if (counts.length < 3) return null;
  const largest = (key: string) =>
    Math.max(
      0,
      ...counts.map((block) => {
        const i = block.indexOf(`"${key}"`);
        if (i < 0) return 0;
        const m = /\d+/.exec(block.slice(i + key.length + 2));
        return m ? Number(m[0]) : 0;
      }),
    );
  return largest("nodes") * 68 + largest("ways") * 300 + largest("relations") * 5_000 + 12_000;
}

export class OverpassError extends Error {
  constructor(
    readonly kind: "server" | "invalid",
    message: string,
  ) {
    super(message);
  }
}

interface Element {
  type: string;
  id: number;
  lat?: number;
  lon?: number;
  center?: GeoPoint;
  nodes?: number[];
  geometry?: (GeoPoint | null)[];
  members?: { type: string; ref: number }[];
  tags?: Tags;
}

export function decodeOverpass(json: string): TrailData {
  let payload: { elements?: Element[]; remark?: string };
  try {
    payload = JSON.parse(json);
  } catch {
    throw new OverpassError("invalid", "invalid");
  }
  if (!payload || !Array.isArray(payload.elements)) throw new OverpassError("invalid", "invalid");
  // Overpass avisa de los fallos en `remark`: lo que haya llegado está a medias y no sirve
  if (payload.remark?.includes("error")) throw new OverpassError("server", payload.remark);
  const ways: TrailWay[] = [], routes: MarkedRoute[] = [], places: TrailPlace[] = [];
  for (const e of payload.elements) {
    const tags = e.tags ?? {};
    if (e.type === "way" && tags.highway != null && e.nodes && e.geometry && e.nodes.length === e.geometry.length) {
      // Nodos fuera de la caja pueden venir sin coordenadas: el camino se corta ahí
      let ids: number[] = [], points: GeoPoint[] = [];
      const flush = () => {
        if (ids.length >= 2) ways.push({ id: e.id, nodeIds: ids, points, tags });
        ids = [];
        points = [];
      };
      e.nodes.forEach((id, i) => {
        const p = e.geometry![i];
        if (p) {
          ids.push(id);
          points.push({ lat: p.lat, lon: p.lon });
        } else flush();
      });
      flush();
    } else if (e.type === "relation" && tags.route === "hiking") {
      const wayIds = (e.members ?? []).filter((m) => m.type === "way").map((m) => m.ref);
      routes.push({ id: e.id, name: tags.name ?? null, ref: tags.ref ?? null, network: tags.network ?? null, wayIds });
    } else {
      const point = e.lat != null && e.lon != null ? { lat: e.lat, lon: e.lon } : e.center ? { lat: e.center.lat, lon: e.center.lon } : null;
      const place = point ? placeFromTags(`${e.type}/${e.id}`, point, tags) : null;
      if (place) places.push(place);
    }
  }
  return { ways, routes, places };
}
