import mapboxgl from "mapbox-gl";
import "mapbox-gl/dist/mapbox-gl.css";
import { api } from "../api/api";
import { isStandard, type MapLookState } from "./mapLook";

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

/**
 * Ajustes de Mapbox para cargar antes (una vez):
 * - hasta 48 imágenes a la vez (satélite y relieve; Mapbox trae 16 y su servidor va por HTTP/2);
 * - los trabajadores de Mapbox creados ya, antes del primer mapa (`prewarm`);
 * - su caché en el navegador (Cache Storage `mapbox-tiles`) con hasta 4.000 teselas en vez de 500,
 *   para que lo ya visto siga ahí al volver o al recargar. Mapbox solo guarda cada tesela lo que
 *   dicen sus cabeceras (12 h) y después la vuelve a pedir: más no se puede guardar.
 */
let tuned = false;
export function tuneMapbox(map?: mapboxgl.Map) {
  if (!tuned) {
    tuned = true;
    try {
      (mapboxgl as unknown as { maxParallelImageRequests: number }).maxParallelImageRequests = 48;
    } catch {
      // Versión sin el ajuste
    }
    try {
      mapboxgl.prewarm();
    } catch {
      // Sin trabajadores precalentados: se crean con el primer mapa
    }
  }
  if (map && !cacheLimitSet) {
    cacheLimitSet = true;
    try {
      (map as unknown as { _setCacheLimits?: (limit: number, check: number) => void })._setCacheLimits?.(4000, 100);
    } catch {
      // Con el límite de siempre
    }
  }
}
let cacheLimitSet = false;
tuneMapbox();

export const ACCENT = "#e66a29";

/** Satélite estándar de Mapbox (el mismo que la app) sin etiquetas que distraigan. */
export const SATELLITE_STYLE = "mapbox://styles/mapbox/standard-satellite";

export interface LookOptions {
  /** Etiquetas de lugares (pueblos, picos del mapa base). */
  places?: boolean;
  exaggeration?: number;
  /** El aspecto elegido (estilo, curvas de nivel y senderos). */
  look?: MapLookState;
  /** Luz de Mapbox Standard («dawn», «day», «dusk», «night»), p. ej. la de la hora de la salida. */
  lightPreset?: string;
}

/** Relieve 3D, bruma hacia el horizonte y sombreado, como `MapDecor` en la app. */
export function applyMountainLook(map: mapboxgl.Map, { places = true, exaggeration = 1.3, look, lightPreset }: LookOptions = {}) {
  const standard = !look || isStandard(look.kind);
  const config: Record<string, unknown> = {
    showPointOfInterestLabels: false,
    showTransitLabels: false,
    showRoadLabels: false,
    showPlaceLabels: places,
  };
  if (lightPreset) config.lightPreset = lightPreset;
  if (standard) {
    for (const [key, value] of Object.entries(config)) {
      try {
        map.setConfigProperty("basemap", key, value);
      } catch {
        // Estilos sin esa opción
      }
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
  if (look?.contours) addContours(map, look.kind === "satellite");
  if (look?.trails) addTrails(map);
}

/** Curvas de nivel (cada 10 m, más marcadas cada 100 m), finas: blancas sobre el satélite. */
function addContours(map: mapboxgl.Map, onPhoto: boolean) {
  if (map.getSource("sarrio-contours")) return;
  map.addSource("sarrio-contours", { type: "vector", url: "mapbox://mapbox.mapbox-terrain-v2" });
  const color = onPhoto ? "rgba(255,255,255,0.55)" : "rgba(120,90,60,0.55)";
  map.addLayer({
    id: "sarrio-contours",
    type: "line",
    source: "sarrio-contours",
    "source-layer": "contour",
    minzoom: 11,
    paint: {
      "line-color": color,
      "line-width": ["case", ["==", ["%", ["get", "ele"], 100], 0], 1.1, 0.5],
      "line-opacity": ["interpolate", ["linear"], ["zoom"], 11, 0, 12, 1],
      "line-emissive-strength": 1,
    },
  });
}

/** Senderos y pistas de OpenStreetMap, discontinuos, para leerlos sobre cualquier mapa. */
function addTrails(map: mapboxgl.Map) {
  if (map.getSource("sarrio-trails")) return;
  map.addSource("sarrio-trails", { type: "vector", url: "mapbox://mapbox.mapbox-streets-v8" });
  map.addLayer({
    id: "sarrio-trails",
    type: "line",
    source: "sarrio-trails",
    "source-layer": "road",
    minzoom: 11,
    filter: ["match", ["get", "class"], ["path", "track"], true, false],
    paint: {
      "line-color": "#fff3c4",
      "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.6, 16, 2],
      "line-dasharray": [2, 1.5],
      "line-opacity": 0.85,
      "line-emissive-strength": 1,
    },
  });
}

export { mapboxgl };
