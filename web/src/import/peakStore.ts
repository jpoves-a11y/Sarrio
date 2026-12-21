import { boundingBox, expandBox, geohashCells } from "../kit/geo";
import type { Peak, TrackPoint } from "../kit/types";

/**
 * Picos para detectar cumbres en el navegador: los paquetes por celda de `GET /v1/peaks/pack/:cell`
 * (públicos), guardados en IndexedDB y renovados cuando `GET /v1/peaks/version` cambia.
 * Como `PeakPackStore` en la app, pero sin copia dentro: la web los pide la primera vez.
 */
const DB_NAME = "sarrio-peaks";
const STORE = "packs";

function openDB(): Promise<IDBDatabase | null> {
  if (typeof indexedDB === "undefined") return Promise.resolve(null);
  return new Promise((resolve) => {
    const req = indexedDB.open(DB_NAME, 1);
    req.onupgradeneeded = () => req.result.createObjectStore(STORE);
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => resolve(null);
    req.onblocked = () => resolve(null);
  });
}

function idbGet<T>(db: IDBDatabase, key: string): Promise<T | undefined> {
  return new Promise((resolve) => {
    const req = db.transaction(STORE, "readonly").objectStore(STORE).get(key);
    req.onsuccess = () => resolve(req.result as T | undefined);
    req.onerror = () => resolve(undefined);
  });
}

function idbPut(db: IDBDatabase, key: string, value: unknown): Promise<void> {
  return new Promise((resolve) => {
    const tx = db.transaction(STORE, "readwrite");
    tx.objectStore(STORE).put(value, key);
    tx.oncomplete = () => resolve();
    tx.onerror = () => resolve();
  });
}

type Stored = { version: number | null; peaks: Peak[] };

export class PeakStore {
  private memory = new Map<string, Promise<Peak[]>>();
  private db: Promise<IDBDatabase | null> = openDB();
  private version: Promise<number | null>;

  constructor(private readonly fetcher: typeof fetch = fetch.bind(globalThis)) {
    this.version = this.fetcher("/v1/peaks/version")
      .then((r) => (r.ok ? (r.json() as Promise<{ version: number | null }>) : { version: null }))
      .then((b) => b.version)
      .catch(() => null);
  }

  /** Picos que pueden estar en la ruta: las celdas de su caja ampliada 200 m (como la app). */
  async candidates(track: TrackPoint[]): Promise<Peak[]> {
    const raw = boundingBox(track);
    if (!raw) return [];
    const cells = [...geohashCells(expandBox(raw, 200), 4)];
    return (await Promise.all(cells.map((c) => this.peaks(c)))).flat();
  }

  peaks(cell: string): Promise<Peak[]> {
    let p = this.memory.get(cell);
    if (!p) {
      p = this.load(cell);
      this.memory.set(cell, p);
      // Si falla (sin red), que se pueda reintentar
      p.catch(() => this.memory.delete(cell));
    }
    return p;
  }

  private async load(cell: string): Promise<Peak[]> {
    const [db, version] = await Promise.all([this.db, this.version]);
    if (db) {
      const stored = await idbGet<Stored>(db, cell);
      if (stored && (version == null || stored.version === version)) return stored.peaks;
    }
    const res = await this.fetcher(`/v1/peaks/pack/${cell}`);
    if (!res.ok) throw new Error(`peaks ${res.status}`);
    const body = (await res.json()) as { peaks: Peak[] };
    if (db) await idbPut(db, cell, { version, peaks: body.peaks } satisfies Stored);
    return body.peaks;
  }
}

let shared: PeakStore | null = null;
/** Un `PeakStore` para la página (los mapas piden los picos del entorno). */
export const sharedPeakStore = () => (shared ??= new PeakStore());
