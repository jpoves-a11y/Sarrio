/**
 * La web de Sarrio (web/dist) va dentro del propio Worker en un solo archivo binario
 * (`.web/bundle.bin`, lo genera `scripts/bundle-web.mjs` al desplegar), en lugar de como Static
 * Assets: así se despliega igual desde cualquier sitio con un solo `wrangler deploy`, también
 * desde entornos que no pueden usar la subida de archivos de Cloudflare.
 *
 * Formato: 4 bytes (little endian) con la longitud de una cabecera JSON
 * `{ "files": { "/ruta": [inicio, longitud] } }` y, detrás, el contenido de los archivos.
 */
export interface WebBundle {
  files: Map<string, { offset: number; length: number }>;
  data: Uint8Array;
}

export function parseWebBundle(buffer: ArrayBuffer): WebBundle {
  const bytes = new Uint8Array(buffer);
  const headerLength = new DataView(buffer).getUint32(0, true);
  const header = JSON.parse(new TextDecoder().decode(bytes.subarray(4, 4 + headerLength))) as { files: Record<string, [number, number]> };
  const data = bytes.subarray(4 + headerLength);
  return { files: new Map(Object.entries(header.files).map(([path, [offset, length]]) => [path, { offset, length }])), data };
}

const TYPES: Record<string, string> = {
  html: "text/html; charset=utf-8",
  js: "text/javascript; charset=utf-8",
  css: "text/css; charset=utf-8",
  json: "application/json",
  svg: "image/svg+xml",
  png: "image/png",
  jpg: "image/jpeg",
  ico: "image/x-icon",
  ttf: "font/ttf",
  woff2: "font/woff2",
  txt: "text/plain; charset=utf-8",
  webmanifest: "application/manifest+json",
};

/** Rutas que son de la API: nunca las responde la web. */
export const isApiPath = (path: string) => path === "/health" || path.startsWith("/v1/") || path === "/v1" || path.startsWith("/avatars/");

/**
 * Un archivo de la web o, para cualquier otra ruta sin extensión, `index.html` (la web es una SPA).
 * `null` si no le toca a la web (la API, otros métodos o un archivo que no existe).
 */
export function webResponse(bundle: WebBundle, request: Request): Response | null {
  if (request.method !== "GET" && request.method !== "HEAD") return null;
  const path = decodeURIComponent(new URL(request.url).pathname);
  if (isApiPath(path)) return null;
  let file = bundle.files.get(path);
  let name = path;
  if (!file) {
    // Un archivo que no existe da 404; una ruta de la web (`/u/lucia.pena` incluida), la página
    const ext = path.slice(path.lastIndexOf(".") + 1).toLowerCase();
    if (path.includes(".") && (ext in TYPES || ext === "map")) return null;
    file = bundle.files.get("/index.html");
    name = "/index.html";
    if (!file) return null;
  }
  const ext = name.slice(name.lastIndexOf(".") + 1).toLowerCase();
  // Los archivos con huella en el nombre no cambian nunca; la página, que se revalide en cada visita
  const immutable = name.startsWith("/assets/");
  const headers = {
    "Content-Type": TYPES[ext] ?? "application/octet-stream",
    "Cache-Control": immutable ? "public, max-age=31536000, immutable" : "no-cache",
    "X-Content-Type-Options": "nosniff",
  };
  const body = request.method === "HEAD" ? null : bundle.data.slice(file.offset, file.offset + file.length);
  return new Response(body, { status: 200, headers });
}
