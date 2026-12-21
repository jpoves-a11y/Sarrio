import { useSyncExternalStore } from "react";
import { session } from "../auth/session";
import type { FromWorker, ImportInput, ItemResult } from "./protocol";

/**
 * Estado de la importación en curso. Vive fuera de las páginas: se puede seguir navegando por la
 * web mientras sube (la barra lateral enseña el progreso).
 */
export interface ImportState {
  phase: "idle" | "reading" | "running" | "done" | "error";
  total: number;
  processed: number;
  isExport: boolean;
  current: string | null;
  items: ItemResult[];
  error: { kind: string; message: string } | null;
  cancelled: boolean;
  startedAt: number | null;
  /** Nombre de lo que se importa (el ZIP o la carpeta). */
  label: string | null;
}

const initial: ImportState = {
  phase: "idle",
  total: 0,
  processed: 0,
  isExport: true,
  current: null,
  items: [],
  error: null,
  cancelled: false,
  startedAt: null,
  label: null,
};

let state: ImportState = initial;
let worker: Worker | null = null;
const listeners = new Set<() => void>();

function set(patch: Partial<ImportState>) {
  state = { ...state, ...patch };
  listeners.forEach((l) => l());
}

function onMessage(m: FromWorker) {
  switch (m.type) {
    case "reading":
      set({ phase: "reading" });
      break;
    case "begin":
      set({ phase: "running", total: m.total, isExport: m.isExport, startedAt: Date.now() });
      break;
    case "current":
      set({ current: m.title });
      break;
    case "item":
      set({ items: [...state.items, m.result], processed: state.processed + 1 });
      break;
    case "done":
      set({ phase: "done", current: null, cancelled: m.cancelled });
      stop();
      break;
    case "error":
      set({ phase: "error", current: null, error: { kind: m.kind, message: m.message } });
      if (m.kind === "unauthorized") session.signOut();
      stop();
      break;
  }
}

function stop() {
  worker?.terminate();
  worker = null;
}

function beforeUnload(e: BeforeUnloadEvent) {
  if (state.phase === "reading" || state.phase === "running") e.preventDefault();
}
if (typeof window !== "undefined") window.addEventListener("beforeunload", beforeUnload);

export const importStore = {
  get: () => state,
  isActive: () => state.phase === "reading" || state.phase === "running",
  start(input: ImportInput, label: string) {
    const token = session.token();
    if (!token || importStore.isActive()) return;
    stop();
    state = { ...initial, phase: "reading", label };
    listeners.forEach((l) => l());
    worker = new Worker(new URL("./import.worker.ts", import.meta.url), { type: "module" });
    worker.onmessage = (e: MessageEvent<FromWorker>) => onMessage(e.data);
    worker.onerror = (e) => {
      set({ phase: "error", error: { kind: "other", message: e.message || "Error al importar." } });
      stop();
    };
    worker.postMessage({ type: "start", input, token });
  },
  cancel() {
    worker?.postMessage({ type: "cancel" });
  },
  reset() {
    if (importStore.isActive()) return;
    state = initial;
    listeners.forEach((l) => l());
  },
  subscribe(l: () => void) {
    listeners.add(l);
    return () => listeners.delete(l);
  },
};

export const useImport = () => useSyncExternalStore(importStore.subscribe, importStore.get);

/** Resumen para la pantalla final. */
export function summarize(items: ItemResult[]) {
  const created = items.filter((i) => i.status === "new");
  const peaks = new Map<number, { peak: ItemResult["ascents"][number]["peak"]; count: number; first: number }>();
  for (const item of created) {
    for (const a of item.ascents) {
      const e = peaks.get(a.peak.id);
      if (e) {
        e.count++;
        e.first = Math.min(e.first, a.summitedAt);
      } else peaks.set(a.peak.id, { peak: a.peak, count: 1, first: a.summitedAt });
    }
  }
  const badges = new Map(created.flatMap((i) => i.newBadges).map((b) => [b.id, b]));
  return {
    created: created.length,
    existing: items.filter((i) => i.status === "existing").length,
    notMountain: items.filter((i) => i.status === "notMountain").length,
    failed: items.filter((i) => i.status === "failed").length,
    planned: items.filter((i) => i.status === "planned").length,
    ascents: created.reduce((s, i) => s + i.ascents.length, 0),
    peaks: [...peaks.values()].sort((a, b) => (b.peak.ele ?? 0) - (a.peak.ele ?? 0)),
    badges: [...badges.values()],
  };
}
