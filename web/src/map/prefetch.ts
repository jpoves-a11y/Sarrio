import type { Ascent, PeakRef } from "../api/types";
import { geohash } from "../kit/geo";
import { ReplayDirector, ReplayTimeline } from "../kit/replay/director";
import { ReplayPlan } from "../kit/replay/plan";
import type { TrackPoint } from "../kit/types";
import { flightCamera } from "./camera";
import { applyMountainLook, mapboxgl, mapboxToken, tuneMapbox } from "./mapbox";
import { mapLook, STYLE_URLS } from "./mapLook";
import { preloadViews } from "./preload";

/**
 * Precarga por adelantado, en segundo plano, con un mapa oculto (uno por sesión, como mucho):
 * - las zonas de tus picos al entrar en la web (la vista de la ficha de cada pico y la portada de tu
 *   cima más alta), las más recientes y las más subidas primero, hasta 15 por sesión (unas 100 teselas cada una);
 * - el vuelo de la salida o la ruta que tienes abierta, a los 3 s (la app espera 4 s).
 *
 * Solo pide las teselas con la precarga de Mapbox: se quedan en la caché del navegador y en la de
 * Mapbox lo que permiten sus cabeceras (12 h). Se pausa mientras ves un vuelo o creas un vídeo, y no
 * hace nada con el ahorro de datos activado.
 */

/** Las cámaras del trabajo, calculadas con el mapa oculto ya del tamaño pedido. */
type CameraBuilder = (map: mapboxgl.Map) => mapboxgl.CameraOptions[];

interface Job {
  key: string;
  priority: number;
  width: number;
  height: number;
  places: boolean;
  exaggeration: number;
  cameras: CameraBuilder;
  done?: () => void;
}

const queue: Job[] = [];
let running: Job | null = null;
let paused = false;
let hidden: { map: mapboxgl.Map; holder: HTMLDivElement; style: string } | null = null;
let idleTimer: ReturnType<typeof setTimeout> | null = null;

const saveData = () => (navigator as Navigator & { connection?: { saveData?: boolean } }).connection?.saveData === true;

/** Mientras se ve un vuelo o se crea un vídeo, nada en segundo plano (la red y el mapa, para eso). */
export function setPrefetchPaused(on: boolean) {
  paused = on;
  if (!on) void pump();
}

/** Encola un trabajo (si ya está, se queda el de más prioridad). */
function enqueue(job: Job) {
  if (saveData()) return;
  if (running?.key === job.key) return;
  const i = queue.findIndex((j) => j.key === job.key);
  if (i >= 0) {
    if (queue[i]!.priority >= job.priority) return;
    queue.splice(i, 1);
  }
  queue.push(job);
  queue.sort((a, b) => b.priority - a.priority);
  void pump();
}

export function cancelPrefetch(key: string) {
  const i = queue.findIndex((j) => j.key === key);
  if (i >= 0) queue.splice(i, 1);
}

async function pump() {
  if (running || paused || !queue.length) return;
  const job = queue.shift()!;
  running = job;
  if (idleTimer) clearTimeout(idleTimer);
  try {
    const map = await hiddenMap(job);
    if (map && !paused) {
      await preloadViews(map, job.cameras(map), { isCancelled: () => paused, chunk: 10, concurrency: 2 });
      if (!paused) job.done?.();
    } else if (paused) {
      // Se retoma al quitar la pausa
      queue.unshift(job);
    }
  } catch {
    // Sin red o sin mapa: no pasa nada, se cargará al abrirlo
  } finally {
    running = null;
    if (queue.length && !paused) void pump();
    else idleTimer = setTimeout(releaseHidden, 15_000);
  }
}

/** El mapa oculto, del tamaño y el aspecto del trabajo (se reaprovecha entre trabajos). */
async function hiddenMap(job: Job): Promise<mapboxgl.Map | null> {
  const token = await mapboxToken();
  if (!token) return null;
  mapboxgl.accessToken = token;
  const look = mapLook.get();
  const style = STYLE_URLS[look.kind];
  if (hidden && hidden.style !== style) releaseHidden();
  if (!hidden) {
    const holder = document.createElement("div");
    holder.setAttribute("aria-hidden", "true");
    holder.style.cssText = `position:fixed;left:-20000px;top:0;width:${job.width}px;height:${job.height}px;pointer-events:none;visibility:hidden;`;
    document.body.appendChild(holder);
    const map = new mapboxgl.Map({ container: holder, style, interactive: false, attributionControl: false, fadeDuration: 0, center: [0, 0], zoom: 2 });
    tuneMapbox(map);
    hidden = { map, holder, style };
    await new Promise<void>((resolve, reject) => {
      map.once("style.load", () => resolve());
      map.once("error", (e) => reject(e.error));
    });
  }
  const { map, holder } = hidden;
  holder.style.width = `${job.width}px`;
  holder.style.height = `${job.height}px`;
  map.resize();
  applyMountainLook(map, { look, places: job.places, exaggeration: job.exaggeration });
  return map;
}

function releaseHidden() {
  if (!hidden || running) return;
  hidden.map.remove();
  hidden.holder.remove();
  hidden = null;
}

// ---------------------------------------------------------------------------
// Zonas de tus picos
// ---------------------------------------------------------------------------

const ZONES_KEY = "sarrio.prefetch.zones";
const ZONE_FRESH = 12 * 3_600_000;
const MAX_ZONES = 15;
let zonesStarted = false;

function zoneDates(): Record<string, number> {
  try {
    return JSON.parse(localStorage.getItem(ZONES_KEY) ?? "{}") as Record<string, number>;
  } catch {
    return {};
  }
}

function markZone(zone: string) {
  const dates = zoneDates();
  dates[zone] = Date.now();
  // Solo las recientes
  for (const [k, v] of Object.entries(dates)) if (Date.now() - v > ZONE_FRESH) delete dates[k];
  localStorage.setItem(ZONES_KEY, JSON.stringify(dates));
}

/**
 * Las zonas de tus picos (unos 5 km: geohash de 5), las más recientes y las más subidas primero. De
 * cada una, la vista de la ficha del pico más alto; de tu cima más alta, también la portada de
 * Cumbres, que gira (6 rumbos).
 */
export function prefetchPeakZones(ascents: Ascent[]) {
  if (zonesStarted || !ascents.length) return;
  zonesStarted = true;
  const zones = new Map<string, { peak: PeakRef; last: number; count: number }>();
  for (const a of ascents) {
    const key = geohash(a.peak.lat, a.peak.lon, 5);
    const z = zones.get(key);
    if (!z) zones.set(key, { peak: a.peak, last: a.summitedAt, count: 1 });
    else {
      z.count++;
      z.last = Math.max(z.last, a.summitedAt);
      if ((a.peak.ele ?? 0) > (z.peak.ele ?? 0)) z.peak = a.peak;
    }
  }
  const highest = ascents.reduce<PeakRef | null>((m, a) => ((a.peak.ele ?? -1) > (m?.ele ?? -1) ? a.peak : m), null);
  const fresh = zoneDates();
  const ordered = [...zones.entries()]
    .filter(([key]) => !(fresh[key] && Date.now() - fresh[key]! < ZONE_FRESH))
    .sort((a, b) => b[1].last - a[1].last || b[1].count - a[1].count)
    .slice(0, MAX_ZONES);
  // Lo que ocupa un mapa grande de una página (el contenido mide como mucho 1.120 px)
  const width = Math.min(1088, Math.max(600, window.innerWidth - 300));
  ordered.forEach(([key, z], i) => {
    const isHighest = highest?.id === z.peak.id;
    enqueue({
      key: `zone:${key}`,
      priority: 10 - i * 0.1,
      width,
      height: 480,
      places: true,
      exaggeration: 1.3,
      cameras: () => [
        // La ficha del pico
        { center: [z.peak.lon, z.peak.lat], zoom: 13.4, pitch: 64, bearing: -25 },
        // La portada de Cumbres, que gira
        ...(isHighest ? [0, 60, 120, 180, 240, 300].map((b) => ({ center: [z.peak.lon, z.peak.lat] as [number, number], zoom: 13.2, pitch: 66, bearing: -30 + b })) : []),
      ],
      done: () => markZone(key),
    });
  });
}

// ---------------------------------------------------------------------------
// El vuelo de la salida abierta
// ---------------------------------------------------------------------------

/** Las vistas del vuelo de esa ruta (cada 0,5 s), a pantalla completa como lo ve el vuelo. */
export function prefetchFlight(key: string, track: TrackPoint[], peaks: PeakRef[]) {
  const plan = ReplayPlan.create(
    track,
    peaks.map((p) => ({ lat: p.lat, lon: p.lon })),
  );
  if (!plan) return;
  const timeline = new ReplayTimeline(plan, 1);
  enqueue({
    key: `flight:${key}`,
    priority: 100,
    width: window.innerWidth,
    height: window.innerHeight,
    places: false,
    exaggeration: 1.4,
    cameras: (map) => {
      const height = map.getContainer().clientHeight || window.innerHeight;
      return ReplayDirector.cameraSchedule(timeline, { every: 0.5 }).map(({ camera }) => flightCamera(height, camera));
    },
  });
}

/** Cuando el navegador esté libre (o a los `ms`, como mucho). */
export function whenIdle(fn: () => void, ms = 4000) {
  const ric = (window as Window & { requestIdleCallback?: (cb: () => void, o?: { timeout: number }) => number }).requestIdleCallback;
  if (ric) ric(fn, { timeout: ms });
  else setTimeout(fn, ms);
}
