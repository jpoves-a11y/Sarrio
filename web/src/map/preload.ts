import type mapboxgl from "mapbox-gl";

/**
 * Cargar de verdad lo que va a salir en un mapa de Mapbox, y saber cuándo está.
 *
 * - `jumpTo({ preloadOnly: true })` de Mapbox pide las teselas de una vista pero no avisa al terminar
 *   y las tira después (solo quedan en la caché del navegador). Aquí se usa la misma precarga de cada
 *   fuente (`_preloadTiles`), que sí avisa, y se pueden guardar en memoria las de las próximas vistas.
 * - `frameReady`: todo lo que se ve está cargado (estilo, teselas y etiquetas), y las teselas que
 *   han fallado por la red se vuelven a pedir. Una tesela que no existe (404) cuenta como cargada.
 *
 * Usa partes internas de Mapbox GL JS 3.37 (`_preloadTiles`, `_render`, `style.getSourceCaches`,
 * `_reloadTile`); si alguna falta, se vuelve a lo público (más lento, pero funciona).
 */

interface Tile {
  tileID: { key: number | string; wrapped(): { key: number | string } };
  state: string;
  /** Cuándo llegó (para el fundido de entrada de las teselas de imagen, `raster-fade-duration`). */
  timeAdded?: number;
  getExpiryTimeout?(): number | undefined;
}

interface SourceCache {
  id: string;
  _source?: { type?: string };
  used?: boolean;
  usedForTerrain?: boolean;
  _tiles: Map<number | string, Tile>;
  _cache?: { has(id: Tile["tileID"]): boolean; add(id: Tile["tileID"], tile: Tile, expiry?: number): void };
  _preloadTiles?(tr: unknown[], cb: (err: unknown, tiles: (Tile | undefined)[]) => void): void;
  _reloadTile?(key: number | string, state: string): void;
}

interface InternalMap {
  _preloadTiles?(tr: unknown): unknown;
  _render?(t?: number): void;
  _placementDirty?: boolean;
  _removed?: boolean;
  style?: { getSourceCaches?(): SourceCache[] };
}

const internal = (map: mapboxgl.Map) => map as unknown as InternalMap;
const caches = (map: mapboxgl.Map): SourceCache[] => internal(map).style?.getSourceCaches?.() ?? [];
const isNotFound = (err: unknown) => (err as { status?: number } | null)?.status === 404;

/** Las vistas como las ve Mapbox (sin moverse): las que calcula `jumpTo` con `preloadOnly`. */
export function viewTransforms(map: mapboxgl.Map, cameras: mapboxgl.CameraOptions[]): unknown[] | null {
  const m = internal(map);
  if (typeof m._preloadTiles !== "function") return null;
  const original = m._preloadTiles;
  const captured: unknown[] = [];
  m._preloadTiles = (tr: unknown) => {
    captured.push(tr);
    return m;
  };
  try {
    // `jumpTo` y no `easeTo`: con duración 0 y `preloadOnly`, Mapbox divide 0/0 y se cuelga
    for (const c of cameras) map.jumpTo({ ...c, preloadOnly: true } as mapboxgl.CameraOptions);
  } finally {
    m._preloadTiles = original;
  }
  return captured;
}

export interface PreloadOptions {
  /** De 0 a 1. */
  onProgress?: (fraction: number) => void;
  isCancelled?: () => boolean;
  /** Guardar las teselas en la memoria del mapa (para las vistas que vienen enseguida). */
  keep?: boolean;
  /** Vistas por tanda y tandas a la vez. */
  chunk?: number;
  concurrency?: number;
  /** Reintentos de una tanda con teselas que fallan por la red. */
  retries?: number;
}

/**
 * Pide las teselas de todas esas vistas, en paralelo, y termina cuando han llegado todas (las que
 * fallan por la red se vuelven a pedir). No mueve el mapa ni dibuja.
 */
export async function preloadViews(map: mapboxgl.Map, cameras: mapboxgl.CameraOptions[], o: PreloadOptions = {}): Promise<void> {
  const { onProgress, isCancelled = () => false, keep = false, chunk = 10, concurrency = 4, retries = 3 } = o;
  if (!cameras.length) return onProgress?.(1);
  const transforms = viewTransforms(map, cameras);
  const sources = caches(map).filter((sc) => typeof sc._preloadTiles === "function");
  if (!transforms || !sources.length) return legacyPreload(map, cameras, onProgress, isCancelled);

  const chunks: unknown[][] = [];
  for (let i = 0; i < transforms.length; i += chunk) chunks.push(transforms.slice(i, i + chunk));
  let done = 0;
  let next = 0;
  const worker = async () => {
    while (next < chunks.length && !isCancelled()) {
      const trs = chunks[next++]!;
      for (let attempt = 0; ; attempt++) {
        const failed = await preloadChunk(map, sources, trs, keep);
        if (!failed || attempt >= retries || isCancelled()) break;
        await new Promise((r) => setTimeout(r, 500 * 2 ** attempt));
      }
      done++;
      onProgress?.(done / chunks.length);
    }
  };
  await Promise.all(Array.from({ length: Math.min(concurrency, chunks.length) }, worker));
}

/** Una tanda en todas las fuentes que se usan; `true` si alguna tesela falló por la red. */
function preloadChunk(map: mapboxgl.Map, sources: SourceCache[], trs: unknown[], keep: boolean): Promise<boolean> {
  // Solo las fuentes que pinta algo (el estilo Standard trae muchas que no se ven)
  const used = sources.filter((sc) => sc.used !== false || sc.usedForTerrain);
  return Promise.all(
    used.map(
      (sc) =>
        new Promise<boolean>((resolve) => {
          try {
            sc._preloadTiles!(trs, (err, tiles) => {
              if (keep && !internal(map)._removed) keepTiles(sc, tiles);
              resolve(!!err && !isNotFound(err));
            });
          } catch {
            resolve(false);
          }
        }),
    ),
  ).then((r) => r.some(Boolean));
}

/**
 * Carga por delante lo que va a salir en los próximos `window` segundos, de tanda en tanda (nunca
 * más de una a la vez): Mapbox atiende las descargas por orden de llegada, y si se le piden demasiadas
 * por delante, lo que se ve ahora espera detrás.
 */
export class AheadLoader {
  private next = 0;
  private busy = false;

  constructor(
    private readonly map: mapboxgl.Map,
    private readonly views: { t: number; view: mapboxgl.CameraOptions }[],
    private readonly window: number,
    private readonly o: { chunk?: number; isCancelled?: () => boolean } = {},
  ) {}

  /** Desde el instante `t` (al saltar en el vuelo). */
  reset(t: number) {
    const i = this.views.findIndex((v) => v.t >= t);
    this.next = i < 0 ? this.views.length : i;
  }

  /** Lo pendiente hasta `t + window`, si no hay ya una tanda en marcha. */
  tick(t: number) {
    if (this.busy || this.o.isCancelled?.()) return;
    const batch: mapboxgl.CameraOptions[] = [];
    while (this.next < this.views.length && this.views[this.next]!.t <= t + this.window && batch.length < (this.o.chunk ?? 6)) batch.push(this.views[this.next++]!.view);
    if (!batch.length) return;
    this.busy = true;
    void preloadViews(this.map, batch, { keep: true, chunk: batch.length, concurrency: 1, retries: 1, isCancelled: this.o.isCancelled })
      .catch(() => undefined)
      .finally(() => {
        this.busy = false;
      });
  }
}

/** Las teselas precargadas, a la memoria del mapa (si no están ya), para usarlas sin esperar. */
function keepTiles(sc: SourceCache, tiles: (Tile | undefined)[]) {
  const cache = sc._cache;
  if (!cache) return;
  for (const tile of tiles) {
    if (!tile || tile.state !== "loaded") continue;
    if (sc._tiles.has(tile.tileID.key) || cache.has(tile.tileID)) continue;
    // Sin su hora de llegada, Mapbox no sabe cuánto lleva de fundido y la pinta transparente
    tile.timeAdded ??= performance.now();
    try {
      cache.add(tile.tileID, tile, tile.getExpiryTimeout?.());
    } catch {
      // Una tesela rara: se volverá a pedir cuando haga falta
    }
  }
}

/** Sin las partes internas: lo público de Mapbox (no se sabe cuándo acaba; se da un respiro). */
async function legacyPreload(map: mapboxgl.Map, cameras: mapboxgl.CameraOptions[], onProgress?: (f: number) => void, isCancelled: () => boolean = () => false) {
  for (let i = 0; i < cameras.length; i += 12) {
    if (isCancelled()) return;
    for (const c of cameras.slice(i, i + 12)) map.jumpTo({ ...c, preloadOnly: true } as mapboxgl.CameraOptions);
    await new Promise((r) => setTimeout(r, 400));
    onProgress?.(Math.min(1, (i + 12) / cameras.length));
  }
}

// ---------------------------------------------------------------------------
// ¿Está todo lo que se ve?
// ---------------------------------------------------------------------------

export class MapLoadError extends Error {}

/**
 * Lleva la cuenta de las teselas que fallan por la red (Mapbox las da por «cargadas») para volver a
 * pedirlas, y dice si lo que se ve está completo.
 */
export class FrameWatch {
  private failed = new WeakMap<object, number>();
  private retryAt = new WeakMap<object, number>();
  private readonly onError = (e: { tile?: Tile; error?: unknown }) => {
    if (e.tile && !isNotFound(e.error)) this.failed.set(e.tile, (this.failed.get(e.tile) ?? 0) + 1);
  };

  constructor(
    private readonly map: mapboxgl.Map,
    private readonly maxRetries = 6,
  ) {
    map.on("error", this.onError as never);
  }

  dispose() {
    this.map.off("error", this.onError as never);
  }

  /** Lo que falta por cargar, por fuente (para medir). */
  pending(): { id: string; type: string; loading: number }[] {
    return caches(this.map)
      .map((sc) => ({ id: sc.id, type: sc._source?.type ?? "?", loading: [...sc._tiles.values()].filter((t) => t.state !== "loaded" && t.state !== "errored").length }))
      .filter((p) => p.loading > 0);
  }

  /**
   * `true` si todo lo de la vista está cargado y colocado. Vuelve a pedir lo que falló.
   * Con `live` (el vuelo en pantalla) solo mira el mapa: no las fuentes propias que se mueven en
   * cada fotograma (`skip`), ni el estilo, ni la colocación de las etiquetas.
   */
  ready(o: { live?: boolean; skip?: (sourceId: string) => boolean; types?: string[] } = {}): boolean {
    const m = internal(this.map);
    if (!o.live && !this.map.isStyleLoaded()) return false;
    const now = performance.now();
    for (const sc of caches(this.map)) {
      if (o.skip?.(sc.id)) continue;
      if (o.types && !o.types.includes(sc._source?.type ?? "")) continue;
      for (const [key, tile] of sc._tiles) {
        if (tile.state === "loaded") continue;
        if (tile.state !== "errored") return false;
        const fails = this.failed.get(tile);
        if (!fails) continue; // no existe (404): no hay nada que pintar
        if (fails > this.maxRetries) throw new MapLoadError("No se ha podido cargar el mapa. Revisa la conexión y vuelve a intentarlo.");
        // Otra vez, con un poco de espera entre intentos
        if ((this.retryAt.get(tile) ?? 0) <= now) {
          this.retryAt.set(tile, now + 400 * 2 ** fails);
          sc._reloadTile?.(key, "reloading");
        }
        return false;
      }
    }
    // Las etiquetas y banderas, colocadas
    return o.live ? true : !m._placementDirty;
  }
}

const RASTER = new Set(["raster", "raster-dem", "raster-array"]);

/**
 * Las teselas de imagen ya cargadas, sin fundido de entrada: en un vídeo hecho fotograma a fotograma
 * (más rápido que el tiempo real), una tesela recién llegada saldría a medio aparecer.
 */
export function settleFades(map: mapboxgl.Map) {
  for (const sc of caches(map)) {
    if (!RASTER.has(sc._source?.type ?? "")) continue;
    for (const tile of sc._tiles.values()) if (tile.state === "loaded") tile.timeAdded = 0;
  }
}

/** Dibuja ya, sin esperar al refresco de la pantalla (funciona con la pestaña oculta). */
export function renderNow(map: mapboxgl.Map): boolean {
  const m = internal(map);
  if (typeof m._render !== "function" || m._removed) return false;
  m._render(performance.now());
  return true;
}

/** Espera a que llegue algo al mapa (una tesela, un error) o a `ms`. */
export function nextMapEvent(map: mapboxgl.Map, ms = 120): Promise<void> {
  return new Promise((resolve) => {
    const done = () => {
      clearTimeout(t);
      map.off("data", done);
      map.off("error", done);
      resolve();
    };
    const t = setTimeout(done, ms);
    map.on("data", done);
    map.on("error", done);
  });
}

/**
 * Dibuja hasta que todo lo que se ve esté cargado. Sin tope de tiempo mientras la red avance; si
 * pasan `stallMs` sin llegar nada, `MapLoadError`. Con `renderNow` no depende del refresco de la
 * pantalla; si no está, se espera al dibujo normal de Mapbox.
 */
export async function untilReady(
  map: mapboxgl.Map,
  watch: FrameWatch,
  o: { stallMs?: number; isCancelled?: () => boolean; onWait?: (ms: number) => void; settle?: boolean } = {},
): Promise<void> {
  const { stallMs = 60_000, isCancelled = () => false, onWait, settle = false } = o;
  const started = performance.now();
  let lastActivity = started;
  const touch = () => (lastActivity = performance.now());
  map.on("data", touch);
  try {
    for (;;) {
      // Lo que ya ha llegado, del todo (antes de dibujar: así el fotograma sale sin fundidos)
      if (settle) settleFades(map);
      if (!renderNow(map)) {
        map.triggerRepaint();
        await new Promise<void>((r) => {
          const t = setTimeout(r, 250);
          map.once("render", () => (clearTimeout(t), r()));
        });
      }
      if (watch.ready()) return;
      if (isCancelled()) throw new DOMException("Cancelado", "AbortError");
      const now = performance.now();
      if (now - lastActivity > stallMs) throw new MapLoadError("El mapa ha dejado de cargar. Revisa la conexión y vuelve a intentarlo.");
      onWait?.(now - started);
      await nextMapEvent(map, 120);
    }
  } finally {
    map.off("data", touch);
  }
}
