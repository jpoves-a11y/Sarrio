import { useMemo, useRef, useState } from "react";
import { Link, useLocation } from "react-router";
import { MountainSnow, Route as RouteIcon, X } from "lucide-react";
import type { GeoJSONSource } from "mapbox-gl";
import { api } from "../api/api";
import { ErrorBox, Loading } from "../design/components";
import { fmtDateShort, fmtMeters, plural } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { ACCENT, mapboxgl } from "../map/mapbox";
import { TerrainMap } from "../map/TerrainMap";
import { peakEntries, type PeakEntry } from "./Summits";
import { PeakSearch } from "../app/PeakSearch";
import { TrailPrefetch } from "../designer/TrailPrefetch";
import { peakMarkerElement } from "../map/RouteMap";
import type { PeakRef } from "../api/types";

/**
 * El globo con todas tus cimas (como `GlobeView`): la Tierra en 3D sobre el espacio, cimas
 * agrupadas que se abren al acercarse y un vuelo a cada una sobre su relieve.
 */
export function GlobePage() {
  const library = useAsync(() => api.library(), []);
  const routes = useAsync(() => api.myRoutes().catch(() => []), []);
  const entries = useMemo(() => peakEntries(library.data?.ascents ?? []).sort((a, b) => (b.peak.ele ?? 0) - (a.peak.ele ?? 0)), [library.data]);
  const mapRef = useRef<mapboxgl.Map | null>(null);
  const searchMarker = useRef<mapboxgl.Marker | null>(null);
  const [selected, setSelected] = useState<PeakEntry | null>(null);
  // ⌘K desde cualquier página trae aquí con el buscador abierto
  const focusSearch = (useLocation().state as { search?: number } | null)?.search;

  if ((library.loading && !library.data) || routes.loading) return <Loading />;
  if (library.error) return <div className="page"><ErrorBox error={library.error} retry={library.reload} /></div>;

  const fly = (e: PeakEntry) => {
    setSelected(e);
    mapRef.current?.flyTo({ center: [e.peak.lon, e.peak.lat], zoom: 13.4, pitch: 62, bearing: -20, duration: 4200, essential: true, curve: 1.6 });
  };
  /** Un pico del buscador: el tuyo si ya lo has subido; si no, marcado aparte. */
  const flyToFound = (peak: PeakRef) => {
    searchMarker.current?.remove();
    searchMarker.current = null;
    const mine = entries.find((e) => e.peak.id === peak.id);
    if (!mine && mapRef.current) {
      searchMarker.current = new mapboxgl.Marker({ element: peakMarkerElement(peak), anchor: "bottom" }).setLngLat([peak.lon, peak.lat]).addTo(mapRef.current);
    }
    fly(mine ?? { peak, ascents: [], first: 0, last: 0 });
  };
  const center: [number, number] = entries.length
    ? [entries.reduce((s, e) => s + e.peak.lon, 0) / entries.length, entries.reduce((s, e) => s + e.peak.lat, 0) / entries.length]
    : [0, 40];

  return (
    <div className="page wide globe-page">
      <TerrainMap
        fixedSatellite
        projection="globe"
        center={center}
        zoom={2.2}
        pitch={0}
        bearing={0}
        look={{ places: false }}
        style={{ position: "absolute", inset: 0, height: "100%" }}
        onReady={(map) => {
          mapRef.current = map;
          // El espacio: azul noche con estrellas que se apagan al acercarse (como la app)
          map.setFog({
            range: [1.5, 14],
            color: "rgb(220, 228, 238)",
            "high-color": "rgb(46, 104, 214)",
            "space-color": "rgb(5, 8, 20)",
            "star-intensity": ["interpolate", ["linear"], ["zoom"], 0, 0.6, 3, 0.35, 5, 0],
            "horizon-blend": ["interpolate", ["linear"], ["zoom"], 0, 0.04, 5, 0.06, 9, 0.1],
          });
          // Tus rutas, finas
          map.addSource("routes", {
            type: "geojson",
            data: {
              type: "FeatureCollection",
              features: (routes.data ?? []).map((r) => ({ type: "Feature", properties: {}, geometry: { type: "LineString", coordinates: r.points.map((p) => [p[1]!, p[0]!]) } })),
            },
          });
          map.addLayer({ id: "routes", type: "line", source: "routes", minzoom: 6, paint: { "line-color": ACCENT, "line-width": 2, "line-opacity": 0.8, "line-emissive-strength": 1 } });
          map.addSource("summits", {
            type: "geojson",
            cluster: true,
            clusterRadius: 46,
            clusterMaxZoom: 11,
            data: {
              type: "FeatureCollection",
              features: entries.map((e) => ({
                type: "Feature",
                properties: { id: e.peak.id, name: e.peak.nameEs ?? e.peak.name, ele: e.peak.ele ?? 0 },
                geometry: { type: "Point", coordinates: [e.peak.lon, e.peak.lat] },
              })),
            },
          });
          map.addLayer({
            id: "clusters",
            type: "circle",
            source: "summits",
            filter: ["has", "point_count"],
            paint: {
              "circle-color": ACCENT,
              "circle-radius": ["interpolate", ["linear"], ["get", "point_count"], 2, 14, 20, 22, 100, 30],
              "circle-stroke-width": 2,
              "circle-stroke-color": "#ffffff",
              "circle-emissive-strength": 1,
            },
          });
          map.addLayer({
            id: "cluster-count",
            type: "symbol",
            source: "summits",
            filter: ["has", "point_count"],
            layout: { "text-field": ["get", "point_count_abbreviated"], "text-size": 13, "text-font": ["DIN Pro Medium", "Arial Unicode MS Regular"] },
            paint: { "text-color": "#ffffff", "text-emissive-strength": 1 },
          });
          map.addLayer({
            id: "peaks",
            type: "circle",
            source: "summits",
            filter: ["!", ["has", "point_count"]],
            paint: { "circle-color": ACCENT, "circle-radius": 7, "circle-stroke-width": 2, "circle-stroke-color": "#ffffff", "circle-emissive-strength": 1 },
          });
          map.addLayer({
            id: "peak-names",
            type: "symbol",
            source: "summits",
            filter: ["!", ["has", "point_count"]],
            minzoom: 7,
            layout: { "text-field": ["get", "name"], "text-size": 13, "text-offset": [0, 1.3], "text-anchor": "top", "text-font": ["DIN Pro Medium", "Arial Unicode MS Regular"] },
            paint: { "text-color": "#ffffff", "text-halo-color": "rgba(0,0,0,0.6)", "text-halo-width": 1.4, "text-emissive-strength": 1 },
          });
          map.on("click", "clusters", (ev) => {
            const f = ev.features?.[0];
            if (!f) return;
            const source = map.getSource("summits") as GeoJSONSource;
            source.getClusterExpansionZoom(f.properties!.cluster_id, (err, zoom) => {
              if (err || zoom == null) return;
              map.easeTo({ center: (f.geometry as GeoJSON.Point).coordinates as [number, number], zoom: zoom + 0.5, duration: 900 });
            });
          });
          map.on("click", "peaks", (ev) => {
            const id = ev.features?.[0]?.properties?.id;
            const e = entries.find((x) => x.peak.id === id);
            if (e) fly(e);
          });
          for (const layer of ["clusters", "peaks"]) {
            map.on("mouseenter", layer, () => (map.getCanvas().style.cursor = "pointer"));
            map.on("mouseleave", layer, () => (map.getCanvas().style.cursor = ""));
          }
          // Un giro lento hasta que se toque
          let spinning = true;
          map.on("mousedown", () => (spinning = false));
          map.on("touchstart", () => (spinning = false));
          map.on("wheel", () => (spinning = false));
          const spin = () => {
            if (!spinning || !map.getContainer().isConnected) return;
            map.setCenter([map.getCenter().lng + 0.03, map.getCenter().lat]);
            requestAnimationFrame(spin);
          };
          requestAnimationFrame(spin);
        }}
      />

      <aside className="globe-panel card floating">
        <PeakSearch onPick={flyToFound} focusKey={focusSearch} />
        {selected ? (
          <div className="appear">
            <TrailPrefetch point={selected.peak} />
            <button
              className="btn ghost small"
              style={{ float: "right" }}
              onClick={() => {
                setSelected(null);
                searchMarker.current?.remove();
                searchMarker.current = null;
              }}
              aria-label="Cerrar"
            >
              <X size={16} />
            </button>
            <div className="eyebrow muted">{selected.peak.range ?? "Cima"}</div>
            <h2 style={{ fontSize: 22, fontWeight: 700 }}>{selected.peak.nameEs ?? selected.peak.name}</h2>
            <div className="hero-value num" style={{ fontSize: 34 }}>
              {selected.peak.ele != null ? `${fmtMeters(selected.peak.ele)} m` : "—"}
            </div>
            <p className="muted" style={{ marginTop: 6 }}>
              {selected.ascents.length
                ? `${plural(selected.ascents.length, "ascensión", "ascensiones")} · la última el ${fmtDateShort(selected.last)}`
                : "Aún no la has subido."}
            </p>
            <div className="row-actions" style={{ justifyContent: "flex-start", marginTop: 14 }}>
              <Link to={`/pico/${selected.peak.id}`} state={{ peak: selected.peak }} className="btn primary">
                Ver la ficha
              </Link>
              <Link to="/disenar" state={{ peak: selected.peak }} className="btn secondary">
                <RouteIcon size={15} /> Diseñar una ruta
              </Link>
            </div>
          </div>
        ) : (
          <>
            <Link to="/disenar" className="btn secondary small globe-design">
              <RouteIcon size={15} /> Diseñar una ruta
            </Link>
            <div className="eyebrow muted">Tu globo</div>
            <h2 style={{ fontSize: 22, fontWeight: 700 }}>{plural(entries.length, "cima", "cimas")}</h2>
            <div className="globe-list">
              {entries.map((e) => (
                <button key={e.peak.id} className="row-item link" onClick={() => fly(e)}>
                  <MountainSnow size={16} strokeWidth={1.5} className="accent" />
                  <span className="grow title" style={{ fontSize: 14 }}>
                    {e.peak.nameEs ?? e.peak.name}
                  </span>
                  <span className="num muted" style={{ fontSize: 13 }}>
                    {e.peak.ele != null ? fmtMeters(e.peak.ele) : ""}
                  </span>
                </button>
              ))}
            </div>
          </>
        )}
      </aside>
    </div>
  );
}
