import mapboxgl from "mapbox-gl";
import "mapbox-gl/dist/mapbox-gl.css";
import { api } from "../api/api";

/** El token de Mapbox de la web (restringido a su URL), pedido una vez a `GET /v1/config`. */
let tokenPromise: Promise<string | null> | null = null;

export function mapboxToken(): Promise<string | null> {
  if (!tokenPromise) {
    const fromBuild = import.meta.env.VITE_MAPBOX_TOKEN as string | undefined;
    tokenPromise = fromBuild
      ? Promise.resolve(fromBuild)
      : api.config().then(
          (c) => c.mapboxToken,
          () => {
            tokenPromise = null;
            return null;
          },
        );
  }
  return tokenPromise;
}

export const ACCENT = "#e66a29";

/** Satélite estándar de Mapbox (el mismo que la app) sin etiquetas que distraigan. */
export const SATELLITE_STYLE = "mapbox://styles/mapbox/standard-satellite";

export interface LookOptions {
  /** Etiquetas de lugares (pueblos, picos del mapa base). */
  places?: boolean;
  exaggeration?: number;
}

/** Relieve 3D, bruma hacia el horizonte y sombreado, como `MapLook` en la app. */
export function applyMountainLook(map: mapboxgl.Map, { places = true, exaggeration = 1.3 }: LookOptions = {}) {
  const config: Record<string, unknown> = {
    showPointOfInterestLabels: false,
    showTransitLabels: false,
    showRoadLabels: false,
    showPlaceLabels: places,
  };
  for (const [key, value] of Object.entries(config)) {
    try {
      map.setConfigProperty("basemap", key, value);
    } catch {
      // Estilos sin esa opción
    }
  }
  if (!map.getSource("mapbox-dem")) {
    map.addSource("mapbox-dem", { type: "raster-dem", url: "mapbox://mapbox.mapbox-terrain-dem-v1", tileSize: 512, maxzoom: 14 });
  }
  map.setTerrain({ source: "mapbox-dem", exaggeration });
  map.setFog({
    range: [1.5, 14],
    "horizon-blend": 0.08,
    color: "rgb(220, 228, 238)",
    "high-color": "rgb(80, 130, 200)",
    "space-color": "rgb(5, 8, 20)",
    "star-intensity": 0,
  });
}

export { mapboxgl };
