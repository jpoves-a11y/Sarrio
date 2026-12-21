import { useEffect, useRef, useSyncExternalStore } from "react";
import type { PeakRef } from "../api/types";
import { distance } from "../kit/geo";
import { SLOPE_COLORS, slopeClass } from "../kit/slope";
import { SURFACES, WAY_KINDS, RESTRICTED_COLOR } from "../kit/trails/labels";
import { routeDuration } from "../kit/trails/analysis";
import type { TrailPlace } from "../kit/trails/data";
import { ACCENT, mapboxgl } from "../map/mapbox";
import { fitPoints } from "../map/RouteMap";
import { TerrainMap } from "../map/TerrainMap";
import type { DesignerModel } from "./model";

/**
 * El mapa del diseñador (como `DesignerMapView`): la red de senderos de la zona, las rutas sugeridas
 * (la elegida opaca y las demás transparentes, con su tiempo), la ruta coloreada por pendiente,
 * superficie o tipo de camino, los caminos privados en rojo, las cimas sin solaparse y los puntos de
 * paso, que se arrastran.
 */

type FC = GeoJSON.FeatureCollection;
const empty: FC = { type: "FeatureCollection", features: [] };
const line = (coords: [number, number][], props: Record<string, unknown> = {}): GeoJSON.Feature => ({
  type: "Feature",
  properties: props,
  geometry: { type: "LineString", coordinates: coords },
});

const PLACE_ICONS: Record<string, string> = { parking: "P", trailhead: "S", water: "≈", hut: "R", wildernessHut: "R", shelter: "A", viewpoint: "M" };

export function DesignerMap({ model, center, hover }: { model: DesignerModel; center: [number, number]; hover: { lat: number; lon: number } | null }) {
  useSyncExternalStore(model.subscribe, () => model.version);
  const mapRef = useRef<mapboxgl.Map | null>(null);
  const markers = useRef<Map<string, mapboxgl.Marker>>(new Map());
  const labels = useRef<mapboxgl.Marker[]>([]);
  const dot = useRef<mapboxgl.Marker | null>(null);
  const lastFit = useRef(-1);

  // Lo último que se mandó a cada capa: solo se vuelve a mandar si cambia lo que la dibuja (la red de
  // senderos pesa, y el modelo avisa varias veces por segundo mientras descarga)
  const sent = useRef(new Map<string, unknown[]>());
  const changed = (id: string, deps: unknown[]) => {
    const before = sent.current.get(id);
    if (before && before.length === deps.length && before.every((d, i) => d === deps[i])) return false;
    sent.current.set(id, deps);
    return true;
  };

  const sync = () => {
    const map = mapRef.current;
    if (!map || !map.getSource("d-trails")) return;
    const m = model;
    if (changed("trails", [m.overlay])) setData(map, "d-trails", trailFeatures(m));
    if (changed("approaches", [m.stage, m.approaches, m.selectedApproach])) setData(map, "d-approaches", approachFeatures(m));
    if (changed("route", [m.stage, m.result, m.colorMode])) setData(map, "d-route", routeFeatures(m));
    if (changed("peaks", [m.stage, m.mapPeaks, m.design, m.destination, m.result])) setData(map, "d-peaks", peakFeatures(m));
    if (changed("places", [m.stage, m.overlay])) setData(map, "d-places", placeFeatures(m));
    syncWaypoints(map, m, markers.current);
    if (changed("labels", [m.stage, m.approaches, m.approachLabels, m.selectedApproach])) syncLabels(map, m, labels);
    if (model.fitToken !== lastFit.current) {
      const pts = fitTargets(model);
      if (pts.length) {
        lastFit.current = model.fitToken;
        if (pts.length === 1) map.easeTo({ center: [pts[0]!.lon, pts[0]!.lat], zoom: 13, pitch: 50, duration: 900 });
        else fitPoints(map, pts, { pitch: 45, padding: 80, duration: 900 });
      }
    }
  };

  // Cada cambio del modelo, al mapa
  useEffect(sync);

  useEffect(() => {
    const map = mapRef.current;
    if (!map) return;
    if (!hover) {
      dot.current?.remove();
      dot.current = null;
      return;
    }
    if (!dot.current) {
      const el = document.createElement("div");
      el.className = "route-dot";
      dot.current = new mapboxgl.Marker({ element: el }).setLngLat([hover.lon, hover.lat]).addTo(map);
    } else dot.current.setLngLat([hover.lon, hover.lat]);
  }, [hover]);

  return (
    <TerrainMap
      className="designer-map"
      center={center}
      zoom={12.5}
      pitch={45}
      bearing={0}
      lookControl
      look={{ places: true, exaggeration: 1.3 }}
      onReady={(map) => {
        mapRef.current = map;
        markers.current.forEach((m) => m.remove());
        markers.current.clear();
        labels.current = [];
        sent.current.clear();
        lastFit.current = -1;
        setup(map, model);
        sync();
      }}
    />
  );
}

function setData(map: mapboxgl.Map, id: string, data: FC) {
  (map.getSource(id) as mapboxgl.GeoJSONSource | undefined)?.setData(data);
}

/** Las capas, una vez por mapa (al cambiar el aspecto del mapa se monta otro). */
function setup(map: mapboxgl.Map, model: DesignerModel) {
  for (const id of ["d-trails", "d-approaches", "d-route", "d-peaks", "d-places"]) map.addSource(id, { type: "geojson", data: empty });

  // La red de senderos de la zona: las rutas señalizadas debajo, en acento suave
  map.addLayer({ id: "d-trails-marked", type: "line", source: "d-trails", filter: ["==", ["get", "layer"], "marked"], paint: { "line-color": ACCENT, "line-opacity": 0.35, "line-width": ["interpolate", ["linear"], ["zoom"], 11, 3, 16, 7] }, layout: { "line-cap": "round", "line-join": "round" } });
  map.addLayer({ id: "d-trails-lane", type: "line", source: "d-trails", filter: ["==", ["get", "layer"], "lane"], paint: { "line-color": "#ffffff", "line-opacity": 0.45, "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.8, 16, 2.5] } });
  map.addLayer({ id: "d-trails-track", type: "line", source: "d-trails", filter: ["==", ["get", "layer"], "track"], paint: { "line-color": "#f4e3c1", "line-opacity": 0.75, "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.8, 16, 2.5] } });
  map.addLayer({ id: "d-trails-path", type: "line", source: "d-trails", filter: ["==", ["get", "layer"], "path"], paint: { "line-color": "#fff5e0", "line-opacity": 0.85, "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.7, 16, 2], "line-dasharray": [2, 1.5] } });
  map.addLayer({ id: "d-trails-restricted", type: "line", source: "d-trails", filter: ["==", ["get", "layer"], "restricted"], paint: { "line-color": RESTRICTED_COLOR, "line-opacity": 0.7, "line-width": ["interpolate", ["linear"], ["zoom"], 11, 1, 16, 3] } });

  // Rutas sugeridas
  map.addLayer({ id: "d-approaches-casing", type: "line", source: "d-approaches", paint: { "line-color": "#fff", "line-width": 8, "line-opacity": ["case", ["get", "selected"], 0.9, 0.25] }, layout: { "line-cap": "round", "line-join": "round", "line-sort-key": ["case", ["get", "selected"], 1, 0] } });
  map.addLayer({ id: "d-approaches", type: "line", source: "d-approaches", paint: { "line-color": ACCENT, "line-width": 5, "line-opacity": ["case", ["get", "selected"], 1, 0.4] }, layout: { "line-cap": "round", "line-join": "round", "line-sort-key": ["case", ["get", "selected"], 1, 0] } });

  // La ruta: borde blanco, color por tramos, privados en rojo y tramos sin camino a trazos
  map.addLayer({ id: "d-route-casing", type: "line", source: "d-route", filter: ["==", ["get", "role"], "piece"], paint: { "line-color": "#fff", "line-width": 9 }, layout: { "line-cap": "round", "line-join": "round" } });
  map.addLayer({ id: "d-route", type: "line", source: "d-route", filter: ["==", ["get", "role"], "piece"], paint: { "line-color": ["get", "color"], "line-width": 5.5 }, layout: { "line-cap": "round", "line-join": "round" } });
  map.addLayer({ id: "d-route-private", type: "line", source: "d-route", filter: ["==", ["get", "role"], "private"], paint: { "line-color": RESTRICTED_COLOR, "line-width": 3, "line-offset": 0 }, layout: { "line-cap": "round" } });
  map.addLayer({ id: "d-route-missing", type: "line", source: "d-route", filter: ["==", ["get", "role"], "missing"], paint: { "line-color": RESTRICTED_COLOR, "line-width": 4, "line-dasharray": [1, 1.2] } });
  map.addLayer({ id: "d-route-hit", type: "line", source: "d-route", filter: ["==", ["get", "role"], "piece"], paint: { "line-color": "#000", "line-opacity": 0, "line-width": 18 } });

  // Sitios: aparcamientos, salidas, fuentes, refugios y miradores
  map.addLayer({ id: "d-places", type: "circle", source: "d-places", paint: { "circle-radius": ["case", ["get", "start"], 9, 6], "circle-color": ["case", ["get", "start"], "#2f6fdf", "#ffffff"], "circle-stroke-color": ["case", ["get", "start"], "#ffffff", "#2f6fdf"], "circle-stroke-width": 1.5 } });
  map.addLayer({ id: "d-places-icon", type: "symbol", source: "d-places", layout: { "text-field": ["get", "icon"], "text-size": ["case", ["get", "start"], 11, 8], "text-font": ["DIN Pro Bold", "Arial Unicode MS Bold"], "text-allow-overlap": true, "text-ignore-placement": true }, paint: { "text-color": ["case", ["get", "start"], "#ffffff", "#2f6fdf"] } });

  // Cimas: un punto y su nombre, las más altas primero y sin solaparse; las elegidas siempre y en acento
  map.addLayer({ id: "d-peaks", type: "circle", source: "d-peaks", paint: { "circle-radius": ["case", ["get", "chosen"], 7, 5], "circle-color": ["case", ["get", "chosen"], ACCENT, "#1a1a1a"], "circle-stroke-color": "#ffffff", "circle-stroke-width": 2 } });
  const label = (id: string, chosen: boolean): mapboxgl.LayerSpecification => ({
    id,
    type: "symbol",
    source: "d-peaks",
    filter: ["==", ["get", "chosen"], chosen],
    layout: {
      "text-field": ["format", ["get", "name"], { "font-scale": 1 }, "\n", {}, ["get", "ele"], { "font-scale": 0.85 }],
      "text-size": chosen ? 13 : 12,
      "text-font": ["DIN Pro Medium", "Arial Unicode MS Regular"],
      "text-anchor": "top",
      "text-offset": [0, 0.7],
      "symbol-sort-key": ["get", "rank"],
      "text-allow-overlap": chosen,
    },
    paint: { "text-color": chosen ? "#ffe2cf" : "#ffffff", "text-halo-color": "rgba(0,0,0,0.75)", "text-halo-width": 1.4 },
  });
  map.addLayer(label("d-peaks-label", false));
  map.addLayer(label("d-peaks-label-chosen", true));

  const hit = (e: mapboxgl.MapMouseEvent, layers: string[]) => map.queryRenderedFeatures(e.point, { layers: layers.filter((l) => map.getLayer(l)) });
  map.on("click", (e) => {
    const peak = hit(e, ["d-peaks", "d-peaks-label", "d-peaks-label-chosen"])[0];
    if (peak) return model.tapPeak(JSON.parse(peak.properties!.peak as string) as PeakRef);
    const place = hit(e, ["d-places", "d-places-icon"])[0];
    if (place) return model.tapPlace(JSON.parse(place.properties!.place as string) as TrailPlace);
    if (model.stage === "suggestions") {
      const a = hit(e, ["d-approaches"])[0];
      if (a) return model.selectApproach(Number(a.properties!.index));
      return;
    }
    const point = { lat: e.lngLat.lat, lon: e.lngLat.lng };
    if (model.stage === "editing" && hit(e, ["d-route-hit"]).length) return model.tapRoute(point);
    model.tapMap(point);
  });
  for (const layer of ["d-peaks", "d-places", "d-approaches", "d-route-hit"]) {
    map.on("mouseenter", layer, () => (map.getCanvas().style.cursor = "pointer"));
    map.on("mouseleave", layer, () => (map.getCanvas().style.cursor = ""));
  }
  map.on("moveend", () => {
    const c = map.getCenter();
    void model.cameraIdle({ lat: c.lat, lon: c.lng }, map.getZoom());
  });
}

function trailFeatures(model: DesignerModel): FC {
  const o = model.overlay;
  if (!o) return empty;
  const features: GeoJSON.Feature[] = [];
  for (const [layer, lines] of Object.entries(o.lines)) for (const l of lines) features.push(line(l, { layer }));
  return { type: "FeatureCollection", features };
}

function approachFeatures(model: DesignerModel): FC {
  if (model.stage !== "suggestions") return empty;
  return {
    type: "FeatureCollection",
    features: model.approaches.map((a, index) => line(a.outbound.map((p) => [p.lon, p.lat]), { index, selected: index === model.selectedApproach })),
  };
}

/** La ruta en tramos del mismo color (por pendiente, superficie o tipo de camino). */
function routeFeatures(model: DesignerModel): FC {
  const a = model.analysis;
  if (!a || model.stage === "suggestions" || a.track.length < 2) return empty;
  const t = a.track;
  // La pendiente de cada tramo, en una ventana de unos 100 m
  const colorOf = (i: number): string => {
    const s = a.trackSegments[i]!;
    if (model.colorMode === "surface") return s.kind === "offTrail" ? WAY_KINDS.offTrail.color : SURFACES[s.surface].color;
    if (model.colorMode === "kind") return WAY_KINDS[s.kind].color;
    const lo = Math.max(0, i - 2), hi = Math.min(t.length - 1, i + 3);
    const e0 = t[lo]!.ele, e1 = t[hi]!.ele;
    if (e0 == null || e1 == null) return SLOPE_COLORS[0];
    let d = 0;
    for (let k = lo; k < hi; k++) d += distance(t[k]!.lat, t[k]!.lon, t[k + 1]!.lat, t[k + 1]!.lon);
    return SLOPE_COLORS[slopeClass(d > 1 ? ((e1 - e0) / d) * 100 : 0)];
  };
  const features: GeoJSON.Feature[] = [];
  let coords: [number, number][] = [[t[0]!.lon, t[0]!.lat]];
  let color = colorOf(0);
  for (let i = 0; i < t.length - 1; i++) {
    const c = colorOf(i);
    if (c !== color) {
      features.push(line(coords, { role: "piece", color }));
      coords = [[t[i]!.lon, t[i]!.lat]];
      color = c;
    }
    coords.push([t[i + 1]!.lon, t[i + 1]!.lat]);
  }
  features.push(line(coords, { role: "piece", color }));
  // Privados y sin camino, encima
  for (const role of ["private", "missing"] as const) {
    let run: [number, number][] = [];
    a.trackSegments.forEach((s, i) => {
      const on = role === "private" ? s.access === "restricted" : s.missing;
      if (on) {
        if (!run.length) run.push([t[i]!.lon, t[i]!.lat]);
        run.push([t[i + 1]!.lon, t[i + 1]!.lat]);
      } else if (run.length) {
        features.push(line(run, { role }));
        run = [];
      }
    });
    if (run.length) features.push(line(run, { role }));
  }
  return { type: "FeatureCollection", features };
}

function peakFeatures(model: DesignerModel): FC {
  const chosen = new Set([...model.design.waypoints.flatMap((w) => (w.peakId != null ? [w.peakId] : [])), ...(model.destination?.peakId != null ? [model.destination.peakId] : [])]);
  const peaks = model.visiblePeaks;
  const ranked = peaks.slice().sort((a, b) => (b.ele ?? 0) - (a.ele ?? 0));
  return {
    type: "FeatureCollection",
    features: peaks.map((p) => ({
      type: "Feature",
      properties: {
        name: p.nameEs ?? p.name,
        ele: p.ele != null ? `${Math.round(p.ele).toLocaleString("es-ES")} m` : "",
        chosen: chosen.has(p.id),
        rank: chosen.has(p.id) ? -1 : ranked.indexOf(p),
        peak: JSON.stringify(p),
      },
      geometry: { type: "Point", coordinates: [p.lon, p.lat] },
    })),
  };
}

function placeFeatures(model: DesignerModel): FC {
  const places = model.overlay?.places ?? [];
  // Al elegir la salida, solo las salidas; editando, todo
  const shown = model.stage === "manual" || model.stage === "suggestions" ? places.filter((p) => p.kind === "parking" || p.kind === "trailhead") : places;
  return {
    type: "FeatureCollection",
    features: shown.map((p) => ({
      type: "Feature",
      properties: { icon: PLACE_ICONS[p.kind] ?? "•", start: p.kind === "parking" || p.kind === "trailhead", place: JSON.stringify(p) },
      geometry: { type: "Point", coordinates: [p.point.lon, p.point.lat] },
    })),
  };
}

/** Los puntos de paso: marcadores que se arrastran (editando), con su número; clic derecho, fuera. */
function syncWaypoints(map: mapboxgl.Map, model: DesignerModel, markers: Map<string, mapboxgl.Marker>) {
  const ws = model.stage === "suggestions" ? (model.destination ? [model.destination] : []) : model.design.waypoints;
  const seen = new Set<string>();
  ws.forEach((w, i) => {
    seen.add(w.id);
    const label = w.kind === "summit" ? "▲" : i === 0 && (w.kind === "start" || w.kind === "parking") ? (w.kind === "parking" ? "P" : "S") : String(i);
    const isEnd = model.design.ending === "none" && i === ws.length - 1 && i > 0 && w.kind === "via";
    let m = markers.get(w.id);
    if (!m) {
      const el = document.createElement("div");
      el.className = "wp-marker";
      el.addEventListener("contextmenu", (e) => {
        e.preventDefault();
        if (model.stage === "editing") model.remove(w.id);
      });
      m = new mapboxgl.Marker({ element: el, draggable: true, anchor: "center" }).setLngLat([w.lon, w.lat]).addTo(map);
      m.on("dragend", () => {
        const p = m!.getLngLat();
        if (model.stage === "editing") model.move(w.id, { lat: p.lat, lon: p.lng });
        else m!.setLngLat([w.lon, w.lat]);
      });
      markers.set(w.id, m);
    }
    const el = m.getElement();
    el.textContent = isEnd ? "F" : label;
    el.dataset.kind = w.kind;
    el.title = w.name ?? (i === 0 ? "Salida" : `Punto ${i}`);
    m.setDraggable(model.stage === "editing");
    const at = m.getLngLat();
    if (Math.abs(at.lat - w.lat) > 1e-9 || Math.abs(at.lng - w.lon) > 1e-9) m.setLngLat([w.lon, w.lat]);
  });
  for (const [id, m] of markers) if (!seen.has(id)) (m.remove(), markers.delete(id));
}

/** El tiempo de cada ruta sugerida, en su tramo central. */
function syncLabels(map: mapboxgl.Map, model: DesignerModel, labels: { current: mapboxgl.Marker[] }) {
  labels.current.forEach((m) => m.remove());
  labels.current = [];
  if (model.stage !== "suggestions") return;
  model.approaches.forEach((a, i) => {
    const p = model.approachLabels[i];
    if (!p) return;
    const el = document.createElement("button");
    el.className = `approach-label${i === model.selectedApproach ? " on" : ""}`;
    el.textContent = routeDuration(a.duration);
    el.addEventListener("click", (e) => {
      e.stopPropagation();
      model.selectApproach(i);
    });
    labels.current.push(new mapboxgl.Marker({ element: el }).setLngLat([p.lon, p.lat]).addTo(map));
  });
}

function fitTargets(model: DesignerModel): { lat: number; lon: number }[] {
  if (model.stage === "suggestions") {
    const lines = model.approaches.flatMap((a) => a.outbound);
    return lines.length ? lines : model.destination ? [model.destination] : [];
  }
  const a = model.analysis;
  if (a && a.track.length >= 2) return a.track;
  return model.design.waypoints;
}
