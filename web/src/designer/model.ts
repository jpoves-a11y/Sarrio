import { api } from "../api/api";
import type { PlannedRoute, PeakRef } from "../api/types";
import { sharedPeakStore } from "../import/peakStore";
import { distance } from "../kit/geo";
import { detectSummits } from "../kit/peakDetector";
import { plannedRouteBody } from "../kit/routeEstimate";
import type { GeoPoint, TrailPlace } from "../kit/trails/data";
import { isStart, placeTitle } from "../kit/trails/data";
import { emptyDesign, following, readWaypoints, waypoint, type Ending, type RouteDesign, type Waypoint, type WaypointKind } from "../kit/trails/design";
import { labelPoints, type Alternative, type NearbyPeak, type NearbyRoute, type Start } from "../kit/trails/suggestions";
import { defaultProfile, type RouteProfile } from "../kit/trails/router";
import type { SportType } from "../kit/types";
import { adoptPrefetcher, DesignerClient, releaseEngine } from "./client";
import type { ApproachOption, DesignResult, LoadingPhase, Overlay } from "./protocol";

/**
 * El estado del diseñador (como `RouteDesignerModel` en la app): empieza por el destino (destino →
 * rutas sugeridas → salida a mano → editor), con deshacer y recálculo a los 120 ms.
 */

export type Stage = "destination" | "suggestions" | "manual" | "editing";
export type ManualStep = "start" | "end";
export type ColorMode = "slope" | "surface" | "kind";
export type Status = { kind: "idle" } | { kind: "loading"; phase: LoadingPhase } | { kind: "failed"; message: string };

const same = (a: RouteDesign, b: RouteDesign) => JSON.stringify(a) === JSON.stringify(b);
const dist = (a: GeoPoint, b: GeoPoint) => distance(a.lat, a.lon, b.lat, b.lon);

let models = 0;

export class DesignerModel {
  readonly id = ++models;
  // El motor de la precarga de senderos, si la había (lo que está bajando sirve)
  private engine = adoptPrefetcher() ?? new DesignerClient();
  private listeners = new Set<() => void>();
  version = 0;

  stage: Stage = "destination";
  manualStep: ManualStep = "start";
  design: RouteDesign = emptyDesign();
  destination: Waypoint | null = null;
  status: Status = { kind: "idle" };
  overlay: Overlay | null = null;
  result: DesignResult | null = null;
  computing = false;
  approaches: ApproachOption[] = [];
  approachLabels: GeoPoint[] = [];
  selectedApproach = 0;
  findingApproaches = false;
  colorMode: ColorMode = "slope";
  marking: ManualStep | null = null;
  mapPeaks: PeakRef[] = [];
  starts: Start[] = [];
  markedRoutes: NearbyRoute[] = [];
  selectedPlace: TrailPlace | null = null;
  /** La ruta que se está editando (`/disenar/:id`). */
  editing: PlannedRoute | null = null;
  /** Sube cada vez que hay que encuadrar la ruta. */
  fitToken = 0;

  private undoStack: RouteDesign[] = [];
  private redoStack: RouteDesign[] = [];
  private recomputeTimer: ReturnType<typeof setTimeout> | null = null;
  private loadedPeaksAround: GeoPoint | null = null;
  private startsTarget: GeoPoint | null = null;
  private lastLoopEnding: Ending = "sameWay";
  private disposed = false;

  constructor() {
    this.engine.onProgress = (phase) => {
      // Un aviso que llega tarde no vuelve a poner «cargando»
      if (this.status.kind !== "loading") return;
      this.status = { kind: "loading", phase };
      this.emit();
    };
  }

  subscribe = (fn: () => void) => {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  };
  private emit() {
    this.version++;
    for (const fn of this.listeners) fn();
  }

  dispose() {
    this.disposed = true;
    if (this.recomputeTimer) clearTimeout(this.recomputeTimer);
    releaseEngine(this.engine);
  }

  get canUndo() {
    return this.undoStack.length > 0;
  }
  get canRedo() {
    return this.redoStack.length > 0;
  }
  get isLoading() {
    return this.status.kind === "loading";
  }
  get hasStart() {
    const k = this.design.waypoints[0]?.kind;
    return k === "start" || k === "parking";
  }
  get analysis() {
    return this.result?.analysis ?? null;
  }
  get sameStartAndEnd() {
    return this.design.ending !== "none";
  }
  /** La salida elegida a mano. */
  get manualStart(): Waypoint | null {
    return this.hasStart ? this.design.waypoints[0]! : null;
  }
  /** Dónde se acaba (solo ida). */
  get manualEnd(): Waypoint | null {
    const w = this.design.waypoints;
    if (this.design.ending !== "none" || w.length < 2) return null;
    const last = w.at(-1)!;
    return last.id === this.destination?.id ? null : last;
  }
  /** Lista para editar: con salida y, si es solo ida, con final. */
  get manualReady() {
    return this.hasStart && (this.design.ending !== "none" || this.manualEnd != null) && this.analysis != null;
  }
  isMarking(step: ManualStep) {
    if (this.stage === "manual") return !this.sameStartAndEnd && this.manualStep === step;
    if (this.stage === "editing") return this.marking === step;
    return false;
  }

  // MARK: Arrancar

  /** Sin nada: elegir adónde. Con una cima (de la ficha o del Globo): directa a las rutas. Editando una ruta: al editor. */
  async start(o: { peak?: PeakRef | null; routeId?: string | null; center?: GeoPoint }) {
    if (o.routeId) {
      try {
        const { route } = await api.plannedRoute(o.routeId);
        const waypoints = readWaypoints(route.waypoints);
        this.editing = route;
        this.stage = "editing";
        const stats = route.stats;
        this.design = {
          waypoints,
          ending: (stats?.ending as Ending | undefined) ?? "otherWay",
          profile: { ...defaultProfile(), ...((stats?.profile as Partial<RouteProfile> | undefined) ?? {}) },
        };
        this.emit();
        if (waypoints[0]) await this.loadPeaks(waypoints[0]);
        await this.ensureArea(waypoints);
        await this.recompute();
        this.fitToken++;
        this.emit();
      } catch (e) {
        this.status = { kind: "failed", message: (e as Error).message };
        this.emit();
      }
      return;
    }
    if (o.peak) {
      await this.loadPeaks(o.peak);
      this.chooseDestination(summitWaypoint(o.peak));
      return;
    }
    if (o.center) await this.loadPeaks(o.center);
  }

  /** El mapa se ha parado: los picos de la zona y, si aún no hay ruta, sus senderos (para verlos antes de empezar). Muy alejado, nada. */
  async cameraIdle(point: GeoPoint, zoom: number) {
    if (zoom < 10.5) return;
    await this.loadPeaks(point);
    if (this.stage === "destination" && !this.isLoading && this.status.kind !== "failed") await this.ensureArea([point]);
  }

  /** Los picos de la zona para el mapa (los más altos, para no llenarlo). */
  async loadPeaks(point: GeoPoint) {
    if (this.loadedPeaksAround && dist(this.loadedPeaksAround, point) < 3_000) return;
    this.loadedPeaksAround = point;
    const d = 8_000 / 111_195;
    const k = Math.cos((point.lat * Math.PI) / 180);
    const peaks = await sharedPeakStore()
      .candidates([
        { lat: point.lat - d, lon: point.lon - d / k },
        { lat: point.lat + d, lon: point.lon + d / k },
      ])
      .catch(() => []);
    const chosen = new Set([...this.design.waypoints.flatMap((w) => (w.peakId != null ? [w.peakId] : [])), ...(this.destination?.peakId != null ? [this.destination.peakId] : [])]);
    const refs: PeakRef[] = peaks.map((p) => ({ id: p.id, name: p.name, nameEs: p.nameEs ?? null, ele: p.ele ?? null, lat: p.lat, lon: p.lon, range: p.range ?? null }));
    const top = refs.slice().sort((a, b) => (b.ele ?? 0) - (a.ele ?? 0)).slice(0, 60);
    const topIds = new Set(top.map((p) => p.id));
    // Sin perder las elegidas aunque no estén entre las más altas
    this.mapPeaks = [...top, ...refs.filter((p) => chosen.has(p.id) && !topIds.has(p.id))];
    this.emit();
  }

  // MARK: Toques

  /** Al empezar, el destino; eligiendo a mano, la salida o el final; editando, la salida si aún no hay o un punto al final. */
  tapMap(point: GeoPoint) {
    switch (this.stage) {
      case "destination":
        return this.chooseDestination(waypoint(point, "via"));
      case "suggestions":
        return;
      case "manual":
        return this.placeManually(waypoint(point, this.manualStep === "start" ? "start" : "via"), this.manualStep);
      case "editing":
        if (this.marking) return this.markInEditor(waypoint(point, this.marking === "start" ? "start" : "via"), this.marking);
        if (!this.hasStart) return this.setStart(point, null, "start");
        return this.apply((d) => d.waypoints.push(waypoint(point, "via")));
    }
  }

  /** Toca la ruta: un punto nuevo en medio, en la etapa que toca. */
  tapRoute(point: GeoPoint) {
    if (this.stage !== "editing" || !this.result) return this.tapMap(point);
    const at = this.insertionIndex(point, this.result);
    this.apply((d) => d.waypoints.splice(at, 0, waypoint(point, "via")));
  }

  /** Toca una cima: al empezar, el destino; editando, la añade donde menos alarga la ruta, o la quita si ya estaba. */
  tapPeak(peak: PeakRef) {
    const summit = summitWaypoint(peak);
    switch (this.stage) {
      case "destination":
      case "suggestions":
        if (this.destination?.peakId === peak.id) return;
        return this.chooseDestination(summit);
      case "manual":
        if (this.manualStep === "end") this.placeManually(summit, "end");
        return;
      case "editing":
        if (this.marking === "end") return this.markInEditor(summit, "end");
    }
    const index = this.design.waypoints.findIndex((w) => w.peakId === peak.id);
    if (index >= 0) return this.apply((d) => d.waypoints.splice(index, 1));
    const at = this.bestInsertion(summit);
    this.apply((d) => d.waypoints.splice(at, 0, summit));
  }

  /** Toca un sitio del mapa (aparcamiento, fuente, refugio…). */
  tapPlace(place: TrailPlace) {
    switch (this.stage) {
      case "destination":
        // Un refugio, una fuente o un mirador pueden ser el destino; un aparcamiento, no
        if (isStart(place.kind)) return;
        return this.chooseDestination(waypoint(place.point, "via", { name: placeTitle(place) }));
      case "suggestions":
        if (!isStart(place.kind)) return;
        this.chooseStartMyself();
        return this.placeManually(startWaypoint(place), "start");
      case "manual":
        return this.placeManually(this.manualStep === "start" ? startWaypoint(place) : waypoint(place.point, "via", { name: placeTitle(place) }), this.manualStep);
      case "editing":
        if (this.marking) return this.markInEditor(this.marking === "start" ? startWaypoint(place) : waypoint(place.point, "via", { name: placeTitle(place) }), this.marking);
        this.selectedPlace = place;
        this.emit();
    }
  }

  usePlace(place: TrailPlace) {
    this.selectedPlace = null;
    if (isStart(place.kind)) return this.setStart(place.point, placeTitle(place), place.kind === "parking" ? "parking" : "start");
    const w = waypoint(place.point, "via", { name: placeTitle(place) });
    const at = this.bestInsertion(w);
    this.apply((d) => d.waypoints.splice(at, 0, w));
  }

  closePlace() {
    this.selectedPlace = null;
    this.emit();
  }

  setStart(point: GeoPoint, name: string | null, kind: WaypointKind) {
    const w = waypoint(point, kind, { name });
    this.apply((d) => {
      const first = d.waypoints[0];
      if (first && (first.kind === "start" || first.kind === "parking")) d.waypoints[0] = w;
      else d.waypoints.unshift(w);
    });
  }

  useStart(start: Start) {
    this.setStart(start.place.point, placeTitle(start.place), start.place.kind === "parking" ? "parking" : "start");
  }

  move(id: string, point: GeoPoint) {
    if (this.stage !== "editing") return;
    const i = this.design.waypoints.findIndex((w) => w.id === id);
    if (i < 0) return;
    this.apply((d) => {
      const w = d.waypoints[i]!;
      w.lat = point.lat;
      w.lon = point.lon;
      // Un punto movido ya no es la cima ni el aparcamiento que era
      if (w.kind === "summit" || w.kind === "parking") {
        w.kind = i === 0 ? "start" : "via";
        w.peakId = null;
        w.ele = null;
        w.name = null;
      }
    });
  }

  remove(id: string) {
    this.apply((d) => (d.waypoints = d.waypoints.filter((w) => w.id !== id)));
  }

  toggleMode(id: string) {
    const i = this.design.waypoints.findIndex((w) => w.id === id);
    if (i < 0) return;
    this.apply((d) => (d.waypoints[i]!.mode = d.waypoints[i]!.mode === "trails" ? "straight" : "trails"));
  }

  setEnding(ending: Ending) {
    if (ending === this.design.ending) return;
    this.apply((d) => (d.ending = ending));
  }

  setProfile(change: (p: RouteProfile) => void) {
    const profile = { ...this.design.profile };
    change(profile);
    if (JSON.stringify(profile) === JSON.stringify(this.design.profile)) return;
    this.apply((d) => (d.profile = profile));
  }

  setColorMode(mode: ColorMode) {
    this.colorMode = mode;
    this.emit();
  }

  useNearbyPeak(n: NearbyPeak) {
    const p = n.peak as PeakRef;
    this.apply((d) => d.waypoints.splice(Math.min(n.insertAt, d.waypoints.length), 0, summitWaypoint(p)));
  }

  useAlternative(a: Alternative) {
    if (a.kind === "otherWayBack") this.setEnding("otherWay");
    else this.setProfile((p) => (p.avoidPrivate = true));
  }

  /** Seguir una ruta señalizada entera. */
  follow(n: NearbyRoute) {
    const profile = this.design.profile;
    this.apply((d) => Object.assign(d, following(n.line, n.route.ref ?? n.route.name, 1_500, profile)));
    this.fitToken++;
  }

  // MARK: Antes de editar

  /** Elige adónde ir y busca las rutas que llegan. */
  chooseDestination(w: Waypoint) {
    this.destination = w;
    this.stage = "suggestions";
    this.selectedPlace = null;
    this.setDesign({ ...emptyDesign(), profile: this.design.profile });
    this.fitToken++;
    void this.findApproaches(w);
  }

  /** Vuelve a elegir adónde ir. */
  changeDestination() {
    this.destination = null;
    this.approaches = [];
    this.approachLabels = [];
    this.findingApproaches = false;
    this.selectedPlace = null;
    this.stage = "destination";
    this.setDesign({ ...emptyDesign(), profile: this.design.profile });
  }

  private async findApproaches(target: Waypoint) {
    this.findingApproaches = true;
    this.approaches = [];
    this.approachLabels = [];
    this.emit();
    // Las salidas pueden estar lejos (Ordesa queda a 9 km del Monte Perdido): toda la zona alrededor
    // del destino y, si no sale ninguna, más grande
    let found: ApproachOption[] = [];
    for (const reach of [6_000, 11_000]) {
      await this.ensureArea([target], reach);
      if (this.destination !== target || this.disposed) return;
      if (this.status.kind === "failed") break;
      found = await this.engine.call("approaches", target, this.design.profile).catch(() => []);
      if (this.destination !== target) return;
      if (found.length) break;
    }
    this.approaches = found;
    this.approachLabels = labelPoints(
      found.map((a) => a.outbound),
      [target],
    );
    this.selectedApproach = 0;
    this.findingApproaches = false;
    if (this.stage === "suggestions" && found.length) this.fitToken++;
    this.emit();
  }

  selectApproach(i: number) {
    this.selectedApproach = i;
    this.emit();
  }

  /** Una ruta sugerida, al editor: su salida, el destino y vuelta por el mismo camino. */
  useApproach(i: number) {
    const a = this.approaches[i];
    if (!a) return;
    this.stage = "editing";
    this.setDesign({ ...a.design, profile: this.design.profile });
    this.fitToken++;
  }

  /** En vez de una sugerida, elegir uno la salida (y dónde acabar si es solo ida). */
  chooseStartMyself() {
    if (!this.destination) return;
    this.stage = "manual";
    this.manualStep = "start";
    this.setDesign({ waypoints: [this.destination], ending: "sameWay", profile: this.design.profile });
  }

  setSameStartAndEnd(on: boolean) {
    if (on === this.sameStartAndEnd) return;
    if (!on) this.lastLoopEnding = this.design.ending;
    if (this.stage === "manual") this.setManualEnding(on ? this.lastLoopEnding : "none");
    else if (this.stage === "editing") {
      this.setEnding(on ? this.lastLoopEnding : "none");
      this.marking = on ? null : "end";
      this.emit();
    }
  }

  /** Pide marcar la salida o la llegada con el próximo clic. */
  mark(step: ManualStep) {
    if (this.stage === "manual") this.manualStep = step;
    else if (this.stage === "editing") this.marking = this.marking === step ? null : step;
    this.emit();
  }

  /** Editando: la salida sustituye al primer punto; la llegada, al último si era un paso (si no, se añade). */
  private markInEditor(w: Waypoint, step: ManualStep) {
    this.marking = null;
    if (step === "start") return this.setStart(w, w.name, w.kind === "parking" ? "parking" : "start");
    this.apply((d) => {
      const last = d.waypoints.at(-1);
      if (d.waypoints.length >= 2 && last?.kind === "via") d.waypoints[d.waypoints.length - 1] = w;
      else d.waypoints.push(w);
      d.ending = "none";
    });
  }

  setManualEnding(ending: Ending) {
    if (this.stage !== "manual" || !this.destination) return;
    const start = this.manualStart, end = this.manualEnd;
    this.setDesign({ ...this.design, ending, waypoints: [start, this.destination, ending === "none" ? end : null].filter((w): w is Waypoint => !!w) });
    this.manualStep = ending === "none" && this.hasStart && this.manualEnd == null ? "end" : "start";
    this.emit();
  }

  /** Pone la salida o el final elegidos y pasa a lo siguiente que falte. */
  private placeManually(w: Waypoint, step: ManualStep) {
    if (!this.destination) return;
    let start = this.manualStart, end = this.manualEnd;
    if (step === "start") start = w;
    else end = w;
    this.setDesign({ ...this.design, waypoints: [start, this.destination, this.design.ending === "none" ? end : null].filter((x): x is Waypoint => !!x) });
    if (step === "start" && this.design.ending === "none" && !end) this.manualStep = "end";
    this.emit();
  }

  /** Con la salida (y el final) elegidos: al editor. */
  finishManual() {
    if (this.stage !== "manual" || !this.hasStart) return;
    this.stage = "editing";
    this.fitToken++;
    this.emit();
  }

  /** Un paso atrás: de la salida a mano a las sugeridas; de las sugeridas, a elegir adónde. */
  back() {
    if (this.stage === "manual") {
      this.stage = "suggestions";
      this.setDesign({ ...emptyDesign(), profile: this.design.profile });
      this.fitToken++;
    } else if (this.stage === "suggestions") this.changeDestination();
  }

  // MARK: Deshacer

  private setDesign(next: RouteDesign) {
    if (same(next, this.design)) return this.emit();
    this.design = next;
    this.undoStack = [];
    this.redoStack = [];
    this.afterChange();
  }

  undo() {
    const previous = this.undoStack.pop();
    if (!previous) return;
    this.redoStack.push(this.design);
    this.design = previous;
    this.afterChange();
  }

  redo() {
    const next = this.redoStack.pop();
    if (!next) return;
    this.undoStack.push(this.design);
    this.design = next;
    this.afterChange();
  }

  refit() {
    this.fitToken++;
    this.emit();
  }

  private apply(change: (d: RouteDesign) => void) {
    const next: RouteDesign = structuredClone(this.design);
    change(next);
    if (same(next, this.design)) return;
    this.undoStack.push(this.design);
    if (this.undoStack.length > 60) this.undoStack.shift();
    this.redoStack = [];
    this.design = next;
    this.afterChange();
  }

  private afterChange() {
    this.emit();
    if (this.recomputeTimer) clearTimeout(this.recomputeTimer);
    // Un respiro: si se sigue editando, se calcula solo lo último
    this.recomputeTimer = setTimeout(() => void this.recompute(), 120);
  }

  // MARK: Calcular

  private async recompute() {
    const current = this.design;
    const points = current.waypoints.map((w) => ({ lat: w.lat, lon: w.lon }));
    if (points.length) await this.ensureArea(points);
    if (current !== this.design || this.disposed) return;
    if (this.hasStart && current.waypoints.length >= 2) {
      this.computing = true;
      this.emit();
      const computed = await this.engine.call("compute", current, this.mapPeaks).catch(() => null);
      this.computing = false;
      if (current !== this.design) return;
      this.result = computed;
    } else this.result = null;
    this.emit();
    await this.refreshSuggestions();
  }

  /** La primera cima (o el último punto): hacia donde se buscan salidas. */
  get mainTarget(): GeoPoint | null {
    const w = this.design.waypoints;
    return w.find((x) => x.kind === "summit") ?? (this.hasStart ? (w.length > 1 ? w.at(-1)! : null) : (w.at(-1) ?? null));
  }

  /** En cada paso, solo las cimas que importan: todas al elegir adónde; el destino y 3 cercanas; editando, las de la ruta y las que quedan cerca. */
  get visiblePeaks(): PeakRef[] {
    switch (this.stage) {
      case "destination":
        return this.mapPeaks;
      case "suggestions":
      case "manual": {
        const d = this.destination;
        if (!d) return [];
        const target = this.mapPeaks.filter((p) => p.id === d.peakId);
        const near = this.mapPeaks.filter((p) => p.id !== d.peakId && dist(p, d) < 3_000).sort((a, b) => (b.ele ?? 0) - (a.ele ?? 0));
        return [...target, ...near.slice(0, 3)];
      }
      case "editing": {
        const ids = new Set([...this.design.waypoints.flatMap((w) => (w.peakId != null ? [w.peakId] : [])), ...(this.destination?.peakId != null ? [this.destination.peakId] : [])]);
        const shown = this.mapPeaks.filter((p) => ids.has(p.id));
        const nearby = (this.result?.nearbyPeaks ?? []).map((n) => n.peak as PeakRef).filter((p) => !shown.some((s) => s.id === p.id));
        return [...shown, ...nearby];
      }
    }
  }

  /** Salidas hacia la primera cima y rutas señalizadas cercanas (solo si cambia el destino). */
  private async refreshSuggestions() {
    const target = this.mainTarget;
    if (!target) {
      this.starts = [];
      return;
    }
    if (this.startsTarget && dist(this.startsTarget, target) < 50) return;
    this.startsTarget = target;
    this.starts = await this.engine.call("starts", target, this.design.profile).catch(() => []);
    this.markedRoutes = await this.engine.call("markedRoutes", target).catch(() => []);
    this.emit();
  }

  /** Una salida sugerida que llega antes que la elegida (más de 10 min). */
  get fasterStart(): { start: Start; saving: number } | null {
    const a = this.analysis;
    const i = this.design.waypoints.findIndex((w) => w.kind === "summit");
    if (!this.hasStart || !a || i < 0 || i >= a.waypointTimes.length) return null;
    const current = a.waypointTimes[i]!;
    const best = this.starts[0];
    const first = this.design.waypoints[0]!;
    if (!best || current - best.duration <= 600 || dist(first, best.place.point) <= 150) return null;
    return { start: best, saving: current - best.duration };
  }

  // MARK: Zona

  private areaTask: Promise<void> | null = null;

  /** Descarga la zona si los puntos se salen de la que hay. Una carga a la vez. */
  private async ensureArea(points: GeoPoint[], margin = 400): Promise<void> {
    while (this.areaTask) await this.areaTask;
    if (await this.engine.call("covers", points, margin)) return;
    if (this.areaTask) return this.ensureArea(points, margin);
    this.areaTask = (async () => {
      this.status = { kind: "loading", phase: { phase: "starting" } };
      this.emit();
      try {
        const overlay = await this.engine.call("ensure", points, margin);
        if (overlay) this.overlay = overlay;
        this.status = { kind: "idle" };
        this.startsTarget = null;
      } catch (e) {
        this.status = { kind: "failed", message: (e as Error).message };
      }
      this.emit();
    })();
    await this.areaTask;
    this.areaTask = null;
  }

  retry() {
    this.status = { kind: "idle" };
    this.emit();
    if (this.stage === "suggestions" && this.destination) void this.findApproaches(this.destination);
    else this.afterChange();
  }

  // MARK: Guardar

  /** Como `saveDesigned` en la app: la ruta cada 25 m, con las cimas que pisa y las elegidas. */
  async save(name: string, sport: SportType): Promise<PlannedRoute> {
    const a = this.analysis;
    if (!a || !this.result) throw new Error("La ruta aún no está lista.");
    const candidates = await sharedPeakStore().candidates(a.track).catch(() => []);
    const summits = detectSummits(a.track, candidates);
    const body = plannedRouteBody({ name, points: a.track, sport }, summits, { externalId: `design:${crypto.randomUUID().toUpperCase()}`, title: name.trim() || undefined, sport });
    for (const w of this.design.waypoints) if (w.peakId != null && !body.peakIds.includes(w.peakId)) body.peakIds.push(w.peakId);
    body.origin = "designed";
    body.waypoints = this.design.waypoints;
    body.stats = this.result.stats;
    const saved = this.editing ? (await api.updatePlannedRoute(this.editing.id, body)).route : (await api.savePlannedRoute(body)).route;
    this.editing = saved;
    this.emit();
    return saved;
  }

  // MARK: Ayudas

  /** Dónde meter un punto para alargar lo menos posible (en línea recta entre puntos). */
  private bestInsertion(point: GeoPoint): number {
    const w = this.design.waypoints;
    if (!w.length) return 0;
    let best = { cost: Infinity, index: w.length };
    for (let i = this.hasStart ? 1 : 0; i <= w.length; i++) {
      const prev = i > 0 ? w[i - 1]! : null, next = i < w.length ? w[i]! : null;
      const cost = prev && next ? dist(prev, point) + dist(point, next) - dist(prev, next) : prev ? dist(prev, point) : next ? dist(point, next) : 0;
      if (cost < best.cost) best = { cost, index: i };
    }
    return best.index;
  }

  /** La etapa de la ruta que pasa más cerca de un punto (en la vuelta, al final). */
  private insertionIndex(point: GeoPoint, r: DesignResult): number {
    let best = { d: Infinity, segment: 0 };
    for (let i = 0; i < r.points.length - 1; i++) {
      const a = r.points[i]!, b = r.points[i + 1]!;
      const mid = { lat: (a.lat + b.lat) / 2, lon: (a.lon + b.lon) / 2 };
      const d = Math.min(dist(a, point), dist(mid, point));
      if (d < best.d) best = { d, segment: i };
    }
    if (r.returnStart != null && best.segment >= r.returnStart) return this.design.waypoints.length;
    const i = r.waypointIndices.findIndex((w) => w > best.segment);
    return Math.max(1, i < 0 ? this.design.waypoints.length : i);
  }
}

export const summitWaypoint = (p: PeakRef) => waypoint(p, "summit", { name: p.nameEs ?? p.name, peakId: p.id, ele: p.ele });
const startWaypoint = (place: TrailPlace) => waypoint(place.point, place.kind === "parking" ? "parking" : "start", { name: placeTitle(place) });
