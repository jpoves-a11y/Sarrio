import type { ReplayCamera } from "../kit/replay/director";

/** Campo de visión vertical de Mapbox GL (36,87°). */
const FOV = 0.6435011087932844;

/**
 * Centro, zoom, inclinación y rumbo de Mapbox para una cámara del vuelo a `distance` metros del
 * centro, en un mapa de `height` píxeles de alto.
 */
export function flightCamera(height: number, camera: ReplayCamera) {
  const metersPerPixelAtZoom0 = (40_075_016.686 * Math.cos((camera.center.lat * Math.PI) / 180)) / 512;
  const cameraToCenterPx = (0.5 / Math.tan(FOV / 2)) * height;
  const zoom = Math.log2((cameraToCenterPx * metersPerPixelAtZoom0) / Math.max(1, camera.distance));
  const bearing = ((camera.heading % 360) + 360) % 360;
  return { center: [camera.center.lon, camera.center.lat] as [number, number], zoom: Math.max(0, Math.min(17, zoom)), pitch: Math.min(80, camera.pitch), bearing };
}
