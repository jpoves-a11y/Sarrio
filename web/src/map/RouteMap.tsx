import { useEffect, useRef } from "react";
import type { TrackPoint } from "../kit/types";
import type { PeakRef } from "../api/types";
import { fmtMeters } from "../lib/format";
import { slopeClass, slopeStopsForTrack, SLOPE_COLORS } from "../kit/slope";
import { surroundingPeaks } from "../kit/surroundingPeaks";
import { cumulative } from "../lib/track";
import { sharedPeakStore } from "../import/peakStore";
import { ACCENT, mapboxgl } from "./mapbox";
import { TerrainMap } from "./TerrainMap";

/** Marcador de una cima: el nombre en una etiqueta y el punto de acento (`minor`: picos del entorno). */
export function peakMarkerElement(peak: Pick<PeakRef, "name" | "nameEs" | "ele">, onClick?: () => void, minor = false): HTMLElement {
  const el = document.createElement("div");
  el.className = minor ? "peak-marker minor" : "peak-marker";
  const tag = document.createElement("div");
  tag.className = "tag";
  tag.textContent = peak.nameEs ?? peak.name;
  if (peak.ele != null) {
    const small = document.createElement("small");
    small.textContent = `${fmtMeters(peak.ele)} m`;
    tag.appendChild(small);
  }
  const pin = document.createElement("div");
  pin.className = "pin";
  el.append(tag, pin);
  if (onClick) el.addEventListener("click", onClick);
  return el;
}

/** Encuadra unos puntos con inclinación (relieve a la vista). */
export function fitPoints(map: mapboxgl.Map, points: { lat: number; lon: number }[], opts: { pitch?: number; bearing?: number; padding?: number; duration?: number } = {}) {
  if (!points.length) return;
  const bounds = new mapboxgl.LngLatBounds();
  for (const p of points) bounds.extend([p.lon, p.lat]);
  const camera = map.cameraForBounds(bounds, { padding: opts.padding ?? 60, pitch: opts.pitch ?? 55, bearing: opts.bearing ?? -15 });
  if (!camera) return;
  map.easeTo({ ...camera, zoom: Math.min(camera.zoom ?? 13, 15), pitch: opts.pitch ?? 55, bearing: opts.bearing ?? -15, duration: opts.duration ?? 0 });
}

/**
 * La ruta en trozos coloreados por su pendiente (los colores del perfil), como en los mapas 3D de
 * la app. Trozos y no `line-gradient` para que funcione también con rutas de varios segmentos.
 */
export function slopeFeatures(segments: TrackPoint[][], pieces = 160): GeoJSON.FeatureCollection {
  const all = segments.flat();
  const total = cumulative(all).at(-1) ?? 0;
  const stops = slopeStopsForTrack(all, pieces);
  const features: GeoJSON.Feature[] = [];
  let offset = 0;
  for (const seg of segments) {
    if (seg.length < 2) continue;
    const dist = cumulative(seg);
    const segLength = dist.at(-1)!;
    const step = Math.max(1, Math.ceil(seg.length / Math.max(8, Math.round((segLength / Math.max(1, total)) * pieces))));
    for (let i = 0; i < seg.length - 1; i += step) {
      const end = Math.min(seg.length - 1, i + step);
      const mid = offset + (dist[i]! + dist[end]!) / 2;
      const stop = stops.length ? stops[Math.min(stops.length - 1, Math.round((mid / Math.max(1, total)) * (stops.length - 1)))] : null;
      features.push({
        type: "Feature",
        properties: { color: stop ? SLOPE_COLORS[slopeClass(stop.grade)] : ACCENT },
        geometry: { type: "LineString", coordinates: seg.slice(i, end + 1).map((p) => [p.lon, p.lat]) },
      });
    }
    offset += segLength;
  }
  return { type: "FeatureCollection", features };
}

/** Añade la ruta por pendiente (con su filo oscuro) a un mapa. */
export function addSlopeRoute(map: mapboxgl.Map, segments: TrackPoint[][], id = "route") {
  map.addSource(id, { type: "geojson", data: slopeFeatures(segments) });
  map.addLayer({ id: `${id}-casing`, type: "line", source: id, paint: { "line-color": "rgba(0,0,0,0.5)", "line-width": 7.5, "line-emissive-strength": 1 }, layout: { "line-join": "round", "line-cap": "round" } });
  map.addLayer({ id: `${id}-line`, type: "line", source: id, paint: { "line-color": ["get", "color"], "line-width": 4.5, "line-emissive-strength": 1 }, layout: { "line-join": "round", "line-cap": "round" } });
}

/** Nombra los picos que se ven alrededor (sin repetir `summits`); los pide a los paquetes de picos. */
export async function addSurroundingPeaks(map: mapboxgl.Map, route: { lat: number; lon: number }[], summits: { lat: number; lon: number }[], onClick?: (p: PeakRef) => void) {
  try {
    // Los picos de la caja de la ruta ampliada unos 2,5 km (el margen de `surroundingPeaks`)
    const lats = route.map((p) => p.lat), lons = route.map((p) => p.lon);
    const corners = [
      { lat: Math.min(...lats) - 0.025, lon: Math.min(...lons) - 0.035 },
      { lat: Math.max(...lats) + 0.025, lon: Math.max(...lons) + 0.035 },
    ];
    const byId = new Map((await sharedPeakStore().candidates(corners)).map((p) => [p.id, p]));
    const chosen = surroundingPeaks([...byId.values()], route, { excluding: summits, limit: 10 });
    if (!map.getContainer().isConnected) return;
    for (const p of chosen) {
      const ref = { ...p, nameEs: p.nameEs ?? null, ele: p.ele ?? null } as PeakRef;
      new mapboxgl.Marker({ element: peakMarkerElement(ref, onClick && (() => onClick(ref)), true), anchor: "bottom" }).setLngLat([p.lon, p.lat]).addTo(map);
    }
  } catch {
    // Sin picos del entorno no pasa nada
  }
}

/**
 * La ruta de una salida sobre el relieve 3D, coloreada por pendiente, con sus cimas y los picos de
 * alrededor. `highlight` es el punto que se está mirando en el perfil (el mapa lo marca).
 */
export function RouteMap({
  segments,
  summits,
  highlight,
  height = 460,
  onSummitClick,
}: {
  segments: TrackPoint[][];
  summits: PeakRef[];
  highlight?: TrackPoint | null;
  height?: number | string;
  onSummitClick?: (peak: PeakRef) => void;
}) {
  const mapRef = useRef<mapboxgl.Map | null>(null);
  const dot = useRef<mapboxgl.Marker | null>(null);

  useEffect(() => {
    const map = mapRef.current;
    if (!map) return;
    if (!highlight) {
      dot.current?.remove();
      dot.current = null;
      return;
    }
    if (!dot.current) {
      const el = document.createElement("div");
      el.className = "route-dot";
      dot.current = new mapboxgl.Marker({ element: el }).setLngLat([highlight.lon, highlight.lat]).addTo(map);
    } else dot.current.setLngLat([highlight.lon, highlight.lat]);
  }, [highlight]);

  return (
    <TerrainMap
      className="rounded"
      style={{ height }}
      lookControl
      onReady={(map) => {
        mapRef.current = map;
        dot.current = null;
        const all = segments.flat();
        addSlopeRoute(map, segments);
        for (const peak of summits) {
          new mapboxgl.Marker({ element: peakMarkerElement(peak, onSummitClick && (() => onSummitClick(peak))), anchor: "bottom" }).setLngLat([peak.lon, peak.lat]).addTo(map);
        }
        fitPoints(map, all.length ? all : summits);
        void addSurroundingPeaks(map, all.length ? all : summits, summits, onSummitClick);
      }}
    />
  );
}
