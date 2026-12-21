/**
 * Nombres y colores del terreno de una ruta diseñada (`WayKind`, `Surface`, `TrailDifficulty` y
 * `TrailPlace.Kind` de SarrioKit, con los colores de `DesignerColors.swift`): los mismos en el mapa
 * del diseñador y en las barras de la ficha de una ruta.
 */

export type WayKind = "path" | "track" | "lane" | "road" | "steps" | "viaFerrata" | "offTrail";
export type Surface = "paved" | "gravel" | "dirt" | "grass" | "rock" | "unknown";
export type PlaceKind = "parking" | "trailhead" | "water" | "hut" | "wildernessHut" | "shelter" | "viewpoint";

export const WAY_KINDS: Record<WayKind, { title: string; color: string }> = {
  path: { title: "Sendero", color: "#548f5c" },
  track: { title: "Pista", color: "#a8824f" },
  lane: { title: "Camino o calle", color: "#858fa1" },
  road: { title: "Carretera", color: "#5c5e6b" },
  steps: { title: "Escaleras", color: "#8c66a8" },
  viaFerrata: { title: "Vía ferrata", color: "#c7383d" },
  offTrail: { title: "Campo a través", color: "#e0a82e" },
};

export const SURFACES: Record<Surface, { title: string; color: string }> = {
  paved: { title: "Asfalto o pavimento", color: "#6b7385" },
  gravel: { title: "Grava o compactado", color: "#bfa373" },
  dirt: { title: "Tierra", color: "#946642" },
  grass: { title: "Hierba", color: "#66a857" },
  rock: { title: "Roca o pedrera", color: "#9e9994" },
  unknown: { title: "Sin datos", color: "#c7c7cc" },
};

/** Dificultad SAC: 1…6 (T1…T6). */
export const DIFFICULTIES: Record<number, { code: string; title: string; color: string }> = {
  1: { code: "T1", title: "Senderismo", color: "#66ad61" },
  2: { code: "T2", title: "Senderismo de montaña", color: "#c7bd47" },
  3: { code: "T3", title: "Montaña exigente", color: "#f09433" },
  4: { code: "T4", title: "Alpinismo: pasos con manos", color: "#e04d2e" },
  5: { code: "T5", title: "Alpinismo exigente", color: "#a81f29" },
  6: { code: "T6", title: "Alpinismo difícil, escalada", color: "#401a1f" },
};
export const NO_DIFFICULTY = { code: "Sin dato", title: "Sin dato", color: "#c7c7cc" };

export const PLACE_KINDS: Record<PlaceKind, string> = {
  parking: "Aparcamiento",
  trailhead: "Inicio de sendero",
  water: "Fuente",
  hut: "Refugio guardado",
  wildernessHut: "Refugio libre",
  shelter: "Abrigo",
  viewpoint: "Mirador",
};

/** Rojo de los caminos privados (en el mapa y en los avisos). */
export const RESTRICTED_COLOR = "#e34245";

/** «850 m», «3,4 km» (`RouteFormat.distance`). */
export function routeDistance(meters: number): string {
  if (meters < 1000) return `${Math.round(meters / 10) * 10} m`;
  const km = meters / 1000;
  return km < 100 ? `${km.toFixed(1).replace(".", ",")} km` : `${Math.round(km)} km`;
}

/** Lo que guarda una ruta diseñada (`RouteStats`), tal como llega de la API. */
export interface RouteStats {
  distance: number;
  gain: number;
  loss: number;
  minElevation?: number | null;
  maxElevation?: number | null;
  duration: number;
  kinds: Record<string, number>;
  surfaces: Record<string, number>;
  difficulties: Record<string, number>;
  slopes: Record<string, number>;
  privateMeters: number;
  offTrailMeters: number;
  roadMeters: number;
  poorlyMarkedMeters: number;
  markedRoutes: Record<string, number>;
  warnings: string[];
  places: { kind: string; name?: string | null; km: number }[];
  ending?: string | null;
  profile?: unknown;
}
