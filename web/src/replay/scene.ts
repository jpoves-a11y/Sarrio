import type { PeakRef } from "../api/types";
import { ReplayDirector, ReplayTimeline, type ReplayCamera, type ReplayFrame } from "../kit/replay/director";
import { ReplayPlan } from "../kit/replay/plan";
import { lightPreset } from "../kit/replay/sun";
import { slopeGradientExpression, slopeStops } from "../kit/slope";
import type { TrackPoint } from "../kit/types";
import { fmtMeters } from "../lib/format";
import { ACCENT, mapboxgl } from "../map/mapbox";

/**
 * El vuelo 3D sobre un mapa de Mapbox (como `ReplayScene` en la app): la ruta que se va dibujando
 * coloreada por pendiente, el montañero, una bandera con su nombre en cada cima al coronarla, la
 * luz según la hora de la salida y la cámara del director. Todo en capas del mapa (nada de HTML)
 * para que el vídeo lo capture igual que se ve.
 */
export interface ReplaySummit {
  peak: PeakRef;
  distance: number;
}

/** Campo de visión vertical de Mapbox GL (36,87°). */
const FOV = 0.6435011087932844;

export class ReplayScene {
  readonly plan: ReplayPlan;
  readonly summits: ReplaySummit[];
  private lastPreset: string | null = null;
  private lastReached = -1;

  constructor(
    readonly map: mapboxgl.Map,
    track: TrackPoint[],
    peaks: PeakRef[],
    /** Para la luz: la hora de salida y lo que duró (ms y s). Sin hora (rutas por hacer), de día. */
    private readonly startAt: number | null,
    private readonly durationS: number | null,
    private readonly standardStyle: boolean,
  ) {
    const plan = ReplayPlan.create(track, peaks.map((p) => ({ lat: p.lat, lon: p.lon })));
    if (!plan) throw new Error("La ruta es demasiado corta para el vuelo.");
    this.plan = plan;
    // Cada cima con su distancia sobre la ruta (el orden de `summitDistances` es por distancia)
    this.summits = peaks
      .map((peak) => {
        let best = 0, bestD = Infinity;
        plan.points.forEach((p, i) => {
          const d = (p.lat - peak.lat) ** 2 + ((p.lon - peak.lon) * Math.cos((peak.lat * Math.PI) / 180)) ** 2;
          if (d < bestD) {
            bestD = d;
            best = i;
          }
        });
        return { peak, distance: plan.cumulative[best]! };
      })
      .sort((a, b) => a.distance - b.distance);
  }

  timeline(speed = 1) {
    return new ReplayTimeline(this.plan, speed);
  }

  /** Fuentes, capas e iconos del vuelo. */
  setup() {
    const map = this.map;
    const line: GeoJSON.Feature = {
      type: "Feature",
      properties: {},
      geometry: { type: "LineString", coordinates: this.plan.points.map((p) => [p.lon, p.lat]) },
    };
    map.addSource("replay-route", { type: "geojson", data: line, lineMetrics: true });
    const gradient = slopeGradientExpression(slopeStops(this.plan.cumulative, this.plan.elevations, 160));
    map.addLayer({
      id: "replay-route-casing",
      type: "line",
      source: "replay-route",
      layout: { "line-join": "round", "line-cap": "round" },
      paint: { "line-color": "rgba(0,0,0,0.5)", "line-width": 8, "line-trim-offset": [0, 1], "line-emissive-strength": 1 },
    });
    map.addLayer({
      id: "replay-route",
      type: "line",
      source: "replay-route",
      layout: { "line-join": "round", "line-cap": "round" },
      paint: {
        "line-width": 5,
        ...(gradient ? { "line-gradient": gradient as mapboxgl.ExpressionSpecification } : { "line-color": ACCENT }),
        "line-trim-offset": [0, 1],
        "line-emissive-strength": 1,
      },
    });

    map.addSource("replay-hiker", { type: "geojson", data: point(this.plan.points[0]!) });
    map.addLayer({
      id: "replay-hiker-halo",
      type: "circle",
      source: "replay-hiker",
      paint: { "circle-radius": 14, "circle-color": ACCENT, "circle-opacity": 0.25, "circle-emissive-strength": 1, "circle-pitch-alignment": "map" },
    });
    map.addLayer({
      id: "replay-hiker",
      type: "circle",
      source: "replay-hiker",
      paint: { "circle-radius": 7, "circle-color": "#ffffff", "circle-stroke-color": ACCENT, "circle-stroke-width": 3, "circle-emissive-strength": 1 },
    });

    this.summits.forEach((s, i) => {
      const image = flagImage(s.peak.nameEs ?? s.peak.name, s.peak.ele);
      map.addImage(`replay-flag-${i}`, image, { pixelRatio: 2 });
    });
    map.addSource("replay-flags", { type: "geojson", data: { type: "FeatureCollection", features: [] } });
    map.addLayer({
      id: "replay-flags",
      type: "symbol",
      source: "replay-flags",
      layout: {
        "icon-image": ["get", "icon"],
        "icon-anchor": "bottom-left",
        "icon-offset": [-3, 0],
        "icon-allow-overlap": true,
        "icon-ignore-placement": true,
      },
      paint: { "icon-emissive-strength": 1 },
    });
  }

  /** Pone el mapa en el instante del fotograma. */
  apply(frame: ReplayFrame) {
    const map = this.map;
    const fraction = this.plan.length > 0 ? frame.trail / this.plan.length : 1;
    const trim: [number, number] = fraction >= 0.9999 ? [0, 0] : [Math.max(0.000001, fraction), 1];
    map.setPaintProperty("replay-route", "line-trim-offset", trim);
    map.setPaintProperty("replay-route-casing", "line-trim-offset", trim);
    (map.getSource("replay-hiker") as mapboxgl.GeoJSONSource | undefined)?.setData(point(frame.hiker));
    const hikerVisible = frame.showsHiker ? "visible" : "none";
    map.setLayoutProperty("replay-hiker", "visibility", hikerVisible);
    map.setLayoutProperty("replay-hiker-halo", "visibility", hikerVisible);

    const reached = frame.isRevealed ? this.summits.length : this.summits.filter((s) => s.distance <= frame.run + 1).length;
    if (reached !== this.lastReached) {
      this.lastReached = reached;
      (map.getSource("replay-flags") as mapboxgl.GeoJSONSource | undefined)?.setData({
        type: "FeatureCollection",
        features: this.summits.slice(0, reached).map((s, i) => ({
          type: "Feature",
          properties: { icon: `replay-flag-${i}` },
          geometry: { type: "Point", coordinates: [s.peak.lon, s.peak.lat] },
        })),
      });
    }

    if (this.standardStyle) {
      const preset = this.startAt == null ? "day" : lightPreset(this.plan.coordinate(frame.run), this.startAt + (this.durationS ?? 0) * 1000 * Math.min(1, fraction));
      if (preset !== this.lastPreset) {
        this.lastPreset = preset;
        try {
          map.setConfigProperty("basemap", "lightPreset", preset);
        } catch {
          // Estilos sin luz
        }
      }
    }
    this.setCamera(frame.camera);
  }

  /** La cámara del director: a `distance` metros del centro, con su inclinación y rumbo. */
  setCamera(camera: ReplayCamera) {
    this.map.jumpTo(cameraOptions(this.map, camera));
  }

  /** Simula el vuelo hasta `elapsed` (para saltar a un instante: la cámara tiene memoria). */
  static directorAt(timeline: ReplayTimeline, elapsed: number, step = 1 / 30): { director: ReplayDirector; frame: ReplayFrame } {
    const director = new ReplayDirector(timeline);
    let frame = director.frame(0, 0);
    for (let t = step; t <= elapsed; t += step) frame = director.frame(t, step);
    return { director, frame };
  }
}

/** Centro, zoom, inclinación y rumbo de Mapbox para una cámara a `distance` metros. */
export function cameraOptions(map: mapboxgl.Map, camera: ReplayCamera): mapboxgl.CameraOptions {
  const height = map.getContainer().clientHeight || 800;
  const metersPerPixelAtZoom0 = (40_075_016.686 * Math.cos((camera.center.lat * Math.PI) / 180)) / 512;
  const cameraToCenterPx = (0.5 / Math.tan(FOV / 2)) * height;
  const zoom = Math.log2((cameraToCenterPx * metersPerPixelAtZoom0) / Math.max(1, camera.distance));
  const bearing = ((camera.heading % 360) + 360) % 360;
  return { center: [camera.center.lon, camera.center.lat], zoom: Math.max(0, Math.min(17, zoom)), pitch: Math.min(80, camera.pitch), bearing };
}

const point = (p: { lat: number; lon: number }): GeoJSON.Feature => ({ type: "Feature", properties: {}, geometry: { type: "Point", coordinates: [p.lon, p.lat] } });

/** Una bandera clavada con el nombre y la altitud de la cima (a 2× para que se vea nítida). */
function flagImage(name: string, ele: number | null | undefined): ImageData {
  const scale = 2;
  const font = `600 ${13 * scale}px Geist, -apple-system, sans-serif`;
  const small = `500 ${11 * scale}px Geist, -apple-system, sans-serif`;
  const measure = document.createElement("canvas").getContext("2d")!;
  measure.font = font;
  const nameW = measure.measureText(name).width;
  measure.font = small;
  const eleText = ele != null ? `${fmtMeters(ele)} m` : "";
  const eleW = eleText ? measure.measureText(eleText).width : 0;
  const padX = 8 * scale, tagH = 24 * scale, pole = 34 * scale;
  const tagW = Math.ceil(nameW + (eleText ? eleW + 6 * scale : 0) + padX * 2);
  const w = Math.max(tagW + 4 * scale, 30 * scale);
  const h = tagH + pole + 4 * scale;
  const canvas = document.createElement("canvas");
  canvas.width = w;
  canvas.height = h;
  const ctx = canvas.getContext("2d")!;
  // Mástil
  ctx.fillStyle = "#ffffff";
  ctx.shadowColor = "rgba(0,0,0,0.45)";
  ctx.shadowBlur = 4 * scale;
  ctx.fillRect(2 * scale, tagH - 2 * scale, 2.5 * scale, pole);
  // Banderín con el nombre
  ctx.fillStyle = ACCENT;
  roundRect(ctx, 2 * scale, 0, tagW, tagH, 4 * scale);
  ctx.fill();
  ctx.shadowBlur = 0;
  ctx.fillStyle = "#ffffff";
  ctx.textBaseline = "middle";
  ctx.font = font;
  ctx.fillText(name, 2 * scale + padX, tagH / 2 + scale);
  if (eleText) {
    ctx.font = small;
    ctx.fillStyle = "rgba(255,255,255,0.8)";
    ctx.fillText(eleText, 2 * scale + padX + nameW + 6 * scale, tagH / 2 + scale);
  }
  return ctx.getImageData(0, 0, w, h);
}

function roundRect(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + w, y, x + w, y + h, r);
  ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r);
  ctx.arcTo(x, y, x + w, y, r);
  ctx.closePath();
}

/** Las cifras del vuelo tras `fraction` de la ruta (como `ReplayStatsRow.values`). */
export function replayStats(plan: ReplayPlan, run: number) {
  const d = Math.min(Math.max(0, run), plan.length);
  const ele = plan.elevation(d);
  return {
    km: (d / 1000).toLocaleString("es-ES", { minimumFractionDigits: 1, maximumFractionDigits: 1 }),
    ele: ele == null ? null : fmtMeters(ele),
    gain: ele == null ? null : `+${fmtMeters(plan.elevationGain(d))}`,
  };
}

/**
 * Espera a que el mapa tenga dibujado todo lo de la vista (o a un tope), para precargar o para
 * sacar un fotograma completo.
 */
export function waitForTiles(map: mapboxgl.Map, timeout = 2500): Promise<void> {
  return new Promise((resolve) => {
    if (map.areTilesLoaded() && map.loaded()) {
      resolve();
      return;
    }
    const done = () => {
      clearTimeout(t);
      map.off("idle", done);
      resolve();
    };
    const t = setTimeout(done, timeout);
    map.on("idle", done);
  });
}

/**
 * Precarga las vistas por las que pasará la cámara (`onProgress` de 0 a 1): pide en paralelo las
 * teselas de cada vista sin moverse ni dibujar (`preloadOnly` de Mapbox), por tandas, y espera a
 * que lleguen. Mucho más rápido que ir de vista en vista dibujándolas.
 */
export async function preloadViews(map: mapboxgl.Map, cameras: ReplayCamera[], onProgress: (f: number) => void, isCancelled: () => boolean = () => false) {
  const batch = 12;
  for (let i = 0; i < cameras.length; i += batch) {
    if (isCancelled()) return;
    for (const camera of cameras.slice(i, i + batch)) {
      // `jumpTo` con `preloadOnly` (con `easeTo` y duración 0, Mapbox divide 0/0 y se cuelga)
      map.jumpTo({ ...cameraOptions(map, camera), preloadOnly: true } as mapboxgl.CameraOptions);
    }
    await waitForTiles(map, 8000);
    onProgress(Math.min(1, (i + batch) / cameras.length));
  }
}
