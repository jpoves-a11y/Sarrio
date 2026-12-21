import { useSyncExternalStore } from "react";

/**
 * El aspecto de los mapas, como «Ajustes del mapa» en la app (`MapLook.swift`): satélite (por
 * defecto), topográfico o relieve, y curvas de nivel y senderos encima (apagados por defecto).
 * Se recuerda en el navegador.
 */
export type MapLookKind = "satellite" | "topo" | "relief";

export interface MapLookState {
  kind: MapLookKind;
  contours: boolean;
  trails: boolean;
}

export const MAP_LOOK_TITLES: Record<MapLookKind, string> = { satellite: "Satélite", topo: "Topográfico", relief: "Relieve" };

export const STYLE_URLS: Record<MapLookKind, string> = {
  satellite: "mapbox://styles/mapbox/standard-satellite",
  topo: "mapbox://styles/mapbox/outdoors-v12",
  relief: "mapbox://styles/mapbox/standard",
};

/** Estilos de la familia Standard (luz del sol y configuración del mapa base). */
export const isStandard = (kind: MapLookKind) => kind !== "topo";

const KEY = "sarrio.mapLook";
const defaults: MapLookState = { kind: "satellite", contours: false, trails: false };

function read(): MapLookState {
  try {
    const raw = localStorage.getItem(KEY);
    if (!raw) return defaults;
    const v = JSON.parse(raw) as Partial<MapLookState>;
    return { kind: v.kind && v.kind in STYLE_URLS ? v.kind : "satellite", contours: !!v.contours, trails: !!v.trails };
  } catch {
    return defaults;
  }
}

let state = typeof localStorage === "undefined" ? defaults : read();
const listeners = new Set<() => void>();

export const mapLook = {
  get: () => state,
  set(patch: Partial<MapLookState>) {
    state = { ...state, ...patch };
    try {
      localStorage.setItem(KEY, JSON.stringify(state));
    } catch {
      // sin almacenamiento
    }
    listeners.forEach((l) => l());
  },
  subscribe(l: () => void) {
    listeners.add(l);
    return () => listeners.delete(l);
  },
};

export const useMapLook = () => useSyncExternalStore(mapLook.subscribe, mapLook.get);
