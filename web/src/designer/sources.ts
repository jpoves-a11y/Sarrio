import { ElevationModel, ElevationMosaic, terrarium, tilesAround, type ElevationTile } from "../kit/elevation";
import {
  decodeOverpass,
  expectedSize,
  mergeTrailData,
  overpassQuery,
  tileKey,
  tileRectangles,
  tilesCovering,
  type TrailBox,
  type TrailData,
} from "../kit/trails/data";

/**
 * De dónde salen los datos del diseñador (como `TrailDataService` y `TerrainTileStore` de la app),
 * pensado para un Web Worker:
 * - senderos de Overpass, guardados en el navegador por teselas de 0,05° 14 días (IndexedDB); lo que
 *   falta va en una sola consulta, probando los servidores por turnos y esperando cada vez más;
 * - relieve de las teselas Terrarium abiertas de AWS (zoom 12, unos 30 m por píxel), guardadas en la
 *   Cache Storage del navegador.
 */

export type TrailProgress =
  | { state: "waiting"; since: number }
  | { state: "retrying"; at: number; attempt: number }
  | { state: "downloading"; received: number; expected: number | null };

export class TrailFailure extends Error {
  constructor(readonly kind: "offline" | "busy" | "tooLarge") {
    super(
      kind === "offline"
        ? "Sin conexión a internet: no se pueden descargar los senderos de esta zona. Las zonas que ya abriste siguen guardadas en este navegador."
        : kind === "busy"
          ? "Los servidores de OpenStreetMap están saturados y no han contestado. Vuelve a intentarlo en un rato: lo que ya se descargó queda guardado."
          : "La ruta abarca demasiada zona (más de unos 40 km). Acerca los puntos.",
    );
  }
}

/**
 * Se pregunta a los dos a la vez y vale la primera respuesta buena (la otra se cancela).
 * - overpass.private.coffee: contesta en unos segundos cuando le toca uno de sus nodos buenos; los
 *   rotos devuelven al momento una página de error. Se reintenta enseguida (`tries`, cada `gap` ms).
 * - overpass-api.de: datos al día, pero con los servidores llenos hace esperar cerca de un minuto.
 *   No se cancela mientras el otro reintenta: no pierde su sitio en la cola.
 */
const SERVERS = [
  { url: "https://overpass.private.coffee/api/interpreter", patience: 25_000, tries: 4, gap: 1_500 },
  { url: "https://overpass-api.de/api/interpreter", patience: 110_000, tries: 1, gap: 0 },
];
/** Lado máximo de la zona (grados): unos 40 km. */
export const MAX_SPAN = 0.36;
const CACHE_LIFETIME = 14 * 86_400_000;
const RETRY_BUDGET = 180_000;

// MARK: Copia de los senderos (IndexedDB)

interface TileEntry {
  key: string;
  file: string;
  date: number;
}

let dbPromise: Promise<IDBDatabase> | null = null;
function db(): Promise<IDBDatabase> {
  return (dbPromise ??= new Promise((resolve, reject) => {
    const req = indexedDB.open("sarrio-trails", 1);
    req.onupgradeneeded = () => {
      req.result.createObjectStore("tiles", { keyPath: "key" });
      req.result.createObjectStore("files");
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  }));
}

function tx<T>(store: string, mode: IDBTransactionMode, run: (s: IDBObjectStore) => IDBRequest<T> | void): Promise<T | undefined> {
  return db().then(
    (d) =>
      new Promise((resolve, reject) => {
        const t = d.transaction(store, mode);
        const req = run(t.objectStore(store));
        t.oncomplete = () => resolve(req ? req.result : undefined);
        t.onerror = () => reject(t.error);
      }),
  );
}

const getTile = (key: string) => tx<TileEntry>("tiles", "readonly", (s) => s.get(key) as IDBRequest<TileEntry>).catch(() => undefined);
const getFile = (name: string) => tx<string>("files", "readonly", (s) => s.get(name) as IDBRequest<string>).catch(() => undefined);

/** Guarda una descarga y apunta sus teselas; borra las descargas que ya no usa ninguna tesela. */
async function saveDownload(raw: string, keys: string[], date: number) {
  const name = crypto.randomUUID();
  await tx("files", "readwrite", (s) => void s.put(raw, name));
  await tx("tiles", "readwrite", (s) => {
    for (const key of keys) s.put({ key, file: name, date } satisfies TileEntry);
  });
  // Limpieza: las descargas sin teselas
  const entries = (await tx<TileEntry[]>("tiles", "readonly", (s) => s.getAll() as IDBRequest<TileEntry[]>)) ?? [];
  const used = new Set(entries.map((e) => e.file));
  const files = (await tx<IDBValidKey[]>("files", "readonly", (s) => s.getAllKeys())) ?? [];
  const unused = files.filter((f) => !used.has(String(f)));
  if (unused.length) await tx("files", "readwrite", (s) => unused.forEach((f) => s.delete(f)));
  return name;
}

/** Los senderos de la zona: lo guardado y, en una consulta, lo que falte. */
export async function trailsIn(area: TrailBox, progress: (p: TrailProgress) => void, signal?: AbortSignal): Promise<TrailData> {
  if (Math.max(area.north - area.south, area.east - area.west) > MAX_SPAN) throw new TrailFailure("tooLarge");
  const tiles = tilesCovering(area);
  const now = Date.now();
  const entries = new Map<string, TileEntry | undefined>();
  for (const t of tiles) entries.set(tileKey(t), await getTile(tileKey(t)));
  const missing = tiles.filter((t) => {
    const e = entries.get(tileKey(t));
    return !e || now - e.date >= CACHE_LIFETIME;
  });
  const decoded = new Map<string, TrailData>();
  let failure: unknown = null;
  if (missing.length) {
    try {
      const { raw, data } = await download(tileRectangles(missing), progress, signal);
      const name = await saveDownload(raw, missing.map(tileKey), now).catch(() => null);
      for (const t of missing) entries.set(tileKey(t), { key: tileKey(t), file: name ?? "memoria", date: now });
      decoded.set(name ?? "memoria", data);
    } catch (e) {
      if ((e as Error).name === "AbortError") throw e;
      failure = e;
    }
  }
  // Los ficheros que cubren la zona; sin red, también los de hace más de 14 días
  const files: string[] = [];
  for (const t of tiles) {
    const e = entries.get(tileKey(t));
    if (!e) throw failure ?? new TrailFailure("busy");
    if (!files.includes(e.file)) files.push(e.file);
  }
  const parts: TrailData[] = [];
  for (const file of files) {
    const ready = decoded.get(file);
    if (ready) {
      parts.push(ready);
      continue;
    }
    const raw = await getFile(file);
    try {
      if (raw == null) throw new Error("sin copia");
      parts.push(decodeOverpass(raw));
    } catch {
      // Una copia estropeada: fuera, y que se vuelva a pedir
      await tx("tiles", "readwrite", (s) => {
        for (const t of tiles) if (entries.get(tileKey(t))?.file === file) s.delete(tileKey(t));
      }).catch(() => {});
      throw failure ?? new TrailFailure("busy");
    }
  }
  return mergeTrailData(parts);
}

const sleep = (ms: number, signal?: AbortSignal) =>
  new Promise<void>((resolve, reject) => {
    const t = setTimeout(resolve, ms);
    signal?.addEventListener("abort", () => (clearTimeout(t), reject(new DOMException("Cancelado", "AbortError"))), { once: true });
  });

/** Una consulta: los dos servidores a la vez y, si fallan los dos, otra vuelta esperando cada vez más. */
async function download(boxes: TrailBox[], progress: (p: TrailProgress) => void, signal?: AbortSignal): Promise<{ raw: string; data: TrailData }> {
  const body = "data=" + encodeURIComponent(overpassQuery(boxes));
  const started = Date.now();
  let pause = 2_000;
  let attempt = 1;
  for (;;) {
    if (signal?.aborted) throw new DOMException("Cancelado", "AbortError");
    progress({ state: "waiting", since: started });
    const won = await race(body, progress, signal);
    if (won) return won;
    // Los dos ocupados o rotos: otra vuelta, esperando cada vez más
    if (Date.now() - started >= RETRY_BUDGET) throw new TrailFailure("busy");
    attempt++;
    progress({ state: "retrying", at: Date.now() + pause, attempt });
    await sleep(pause, signal);
    pause = Math.min(pause * 2, 12_000);
  }
}

/**
 * Una vuelta: la consulta a los dos servidores a la vez. Vale la primera respuesta buena (JSON de
 * Overpass sin errores dentro) y la otra se cancela. `null` si ninguno ha contestado bien.
 */
async function race(body: string, progress: (p: TrailProgress) => void, signal?: AbortSignal): Promise<{ raw: string; data: TrailData } | null> {
  const round = new AbortController();
  const onAbort = () => round.abort();
  signal?.addEventListener("abort", onAbort, { once: true });
  // Solo se enseña lo que llega de uno (el primero que empieza a mandar datos)
  let reporter: string | null = null;
  const report = (who: string) => (p: TrailProgress) => {
    if (p.state !== "downloading") return;
    reporter ??= who;
    if (reporter === who) progress(p);
  };
  const ask = async (server: (typeof SERVERS)[number]) => {
    for (let k = 0; k < server.tries; k++) {
      if (round.signal.aborted) throw new DOMException("Cancelado", "AbortError");
      try {
        const raw = await fetchStreaming(server.url, body, server.patience, report(server.url), round.signal);
        // Overpass avisa de los fallos dentro de la respuesta (tiempo agotado, memoria)
        return { raw, data: decodeOverpass(raw) };
      } catch (e) {
        if (round.signal.aborted) throw e;
        if (e instanceof TypeError && typeof navigator !== "undefined" && navigator.onLine === false) throw new TrailFailure("offline");
        // Un nodo roto, saturado, la respuesta a medias…: otra vez (si le quedan intentos)
        if (reporter === server.url) reporter = null;
        if (k < server.tries - 1) await sleep(server.gap, round.signal);
      }
    }
    throw new Error("sin respuesta");
  };
  try {
    return await Promise.any(SERVERS.map(ask));
  } catch (e) {
    if (signal?.aborted) throw new DOMException("Cancelado", "AbortError");
    const offline = e instanceof AggregateError ? e.errors.find((x) => x instanceof TrailFailure) : null;
    if (offline) throw offline;
    return null;
  } finally {
    // El que no ha ganado, fuera
    round.abort();
    signal?.removeEventListener("abort", onAbort);
  }
}

class Rejected extends Error {}

/**
 * Una consulta que avisa de lo que va llegando: bytes recibidos y, en cuanto llegan los recuentos del
 * principio, el total. Se da por perdida si pasa `patience` ms sin recibir nada.
 */
async function fetchStreaming(url: string, body: string, patience: number, progress: (p: TrailProgress) => void, signal?: AbortSignal): Promise<string> {
  const controller = new AbortController();
  const abort = () => controller.abort();
  signal?.addEventListener("abort", abort, { once: true });
  let idle = setTimeout(() => controller.abort(new DOMException("Sin respuesta", "TimeoutError")), patience);
  const touch = () => {
    clearTimeout(idle);
    idle = setTimeout(() => controller.abort(new DOMException("Sin respuesta", "TimeoutError")), patience);
  };
  try {
    const res = await fetch(url, {
      method: "POST",
      body,
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      signal: controller.signal,
    });
    // Un nodo roto contesta 200 con una página de error: solo vale el JSON
    if (res.status !== 200 || !(res.headers.get("content-type") ?? "").includes("application/json") || !res.body) throw new Rejected(String(res.status));
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let text = "";
    let bytes = 0;
    let expected: number | null = null;
    let lookedForSize = false;
    let lastReport = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      touch();
      bytes += value.byteLength;
      text += decoder.decode(value, { stream: true });
      // Los recuentos van en los primeros cientos de bytes
      if (!lookedForSize && text.length >= 256) {
        expected = expectedSize(text);
        lookedForSize = expected != null || text.length > 16_384;
      }
      if (Date.now() - lastReport > 120) {
        lastReport = Date.now();
        progress({ state: "downloading", received: bytes, expected });
      }
    }
    text += decoder.decode();
    progress({ state: "downloading", received: bytes, expected });
    return text;
  } catch (e) {
    if (controller.signal.aborted && controller.signal.reason?.name === "TimeoutError") throw controller.signal.reason;
    throw e;
  } finally {
    clearTimeout(idle);
    signal?.removeEventListener("abort", abort);
  }
}

// MARK: Relieve

const TERRAIN_ZOOM = 12;
const terrainCache = () => (typeof caches !== "undefined" ? caches.open("sarrio-terrain-v1").catch(() => null) : Promise.resolve(null));

/** Una tesela: del navegador si ya estaba, si no de la red (y se guarda). */
async function terrainTile(zoom: number, x: number, y: number): Promise<ElevationTile | null> {
  const url = `https://s3.amazonaws.com/elevation-tiles-prod/terrarium/${zoom}/${x}/${y}.png`;
  const cache = await terrainCache();
  let res = (await cache?.match(url)) ?? null;
  if (!res) {
    try {
      res = await fetch(url);
      if (!res.ok) return null;
      await cache?.put(url, res.clone()).catch(() => {});
    } catch {
      return null;
    }
  }
  try {
    // Sin gestión de color: los colores son alturas codificadas
    const bitmap = await createImageBitmap(await res.blob(), { colorSpaceConversion: "none", premultiplyAlpha: "none" });
    const size = bitmap.width;
    const canvas = new OffscreenCanvas(size, size);
    const ctx = canvas.getContext("2d", { willReadFrequently: true })!;
    ctx.drawImage(bitmap, 0, 0);
    bitmap.close();
    return terrarium(zoom, x, y, size, ctx.getImageData(0, 0, size, size).data);
  } catch {
    return null;
  }
}

/** El relieve en un radio (unos 30 m por píxel), 6 teselas a la vez. */
export async function terrainAround(lat: number, lon: number, radius: number, progress: (done: number, total: number) => void): Promise<ElevationModel> {
  const keys = tilesAround(lat, lon, radius, TERRAIN_ZOOM);
  const tiles: ElevationTile[] = [];
  let next = 0, done = 0;
  progress(0, keys.length);
  const worker = async () => {
    while (next < keys.length) {
      const k = keys[next++]!;
      const t = await terrainTile(TERRAIN_ZOOM, k.x, k.y);
      if (t) tiles.push(t);
      progress(++done, keys.length);
    }
  };
  await Promise.all(Array.from({ length: Math.min(6, keys.length) }, worker));
  const mosaic = ElevationMosaic.from(tiles);
  return new ElevationModel(mosaic ? [mosaic] : []);
}
