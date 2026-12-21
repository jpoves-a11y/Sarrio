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

  dispose() {
    this.worker.terminate();
    for (const p of this.pending.values()) p.reject(new Error("Cerrado"));
    this.pending.clear();
  }
}
