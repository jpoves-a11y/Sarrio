import { ArrayBufferTarget, Muxer } from "mp4-muxer";
import type { PeakRef } from "../api/types";
import { ReplayDirector } from "../kit/replay/director";
import type { TrackPoint } from "../kit/types";
import { ACCENT, applyMountainLook, mapboxgl, mapboxToken, tuneMapbox } from "../map/mapbox";
import { isStandard, mapLook, STYLE_URLS } from "../map/mapLook";
import { AheadLoader, FrameWatch, preloadViews, untilReady } from "../map/preload";
import { setPrefetchPaused } from "../map/prefetch";
import { cameraOptions, ReplayScene, replayStats } from "./scene";

/**
 * «Compartir en 3D» en la web: el vídeo del vuelo, fotograma a fotograma y no en directo.
 *
 * 1. Las teselas del vuelo (la cámara cada 0,2 s) se piden en orden: los primeros 4 s antes de
 *    empezar y el resto, por delante del fotograma que se crea, de tanda en tanda.
 * 2. Cada fotograma se coloca con el director a 30 fps exactos y se dibuja en el momento, sin esperar
 *    al refresco de la pantalla (funciona igual con la pestaña oculta).
 * 3. **Ningún fotograma entra en el vídeo hasta que todo lo que se ve está cargado** (`untilReady`):
 *    sin tiempos de espera que dejen pasar uno a medias. Las teselas de los próximos 5 s se guardan
 *    en la memoria del mapa para no tener que esperar. Si la red deja de responder, se para con un
 *    aviso: nunca un vídeo con huecos.
 * 4. Encima, una capa fija dibujada una vez (sombra, título, marca y atribución) y las cifras, que se
 *    redibujan solo cuando cambian. Lo codifica el navegador (WebCodecs, H.264 por hardware si lo
 *    hay) en un MP4. Sin WebCodecs (navegadores antiguos) se graba en directo con MediaRecorder.
 */
export type VideoFormatId = "vertical" | "square" | "landscape";

export const VIDEO_FORMATS: Record<VideoFormatId, { width: number; height: number; label: string; hint: string }> = {
  vertical: { width: 1080, height: 1920, label: "Vertical", hint: "Reels, TikTok, estados" },
  square: { width: 1080, height: 1080, label: "Cuadrado", hint: "Publicaciones" },
  landscape: { width: 1920, height: 1080, label: "Horizontal", hint: "YouTube, ordenador" },
};

export const FPS = 30;
/** Tras llegar, un poco del giro final (el vídeo dura lo que el vuelo, como en la app). */
const ORBIT_TAIL = 2;
/** Segundos de vuelo que se cargan antes de empezar y por delante del fotograma, en la memoria del mapa. */
const HEAD = 4;
const LOOKAHEAD = 5;

export interface VideoProgress {
  phase: "map" | "frames" | "finishing";
  fraction: number;
  /** Segundos que faltan, si se sabe. */
  remaining: number | null;
}

export interface VideoResult {
  blob: Blob;
  mime: string;
  extension: "mp4" | "webm";
  seconds: number;
  /** Lo que ha tardado en crearse (s). */
  took: number;
}

export interface VideoInput {
  title: string;
  date: string;
  track: TrackPoint[];
  peaks: PeakRef[];
  startAt: number | null;
  durationS: number | null;
  speed: number;
  format: VideoFormatId;
  signal: AbortSignal;
  onProgress: (p: VideoProgress) => void;
}

/** Lo que ha pasado al crear el último vídeo (para medir y comprobar). */
export interface VideoStats {
  frames: number;
  preloadMs: number;
  framesMs: number;
  waitMs: number;
  waitedFrames: number;
  /** Fotogramas metidos con algo del mapa sin cargar: tiene que ser 0. */
  incomplete: number;
  hardware: boolean;
}

export const canEncodeMp4 = () => typeof window !== "undefined" && "VideoEncoder" in window && "VideoFrame" in window;

export async function renderReplayVideo(input: VideoInput): Promise<VideoResult> {
  const started = performance.now();
  const { width, height } = VIDEO_FORMATS[input.format];
  const token = await mapboxToken();
  if (!token) throw new Error("Falta el token de Mapbox de la web.");
  mapboxgl.accessToken = token;
  setPrefetchPaused(true);

  await Promise.all([document.fonts.load(`700 40px Geist`), document.fonts.load(`600 20px Geist`), document.fonts.load(`500 14px Geist`)]).catch(() => undefined);
  const [mark, wordmark, mapboxLogo] = await Promise.all([loadImage("/brand/sarrio-mark.svg"), loadImage("/brand/wordmark.png"), mapboxLogoImage()]);

  // El mapa del vídeo, fuera de la pantalla, a la mitad de tamaño con densidad 2: los textos del
  // mapa se ven como en un móvil y el lienzo sale a la resolución del vídeo
  const restoreRatio = forcePixelRatio(2);
  const holder = document.createElement("div");
  holder.style.cssText = `position:fixed;left:-${width + 200}px;top:0;width:${width / 2}px;height:${height / 2}px;pointer-events:none;`;
  document.body.appendChild(holder);
  const look = mapLook.get();
  const map = new mapboxgl.Map({
    container: holder,
    style: STYLE_URLS[look.kind],
    interactive: false,
    preserveDrawingBuffer: true,
    antialias: true,
    attributionControl: false,
    fadeDuration: 0,
    // Las teselas de los próximos segundos tienen que caber en la memoria
    minTileCacheSize: 240,
    maxTileCacheSize: 1200,
    center: [input.track[0]!.lon, input.track[0]!.lat],
    zoom: 10,
  });
  tuneMapbox(map);
  const watch = new FrameWatch(map);
  const stats: VideoStats = { frames: 0, preloadMs: 0, framesMs: 0, waitMs: 0, waitedFrames: 0, incomplete: 0, hardware: false };
  (globalThis as { __sarrioVideoStats?: VideoStats }).__sarrioVideoStats = stats;
  const cancelled = () => input.signal.aborted;

  try {
    await new Promise<void>((resolve, reject) => {
      map.once("style.load", () => resolve());
      map.once("error", (e) => reject(e.error ?? new Error("No se ha podido cargar el mapa.")));
    });
    applyMountainLook(map, { look, places: false, exaggeration: 1.4 });
    const scene = new ReplayScene(map, input.track, input.peaks, input.startAt, input.durationS, isStandard(look.kind));
    scene.overlayHiker = true;
    scene.setup();
    const timeline = scene.timeline(input.speed);
    const seconds = timeline.total + ORBIT_TAIL;
    // Solo para pruebas: crear solo los primeros fotogramas (la web nunca lo pone)
    const limit = (globalThis as { __sarrioVideoFrameLimit?: number }).__sarrioVideoFrameLimit;
    const frames = Math.min(Math.ceil(seconds * FPS), limit ?? Infinity);
    stats.frames = frames;

    // 1. Las teselas del vuelo, en orden: los primeros segundos antes de empezar (en la memoria del
    //    mapa) y el resto por delante mientras se crea, de tanda en tanda (`AheadLoader`)
    const schedule = ReplayDirector.cameraSchedule(timeline, { until: seconds, every: 0.2 }).map((s) => ({ t: s.t, view: cameraOptions(map, s.camera) }));
    const head = schedule.filter((s) => s.t <= HEAD).map((s) => s.view);
    const preloadStart = performance.now();
    await preloadViews(map, head, {
      onProgress: (f) => input.onProgress({ phase: "map", fraction: f * 0.15, remaining: null }),
      isCancelled: cancelled,
      keep: true,
      chunk: 6,
      concurrency: 3,
    });
    stats.preloadMs = performance.now() - preloadStart;
    if (cancelled()) throw abortError();
    const ahead = new AheadLoader(map, schedule, LOOKAHEAD, { chunk: 8, isCancelled: cancelled });
    ahead.reset(HEAD);

    // 2. El lienzo del vídeo: el mapa, la capa fija y las cifras
    const out = document.createElement("canvas");
    out.width = width;
    out.height = height;
    const ctx = out.getContext("2d", { alpha: false })!;
    const fixed = fixedLayer(width, height, { title: input.title, date: input.date, mark, wordmark, mapboxLogo, satellite: look.kind === "satellite" });
    const figures = figuresLayer(width, height);

    const director = new ReplayDirector(timeline);
    const sink = canEncodeMp4() ? await mp4Sink(width, height) : webmSink(out);
    stats.hardware = sink.hardware;
    const framesStarted = performance.now();
    for (let i = 0; i < frames; i++) {
      if (cancelled()) throw abortError();
      const t = i / FPS;
      // Lo de los próximos segundos, a la memoria del mapa
      ahead.tick(t);

      const frame = director.frame(t, i === 0 ? 0 : 1 / FPS);
      scene.apply(frame);
      const before = performance.now();
      let waited = false;
      await untilReady(map, watch, { isCancelled: cancelled, onWait: () => (waited = true), settle: true });
      if (waited) {
        stats.waitedFrames++;
        stats.waitMs += performance.now() - before;
      }
      if (!map.areTilesLoaded()) stats.incomplete++;
      ctx.drawImage(map.getCanvas(), 0, 0, width, height);
      if (scene.hiker) drawHiker(ctx, map.project([scene.hiker.lon, scene.hiker.lat]), width / (width / 2));
      ctx.drawImage(fixed, 0, 0);
      figures.draw(ctx, replayStats(scene.plan, frame.trail));
      await sink.add(out, i);
      const done = (i + 1) / frames;
      const rate = (performance.now() - framesStarted) / 1000 / (i + 1);
      input.onProgress({ phase: "frames", fraction: 0.15 + done * 0.83, remaining: rate * (frames - i - 1) });
    }
    stats.framesMs = performance.now() - framesStarted;
    input.onProgress({ phase: "finishing", fraction: 0.99, remaining: 1 });
    const blob = await sink.finish();
    return { blob, mime: sink.mime, extension: sink.extension, seconds, took: (performance.now() - started) / 1000 };
  } finally {
    watch.dispose();
    map.remove();
    holder.remove();
    restoreRatio();
    setPrefetchPaused(false);
  }
}

// ---------------------------------------------------------------------------
// Codificación
// ---------------------------------------------------------------------------

interface Sink {
  mime: string;
  extension: "mp4" | "webm";
  hardware: boolean;
  add(canvas: HTMLCanvasElement, index: number): Promise<void>;
  finish(): Promise<Blob>;
}

/** H.264 con WebCodecs (por hardware si lo hay) en un MP4 que se puede subir a cualquier red. */
async function mp4Sink(width: number, height: number): Promise<Sink> {
  const bitrate = Math.min(40_000_000, Math.max(10_000_000, width * height * 7));
  const candidates = ["avc1.640034", "avc1.640033", "avc1.4d0034", "avc1.42003e"];
  let config: VideoEncoderConfig | null = null;
  // Primero por hardware; si no hay, como diga el navegador
  for (const hardwareAcceleration of ["prefer-hardware", "no-preference"] as const) {
    for (const codec of candidates) {
      const c: VideoEncoderConfig = { codec, width, height, bitrate, framerate: FPS, latencyMode: "quality", avc: { format: "avc" }, hardwareAcceleration };
      const support = await VideoEncoder.isConfigSupported(c).catch(() => null);
      if (support?.supported) {
        config = c;
        break;
      }
    }
    if (config) break;
  }
  if (!config) throw new Error("Este navegador no sabe crear vídeo H.264.");
  const muxer = new Muxer({ target: new ArrayBufferTarget(), video: { codec: "avc", width, height, frameRate: FPS }, fastStart: "in-memory" });
  let failure: Error | null = null;
  const encoder = new VideoEncoder({
    output: (chunk, meta) => muxer.addVideoChunk(chunk, meta),
    error: (e) => (failure = e instanceof Error ? e : new Error(String(e))),
  });
  encoder.configure(config);
  // Que el codificador no se quede atrás (memoria): se espera a que suelte uno, sin temporizadores
  // (que el navegador frena en las pestañas ocultas)
  const drained = () =>
    new Promise<void>((resolve) => {
      const t = setTimeout(resolve, 50);
      encoder.addEventListener("dequeue", () => (clearTimeout(t), resolve()), { once: true });
    });
  return {
    mime: "video/mp4",
    extension: "mp4",
    hardware: config.hardwareAcceleration === "prefer-hardware",
    async add(canvas, index) {
      if (failure) throw failure;
      while (encoder.encodeQueueSize > 8) await drained();
      const frame = new VideoFrame(canvas, { timestamp: Math.round((index * 1_000_000) / FPS), duration: Math.round(1_000_000 / FPS) });
      encoder.encode(frame, { keyFrame: index % FPS === 0 });
      frame.close();
    },
    async finish() {
      await encoder.flush();
      encoder.close();
      if (failure) throw failure;
      muxer.finalize();
      return new Blob([muxer.target.buffer], { type: "video/mp4" });
    },
  };
}

/** Sin WebCodecs: el lienzo se graba en directo (WebM), a su ritmo real. */
function webmSink(canvas: HTMLCanvasElement): Sink {
  const stream = canvas.captureStream(FPS);
  const mime = ["video/webm;codecs=vp9", "video/webm;codecs=vp8", "video/webm"].find((m) => MediaRecorder.isTypeSupported(m)) ?? "video/webm";
  const recorder = new MediaRecorder(stream, { mimeType: mime, videoBitsPerSecond: 12_000_000 });
  const chunks: Blob[] = [];
  recorder.ondataavailable = (e) => e.data.size && chunks.push(e.data);
  let startedAt = 0;
  return {
    mime: "video/webm",
    extension: "webm",
    hardware: false,
    async add(_canvas, index) {
      if (index === 0) {
        recorder.start(1000);
        startedAt = performance.now();
      }
      // En directo: cada fotograma a su hora
      const due = startedAt + (index * 1000) / FPS;
      const wait = due - performance.now();
      if (wait > 0) await new Promise((r) => setTimeout(r, wait));
    },
    finish() {
      return new Promise((resolve) => {
        recorder.onstop = () => resolve(new Blob(chunks, { type: "video/webm" }));
        recorder.stop();
      });
    },
  };
}

// ---------------------------------------------------------------------------
// Mapa y dibujo
// ---------------------------------------------------------------------------

/**
 * Mapbox toma la densidad de `window.devicePixelRatio`: se fija mientras se crea el vídeo para que
 * el lienzo salga a la resolución pedida en cualquier pantalla.
 */
function forcePixelRatio(ratio: number): () => void {
  const own = Object.getOwnPropertyDescriptor(window, "devicePixelRatio");
  try {
    Object.defineProperty(window, "devicePixelRatio", { configurable: true, get: () => ratio });
  } catch {
    return () => undefined;
  }
  return () => {
    if (own) Object.defineProperty(window, "devicePixelRatio", own);
    else delete (window as { devicePixelRatio?: number }).devicePixelRatio;
  };
}

function loadImage(src: string): Promise<HTMLImageElement | null> {
  return new Promise((resolve) => {
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => resolve(null);
    img.src = src;
  });
}

/** El logo de Mapbox, tal como lo trae su hoja de estilos (va en el vídeo con la atribución). */
async function mapboxLogoImage(): Promise<HTMLImageElement | null> {
  const probe = document.createElement("a");
  probe.className = "mapboxgl-ctrl-logo";
  probe.style.cssText = "position:fixed;left:-9999px;top:0;";
  document.body.appendChild(probe);
  const bg = getComputedStyle(probe).backgroundImage;
  probe.remove();
  const url = /url\("?(.*?)"?\)/.exec(bg)?.[1];
  return url ? loadImage(url) : null;
}

interface OverlayParts {
  title: string;
  date: string;
  mark: HTMLImageElement | null;
  wordmark: HTMLImageElement | null;
  mapboxLogo: HTMLImageElement | null;
  satellite: boolean;
}

/**
 * Lo que no cambia en todo el vídeo, dibujado una vez: la sombra de arriba (para leer las cifras
 * sobre nieve o roca clara, como la app), el título y la fecha, la marca de Sarrio y la atribución
 * obligatoria de los mapas con el logo de Mapbox.
 */
function fixedLayer(w: number, h: number, o: OverlayParts): HTMLCanvasElement {
  const canvas = document.createElement("canvas");
  canvas.width = w;
  canvas.height = h;
  const ctx = canvas.getContext("2d")!;
  const u = Math.min(w, h) / 1080; // unidad: 1 en 1080 px
  const shade = ctx.createLinearGradient(0, 0, 0, 420 * u);
  shade.addColorStop(0, "rgba(0,0,0,0.42)");
  shade.addColorStop(0.55, "rgba(0,0,0,0.12)");
  shade.addColorStop(1, "rgba(0,0,0,0)");
  ctx.fillStyle = shade;
  ctx.fillRect(0, 0, w, 420 * u);

  ctx.save();
  ctx.textAlign = "center";
  ctx.shadowColor = "rgba(0,0,0,0.5)";
  ctx.shadowBlur = 8 * u;
  ctx.shadowOffsetY = 2 * u;
  // Título (sin cortar: se encoge y, si hace falta, en dos líneas) y fecha
  ctx.fillStyle = "rgba(255,255,255,0.92)";
  const lines = fitTitle(ctx, o.title, w - 120 * u, u);
  lines.text.forEach((line, i) => ctx.fillText(line, w / 2, (92 - (lines.text.length - 1 - i) * lines.size * 1.15) * u));
  ctx.fillStyle = "rgba(255,255,255,0.72)";
  ctx.font = `500 ${22 * u}px Geist, sans-serif`;
  ctx.fillText(o.date, w / 2, 126 * u);
  ctx.restore();

  // Marca de Sarrio abajo a la izquierda (en blanco)
  const pad = 40 * u;
  ctx.save();
  ctx.shadowColor = "rgba(0,0,0,0.45)";
  ctx.shadowBlur = 10 * u;
  if (o.mark) ctx.drawImage(o.mark, pad, h - pad - 62 * u, 54 * u, 62 * u);
  if (o.wordmark) {
    const wh = 34 * u;
    const ww = (o.wordmark.width / o.wordmark.height) * wh;
    ctx.filter = "brightness(0) invert(1)";
    ctx.drawImage(o.wordmark, pad + 64 * u, h - pad - 46 * u, ww, wh);
    ctx.filter = "none";
  }
  ctx.restore();

  // Atribución obligatoria de los mapas, abajo a la derecha
  ctx.save();
  ctx.textAlign = "right";
  ctx.fillStyle = "rgba(255,255,255,0.85)";
  ctx.shadowColor = "rgba(0,0,0,0.6)";
  ctx.shadowBlur = 4 * u;
  ctx.font = `500 ${15 * u}px Geist, sans-serif`;
  const credit = `© Mapbox © OpenStreetMap${o.satellite ? " © Maxar" : ""}`;
  ctx.fillText(credit, w - pad, h - pad);
  if (o.mapboxLogo) {
    const lh = 26 * u;
    const lw = (o.mapboxLogo.width / Math.max(1, o.mapboxLogo.height)) * lh;
    ctx.drawImage(o.mapboxLogo, w - pad - lw, h - pad - 22 * u - lh, lw, lh);
  }
  ctx.restore();
  return canvas;
}

/** El montañero como en el mapa (`replay-hiker`): halo naranja y punto blanco con borde, sobre el relieve. */
function drawHiker(ctx: CanvasRenderingContext2D, p: { x: number; y: number }, scale: number) {
  const x = p.x * scale, y = p.y * scale;
  if (!Number.isFinite(x) || !Number.isFinite(y)) return;
  ctx.save();
  ctx.beginPath();
  ctx.arc(x, y, 14 * scale, 0, Math.PI * 2);
  ctx.fillStyle = "rgba(230,106,41,0.25)";
  ctx.fill();
  ctx.beginPath();
  ctx.arc(x, y, 7 * scale, 0, Math.PI * 2);
  ctx.fillStyle = "#ffffff";
  ctx.fill();
  ctx.lineWidth = 3 * scale;
  ctx.strokeStyle = ACCENT;
  ctx.stroke();
  ctx.restore();
}

/** Las cifras grandes (km, altitud y desnivel), en una franja que se redibuja solo si cambian. */
function figuresLayer(w: number, h: number) {
  const u = Math.min(w, h) / 1080;
  const band = Math.ceil(280 * u);
  const canvas = document.createElement("canvas");
  canvas.width = w;
  canvas.height = band;
  const c = canvas.getContext("2d")!;
  let last = "";
  return {
    draw(ctx: CanvasRenderingContext2D, stats: ReturnType<typeof replayStats>) {
      const key = `${stats.km}|${stats.ele}|${stats.gain}`;
      if (key !== last) {
        last = key;
        c.clearRect(0, 0, w, band);
        c.save();
        c.textAlign = "center";
        c.shadowColor = "rgba(0,0,0,0.5)";
        c.shadowBlur = 8 * u;
        c.shadowOffsetY = 2 * u;
        const items = [{ v: stats.km, l: "KM" }, ...(stats.ele ? [{ v: stats.ele, l: "ALTITUD" }] : []), ...(stats.gain ? [{ v: stats.gain, l: "DESNIVEL" }] : [])];
        const gap = 260 * u;
        items.forEach((it, i) => {
          const x = w / 2 + (i - (items.length - 1) / 2) * gap;
          c.fillStyle = "#ffffff";
          c.font = `700 ${64 * u}px Geist, sans-serif`;
          c.fillText(it.v, x, 222 * u);
          c.fillStyle = "rgba(255,255,255,0.75)";
          c.font = `600 ${18 * u}px Geist, sans-serif`;
          c.fillText(it.l, x, 252 * u);
        });
        c.restore();
      }
      ctx.drawImage(canvas, 0, 0);
    },
  };
}

/** El título entero: de 30 a 20 px y, si aun así no cabe, partido en dos líneas. Deja puesta la fuente. */
function fitTitle(ctx: CanvasRenderingContext2D, text: string, max: number, u: number): { text: string[]; size: number } {
  for (let size = 30; size >= 20; size -= 2) {
    ctx.font = `600 ${size * u}px Geist, sans-serif`;
    if (ctx.measureText(text).width <= max) return { text: [text], size };
  }
  const words = text.split(" ");
  let best = { a: text, b: "" };
  for (let i = 1; i < words.length; i++) {
    const a = words.slice(0, i).join(" "), b = words.slice(i).join(" ");
    if (Math.max(ctx.measureText(a).width, ctx.measureText(b).width) < Math.max(ctx.measureText(best.a).width, ctx.measureText(best.b).width || 0) || !best.b)
      best = { a, b };
  }
  return { text: best.b ? [best.a, best.b] : [best.a], size: 20 };
}

const abortError = () => new DOMException("Cancelado", "AbortError");
