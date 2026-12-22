import { bearing, type GeoPoint, type ReplayPlan } from "./plan";

/**
 * Tiempos y cámaras del vuelo (port de `ReplayDirector.swift`, mismos tiempos que el replay de
 * KM2): vista lejana → vuelo hasta el inicio → seguir al montañero (más despacio en las cumbres y
 * parado un momento en la más alta) → toda la ruta → giro lento.
 */
export interface ReplayCamera {
  center: GeoPoint;
  /** Metros desde el centro. */
  distance: number;
  pitch: number;
  /** Grados, sin normalizar (los giros se interpolan por el lado corto). */
  heading: number;
}

/** Grados con signo para girar de `from` a `to` por el lado corto (-180…180). */
export function shortestTurn(from: number, to: number): number {
  let d = (to - from) % 360;
  if (d > 180) d -= 360;
  if (d < -180) d += 360;
  return d;
}

/** De `a` a `b`: posición suavizada, distancia en escala logarítmica y la inclinación más tarde. */
export function interpolateCamera(a: ReplayCamera, b: ReplayCamera, t: number): ReplayCamera {
  const u = Math.min(1, Math.max(0, t));
  const eased = u * u * u * (u * (u * 6 - 15) + 10);
  const pt = Math.min(1, Math.max(0, (u - 0.35) / 0.65));
  const pitchEased = pt * pt * (3 - 2 * pt);
  const la = Math.log(Math.max(1, a.distance)), lb = Math.log(Math.max(1, b.distance));
  return {
    center: { lat: a.center.lat + (b.center.lat - a.center.lat) * eased, lon: a.center.lon + (b.center.lon - a.center.lon) * eased },
    distance: Math.exp(la + (lb - la) * eased),
    pitch: a.pitch + (b.pitch - a.pitch) * pitchEased,
    heading: a.heading + shortestTurn(a.heading, b.heading) * eased,
  };
}

const SUMMIT_SLOWDOWN = 2;
const TOP_SUMMIT_SLOWDOWN = 5;
export const TOP_SUMMIT_DWELL = 1.8;

function elevationAt(plan: ReplayPlan, d: number): number {
  let low = 0, high = plan.cumulative.length - 1;
  while (high - low > 1) {
    const mid = (low + high) >> 1;
    if (plan.cumulative[mid]! <= d) low = mid;
    else high = mid;
  }
  return plan.elevations[low] ?? plan.elevations[high] ?? -Infinity;
}

function topSummit(plan: ReplayPlan): number | null {
  if (!plan.summitDistances.length) return null;
  return plan.summitDistances.reduce((best, d) => (elevationAt(plan, d) > elevationAt(plan, best) ? d : best));
}

export class ReplayTimeline {
  readonly introHold = 0.8;
  readonly flyIn = 4.2;
  readonly startHold = 0.8;
  readonly orbit = 14;
  readonly maxRun: number;
  private readonly warpDistances: number[] = [];
  private readonly warpWeights: number[] = [0];

  constructor(
    readonly plan: ReplayPlan,
    /** 0,6 rápido, 1 normal, 1,5 lento. */
    readonly speed = 1,
    maxRun = 32,
    readonly finish = 3.4,
  ) {
    this.maxRun = Math.max(14, maxRun);
    // Densidad de tiempo: 1 en general, más alrededor de cada cumbre (campana de ±σ)
    const sigma = Math.max(60, plan.length * 0.012);
    const top = topSummit(plan);
    const samples = 400;
    for (let k = 0; k <= samples; k++) {
      const d = (plan.length * k) / samples;
      this.warpDistances.push(d);
      if (k > 0) {
        const mid = (d + this.warpDistances[k - 1]!) / 2;
        const bump = plan.summitDistances.reduce((s, x) => s + Math.exp(-((mid - x) ** 2) / (2 * sigma * sigma)), 0);
        let density = 1 + SUMMIT_SLOWDOWN * Math.min(1, bump);
        if (top != null) density += (TOP_SUMMIT_SLOWDOWN - SUMMIT_SLOWDOWN) * Math.exp(-((mid - top) ** 2) / (2 * sigma * sigma));
        this.warpWeights.push(this.warpWeights[k - 1]! + density * (d - this.warpDistances[k - 1]!));
      }
    }
    // La parada en la cima más alta: un tramo de «tiempo» en el que casi no se avanza
    const base = this.warpWeights.at(-1)!;
    if (top != null && base > 0) {
      const run = Math.min(Math.max(14, maxRun), Math.max(14, 10 + (plan.length / 1000) * 1.6)) * Math.min(2, Math.max(0.4, speed));
      const f = Math.min(0.25, TOP_SUMMIT_DWELL / run);
      const dwell = (base * f) / (1 - f);
      const k = Math.min(samples, Math.max(1, Math.ceil((top / Math.max(1, plan.length)) * samples)));
      for (let j = k; j <= samples; j++) this.warpWeights[j] = this.warpWeights[j]! + dwell;
    }
  }

  get topSummitDistance(): number | null {
    return topSummit(this.plan);
  }

  /** Las rutas largas duran más: 14 s una corta, hasta `maxRun`. */
  get run(): number {
    return Math.min(this.maxRun, Math.max(14, 10 + (this.plan.length / 1000) * 1.6)) * Math.min(2, Math.max(0.4, this.speed));
  }
  get runStart(): number {
    return this.introHold + this.flyIn + this.startHold;
  }
  get runEnd(): number {
    return this.runStart + this.run;
  }
  get total(): number {
    return this.runEnd + this.finish;
  }

  /** Metros recorridos tras `time` s de marcha: arranque y parada suaves y frenada en las cumbres. */
  distanceAtRunTime(time: number): number {
    const u = Math.min(1, Math.max(0, time / this.run));
    const ramp = 0.16;
    const top = 1 / (1 - ramp);
    let eased: number;
    if (u < ramp) eased = ((0.5 * top) / ramp) * u * u;
    else if (u > 1 - ramp) eased = 1 - ((0.5 * top) / ramp) * (1 - u) * (1 - u);
    else eased = top * (u - ramp / 2);
    return this.warp(Math.min(1, Math.max(0, eased)));
  }

  private warp(fraction: number): number {
    const total = this.warpWeights.at(-1)!;
    if (!(total > 0)) return this.plan.length * fraction;
    const target = fraction * total;
    let low = 0, high = this.warpWeights.length - 1;
    while (high - low > 1) {
      const mid = (low + high) >> 1;
      if (this.warpWeights[mid]! <= target) low = mid;
      else high = mid;
    }
    const span = this.warpWeights[high]! - this.warpWeights[low]!;
    const f = span > 0 ? (target - this.warpWeights[low]!) / span : 0;
    return this.warpDistances[low]! + (this.warpDistances[high]! - this.warpDistances[low]!) * f;
  }

  /** Metros recorridos a los `elapsed` s del vuelo. */
  distanceAtElapsed(elapsed: number): number {
    if (elapsed <= this.runStart) return 0;
    if (elapsed >= this.runEnd) return this.plan.length;
    return this.distanceAtRunTime(elapsed - this.runStart);
  }

  get cameraEasing(): number {
    return Math.min(0.2, Math.max(0.1, 120 / Math.max(1, this.plan.length / this.run)));
  }
  get followDistance(): number {
    return Math.min(3600, Math.max(1400, this.plan.length * 0.16));
  }
  followCamera(d: number, heading: number): ReplayCamera {
    return { center: this.plan.cameraCoordinate(d), distance: this.followDistance, pitch: 58, heading };
  }
  private get revealDistance(): number {
    return Math.max(1600, this.plan.extent * 3.1);
  }
  get overviewCamera(): ReplayCamera {
    return { center: this.plan.center, distance: Math.max(this.revealDistance * 6, 15_000), pitch: 0, heading: 0 };
  }
  revealCamera(heading: number): ReplayCamera {
    return { center: this.plan.center, distance: this.revealDistance, pitch: 52, heading };
  }
}

export interface ReplayFrame {
  camera: ReplayCamera;
  run: number;
  hiker: GeoPoint;
  trail: number;
  summitsReached: number;
  showsHiker: boolean;
  isRevealed: boolean;
  isFinished: boolean;
  isOver: boolean;
}

function limit(center: GeoPoint, maxMeters: number, hiker: GeoPoint): GeoPoint {
  const kx = Math.cos((hiker.lat * Math.PI) / 180) * 111_320, ky = 110_574;
  const dx = (center.lon - hiker.lon) * kx, dy = (center.lat - hiker.lat) * ky;
  const offset = Math.hypot(dx, dy);
  if (offset <= maxMeters || offset <= 0) return center;
  const f = maxMeters / offset;
  return { lat: hiker.lat + (center.lat - hiker.lat) * f, lon: hiker.lon + (center.lon - hiker.lon) * f };
}

/**
 * El vuelo fotograma a fotograma para cualquier reloj (el de la pantalla o uno fijo para el
 * vídeo), con el estado suavizado de la cámara. Mismo algoritmo que la app y KM2.
 */
export class ReplayDirector {
  private heading: number;
  private finishHeading: number;
  private stage: GeoPoint;
  private cameraCenter: GeoPoint;
  private lastFollow: ReplayCamera | null = null;

  constructor(readonly timeline: ReplayTimeline) {
    this.heading = timeline.plan.cameraBearing(0);
    this.finishHeading = this.heading;
    this.cameraCenter = timeline.plan.cameraCoordinate(0);
    this.stage = this.cameraCenter;
  }

  /** Cuándo deja de moverse todo: tras el giro lento. */
  get end(): number {
    return this.timeline.total + this.timeline.orbit;
  }

  frame(elapsed: number, dt: number): ReplayFrame {
    const tl = this.timeline;
    const plan = tl.plan;
    const run = tl.distanceAtElapsed(elapsed);
    const hiker = plan.coordinate(run);
    // Rumbo suavizado (constante de 1,4 s, como mucho 24°/s)
    if (elapsed > tl.introHold + tl.flyIn * 0.5 && elapsed < tl.runEnd) {
      let turn = shortestTurn(this.heading, plan.cameraBearing(run)) * (1 - Math.exp(-dt / 1.4));
      const maxTurn = 24 * dt;
      turn = Math.min(maxTurn, Math.max(-maxTurn, turn));
      this.heading += turn;
      this.finishHeading = this.heading;
    }
    // Centro en dos etapas, por delante del montañero y sin dejarle salir del encuadre
    if (elapsed >= tl.runStart && elapsed < tl.runEnd) {
      const easing = tl.cameraEasing;
      const target = plan.cameraCoordinate(tl.distanceAtElapsed(elapsed + 2 * easing));
      const k = 1 - Math.exp(-dt / easing);
      this.stage = { lat: this.stage.lat + (target.lat - this.stage.lat) * k, lon: this.stage.lon + (target.lon - this.stage.lon) * k };
      this.cameraCenter = {
        lat: this.cameraCenter.lat + (this.stage.lat - this.cameraCenter.lat) * k,
        lon: this.cameraCenter.lon + (this.stage.lon - this.cameraCenter.lon) * k,
      };
      this.cameraCenter = limit(this.cameraCenter, tl.followDistance * 0.12, hiker);
    }

    let camera: ReplayCamera;
    if (elapsed < tl.introHold) camera = tl.overviewCamera;
    else if (elapsed < tl.introHold + tl.flyIn) {
      camera = interpolateCamera(tl.overviewCamera, tl.followCamera(0, this.heading), (elapsed - tl.introHold) / tl.flyIn);
    } else if (elapsed < tl.runStart) camera = tl.followCamera(0, this.heading);
    else if (elapsed < tl.runEnd) {
      camera = { ...tl.followCamera(run, this.heading), center: this.cameraCenter };
      this.lastFollow = camera;
    } else if (elapsed < tl.total) {
      const from = this.lastFollow ?? tl.followCamera(plan.length, this.finishHeading);
      camera = interpolateCamera(from, tl.revealCamera(this.finishHeading + 20), (elapsed - tl.runEnd) / tl.finish);
    } else {
      // Giro lento alrededor de la ruta: de parado a 5°/s en 3 s
      const t = Math.min(elapsed, this.end) - tl.total;
      const turned = t < 3 ? (5 * t * t) / 6 : 5 * (t - 1.5);
      camera = tl.revealCamera(this.finishHeading + 20 + turned);
    }
    const revealed = elapsed >= tl.runEnd;
    return {
      camera,
      run,
      hiker,
      trail: revealed ? plan.length : run,
      summitsReached: plan.summitDistances.filter((d) => d <= run + 1).length,
      showsHiker: run > 0 && run < plan.length,
      isRevealed: revealed,
      isFinished: elapsed >= tl.total,
      isOver: elapsed >= this.end,
    };
  }

  /**
   * Las cámaras por las que pasa el vuelo, para cargar el mapa antes: una cada medio nivel de zoom,
   * cada 15° de inclinación, cada 20° de giro y, en marcha, cada cuarto de la distancia de la
   * cámara (como mucho ~60), más la última.
   */
  static preloadCameras(timeline: ReplayTimeline, until?: number): ReplayCamera[] {
    const director = new ReplayDirector(timeline);
    const end = Math.min(director.end, until ?? director.end);
    const spacing = Math.max(timeline.followDistance * 0.25, timeline.plan.length / 60);
    const halfZoom = Math.log(1.4);
    const step = 1 / 30;
    const cameras: ReplayCamera[] = [];
    let taken: ReplayCamera | null = null;
    let takenRun = 0;
    let current: ReplayCamera | null = null;
    let previous = 0;
    for (let elapsed = 0; elapsed <= end; elapsed += step) {
      const frame = director.frame(elapsed, elapsed - previous);
      previous = elapsed;
      const c = frame.camera;
      current = c;
      let take = true;
      if (taken) {
        const zoomed = Math.abs(Math.log(Math.max(1, c.distance) / Math.max(1, taken.distance))) >= halfZoom;
        const tilted = Math.abs(c.pitch - taken.pitch) >= 15;
        const turned = Math.abs(shortestTurn(taken.heading, c.heading)) >= 20;
        const walked = elapsed > timeline.runStart && elapsed < timeline.runEnd && frame.run - takenRun >= spacing;
        take = zoomed || tilted || turned || walked;
      }
      if (take) {
        cameras.push(c);
        taken = c;
        takenRun = frame.run;
      }
    }
    if (current) cameras.push(current);
    return cameras;
  }

  /**
   * La cámara del vuelo cada `every` segundos (y al final), con su instante: para cargar por delante
   * lo que va a salir (el vídeo y el vuelo en pantalla). Es el mismo director, a 30 fps.
   */
  static cameraSchedule(timeline: ReplayTimeline, o: { from?: number; until?: number; every?: number } = {}): { t: number; camera: ReplayCamera }[] {
    const director = new ReplayDirector(timeline);
    const end = Math.min(director.end, o.until ?? director.end);
    const from = o.from ?? 0;
    const every = o.every ?? 0.2;
    const step = 1 / 30;
    const out: { t: number; camera: ReplayCamera }[] = [];
    let next = from;
    let previous = 0;
    let last: { t: number; camera: ReplayCamera } | null = null;
    for (let elapsed = 0; elapsed <= end + 1e-9; elapsed += step) {
      const frame = director.frame(elapsed, elapsed - previous);
      previous = elapsed;
      last = { t: elapsed, camera: frame.camera };
      if (elapsed + 1e-9 >= next) {
        out.push(last);
        next += every;
      }
    }
    if (last && out.at(-1) !== last) out.push(last);
    return out;
  }

  static startCameras(timeline: ReplayTimeline): ReplayCamera[] {
    return [...ReplayDirector.preloadCameras(timeline, timeline.runStart + 5), timeline.overviewCamera];
  }
}

export { bearing };
