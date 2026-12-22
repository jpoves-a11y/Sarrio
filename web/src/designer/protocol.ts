import type { GeoPoint, TrailPlace } from "../kit/trails/data";
import type { RouteDesign, Waypoint } from "../kit/trails/design";
import type { RouteAnalysis } from "../kit/trails/analysis";
import type { Alternative, NearbyPeak, NearbyRoute, PeakLike, Start } from "../kit/trails/suggestions";
import type { RouteProfile, LegFailure } from "../kit/trails/router";
import type { RouteStats } from "../kit/trails/labels";
import type { TrailProgress } from "./sources";

/** Lo que se está haciendo al cargar una zona, para la tarjeta de progreso. */
export type LoadingPhase =
  | { phase: "starting" }
  | { phase: "trails"; progress: TrailProgress }
  | { phase: "relief"; done: number; total: number }
  | { phase: "network" };

export type OverlayLayer = "marked" | "path" | "track" | "lane" | "restricted";

/** Lo que se dibuja de la red de senderos de la zona, por capas (`[lon, lat]`). */
export interface Overlay {
  lines: Record<OverlayLayer, [number, number][][]>;
  places: TrailPlace[];
  bounds: Bounds;
}

export interface Bounds {
  south: number;
  west: number;
  north: number;
  east: number;
}

/** El resultado de calcular un diseño: la ruta, su análisis y las ideas para mejorarla. */
export interface DesignResult {
  points: GeoPoint[];
  waypointIndices: number[];
  returnStart: number | null;
  issues: { leg: number; failure: LegFailure }[];
  analysis: RouteAnalysis;
  stats: RouteStats;
  alternatives: Alternative[];
  nearbyPeaks: NearbyPeak[];
}

/** Una ruta sugerida hasta el destino, con su tiempo, desnivel, dificultad y rutas señalizadas. */
export interface ApproachOption {
  id: string;
  place: TrailPlace;
  design: RouteDesign;
  outbound: GeoPoint[];
  duration: number;
  distance: number;
  gain: number;
  /** Lo más difícil (SAC), si se sabe. */
  hardest: number | null;
  marked: string[];
  track: { lat: number; lon: number; ele?: number }[];
}

export interface Requests {
  /** Descarga la zona si los puntos se salen de la que hay (`margin` en metros). */
  ensure: (points: GeoPoint[], margin: number) => Overlay | null;
  covers: (points: GeoPoint[], margin: number) => boolean;
  prefetch: (points: GeoPoint[], margin: number) => void;
  compute: (design: RouteDesign, peaks: PeakLike[]) => DesignResult | null;
  approaches: (destination: Waypoint, profile: RouteProfile) => ApproachOption[];
  starts: (target: GeoPoint, profile: RouteProfile) => Start[];
  markedRoutes: (point: GeoPoint) => NearbyRoute[];
  elevation: (point: GeoPoint) => number | null;
}

export type RequestType = keyof Requests;

export type ToWorker = { id: number; type: RequestType; args: unknown[] };
export type FromWorker =
  | { id: number; ok: true; result: unknown }
  | { id: number; ok: false; error: string }
  | { id: -1; progress: LoadingPhase };
