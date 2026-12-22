import type { FromWorker, LoadingPhase, Requests, RequestType, ToWorker } from "./protocol";

/** El motor del diseñador desde la página: cada petición es una promesa; el progreso de carga llega aparte. */
export class DesignerClient {
  private worker = new Worker(new URL("./designer.worker.ts", import.meta.url), { type: "module" });
  private next = 1;
  private pending = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void }>();
  onProgress: (p: LoadingPhase) => void = () => {};

  constructor() {
    this.worker.onmessage = (e: MessageEvent<FromWorker>) => {
      const m = e.data;
      if ("progress" in m) {
        this.onProgress(m.progress);
        return;
      }
      const p = this.pending.get(m.id);
      if (!p) return;
      this.pending.delete(m.id);
      if (m.ok) p.resolve(m.result);
      else p.reject(new Error(m.error));
    };
  }

  call<K extends RequestType>(type: K, ...args: Parameters<Requests[K]>): Promise<ReturnType<Requests[K]>> {
    const id = this.next++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject });
      this.worker.postMessage({ id, type, args } satisfies ToWorker);
    });
  }

  /** ¿Tiene algo en marcha? (una descarga que vale la pena no tirar) */
  get busy() {
    return this.pending.size > 0;
  }

  dispose() {
    this.worker.terminate();
    for (const p of this.pending.values()) p.reject(new Error("Cerrado"));
    this.pending.clear();
  }
}

// ---------------------------------------------------------------------------
// Precarga de senderos (ficha de un pico, Globo)
// ---------------------------------------------------------------------------

let prefetcher: DesignerClient | null = null;
let releaseTimer: ReturnType<typeof setTimeout> | null = null;
const prefetched = new Set<string>();

/**
 * Pide en segundo plano los senderos y el relieve a 6 km de un punto (lo que pedirá el diseñador
 * para buscar rutas hasta él). Una vez por zona y sesión; con el ahorro de datos, nada.
 */
export function prefetchTrails(point: { lat: number; lon: number }, zoneKey: string) {
  if ((navigator as Navigator & { connection?: { saveData?: boolean } }).connection?.saveData) return;
  if (prefetched.has(zoneKey)) return;
  prefetched.add(zoneKey);
  if (releaseTimer) clearTimeout(releaseTimer);
  prefetcher ??= new DesignerClient();
  const client = prefetcher;
  void client
    .call("prefetch", [point], 6_000)
    .catch(() => prefetched.delete(zoneKey))
    .finally(() => {
      // Si nadie lo adopta en un rato, fuera
      if (prefetcher === client) releaseTimer = setTimeout(() => {
        if (prefetcher === client) {
          client.dispose();
          prefetcher = null;
        }
      }, 60_000);
    });
}

/** El diseñador se queda con el motor de la precarga (si la hay): lo que esté bajando lo aprovecha. */
export function adoptPrefetcher(): DesignerClient | null {
  const client = prefetcher;
  prefetcher = null;
  if (releaseTimer) clearTimeout(releaseTimer);
  return client;
}

/**
 * Un diseñador que se cierra con el motor aún descargando (p. ej., al montar y desmontar la página
 * enseguida): el motor vuelve a quedar libre para el siguiente, en vez de tirar la descarga.
 */
export function releaseEngine(client: DesignerClient) {
  client.onProgress = () => {};
  if (!client.busy || prefetcher) return client.dispose();
  prefetcher = client;
  if (releaseTimer) clearTimeout(releaseTimer);
  releaseTimer = setTimeout(() => {
    if (prefetcher === client) {
      client.dispose();
      prefetcher = null;
    }
  }, 60_000);
}
