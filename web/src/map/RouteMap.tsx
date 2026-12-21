import { useEffect, useRef } from "react";
import type { TrackPoint } from "../kit/types";
import type { PeakRef } from "../api/types";
import { fmtMeters } from "../lib/format";
import { ACCENT, mapboxgl } from "./mapbox";
import { TerrainMap } from "./TerrainMap";

/** Marcador de una cima: el nombre en una etiqueta y el punto de acento. */
export function peakMarkerElement(peak: Pick<PeakRef, "name" | "nameEs" | "ele">, onClick?: () => void): HTMLElement {
  const el = document.createElement("div");
  el.className = "peak-marker";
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
 * La ruta de una salida sobre el relieve 3D, con sus cimas. `highlight` es el índice del punto que
 * se está mirando en el perfil (el mapa lo marca).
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
      onReady={(map) => {
        mapRef.current = map;
        const all = segments.flat();
        map.addSource("route", {
          type: "geojson",
          data: {
            type: "FeatureCollection",
            features: segments.map((seg) => ({
              type: "Feature",
              properties: {},
              geometry: { type: "LineString", coordinates: seg.map((p) => [p.lon, p.lat]) },
            })),
          },
        });
        // Un filo oscuro debajo para que la ruta se lea sobre la nieve y la roca
        map.addLayer({ id: "route-casing", type: "line", source: "route", paint: { "line-color": "rgba(0,0,0,0.45)", "line-width": 7, "line-emissive-strength": 1 }, layout: { "line-join": "round", "line-cap": "round" } });
        map.addLayer({ id: "route-line", type: "line", source: "route", paint: { "line-color": ACCENT, "line-width": 4, "line-emissive-strength": 1 }, layout: { "line-join": "round", "line-cap": "round" } });
        for (const peak of summits) {
          new mapboxgl.Marker({ element: peakMarkerElement(peak, onSummitClick && (() => onSummitClick(peak))), anchor: "bottom" }).setLngLat([peak.lon, peak.lat]).addTo(map);
        }
        fitPoints(map, all.length ? all : summits);
      }}
    />
  );
}
