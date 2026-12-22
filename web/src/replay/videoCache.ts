/**
 * Los últimos vídeos creados (como `VideoCache` en la app): volver a compartir el mismo vuelo, con el
 * mismo formato, aspecto del mapa y velocidad, es al momento. Se guardan los 5 últimos en IndexedDB.
 */
export interface CachedVideo {
  key: string;
  blob: Blob;
  mime: string;
  extension: "mp4" | "webm";
  seconds: number;
  took: number;
  savedAt: number;
}

const KEEP = 5;
let dbPromise: Promise<IDBDatabase> | null = null;

function db(): Promise<IDBDatabase> {
  return (dbPromise ??= new Promise((resolve, reject) => {
    const req = indexedDB.open("sarrio-videos", 1);
    req.onupgradeneeded = () => req.result.createObjectStore("videos", { keyPath: "key" });
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => {
      dbPromise = null;
      reject(req.error);
    };
  }));
}

function run<T>(mode: IDBTransactionMode, fn: (s: IDBObjectStore) => IDBRequest<T> | void): Promise<T | undefined> {
  return db().then(
    (d) =>
      new Promise((resolve, reject) => {
        const t = d.transaction("videos", mode);
        const req = fn(t.objectStore("videos"));
        t.oncomplete = () => resolve(req ? req.result : undefined);
        t.onerror = () => reject(t.error);
      }),
  );
}

export async function cachedVideo(key: string): Promise<CachedVideo | null> {
  try {
    return (await run<CachedVideo>("readonly", (s) => s.get(key) as IDBRequest<CachedVideo>)) ?? null;
  } catch {
    return null;
  }
}

export async function saveVideo(video: Omit<CachedVideo, "savedAt">): Promise<void> {
  try {
    await run("readwrite", (s) => void s.put({ ...video, savedAt: Date.now() } satisfies CachedVideo));
    // Solo los últimos
    const all = (await run<CachedVideo[]>("readonly", (s) => s.getAll() as IDBRequest<CachedVideo[]>)) ?? [];
    const old = all.sort((a, b) => b.savedAt - a.savedAt).slice(KEEP);
    if (old.length) await run("readwrite", (s) => old.forEach((v) => s.delete(v.key)));
  } catch {
    // Sin IndexedDB (modo privado): no se guarda
  }
}
