import { describe, expect, it } from "vitest";
import { isApiPath, parseWebBundle, webResponse } from "../src/lib/webBundle";

/** Un paquete pequeño con el mismo formato que genera scripts/bundle-web.mjs. */
function bundle(files: Record<string, string>): ArrayBuffer {
  const enc = new TextEncoder();
  const header: { files: Record<string, [number, number]> } = { files: {} };
  const parts: Uint8Array[] = [];
  let offset = 0;
  for (const [path, body] of Object.entries(files)) {
    const data = enc.encode(body);
    header.files[path] = [offset, data.length];
    parts.push(data);
    offset += data.length;
  }
  const json = enc.encode(JSON.stringify(header));
  const out = new Uint8Array(4 + json.length + offset);
  new DataView(out.buffer).setUint32(0, json.length, true);
  out.set(json, 4);
  let p = 4 + json.length;
  for (const part of parts) {
    out.set(part, p);
    p += part.length;
  }
  return out.buffer;
}

const web = parseWebBundle(bundle({ "/index.html": "<!doctype html>Sarrio", "/assets/app-1a2b.js": "console.log(1)", "/fonts/Geist.ttf": "ttf" }));
const get = (path: string, method = "GET") => webResponse(web, new Request(`https://sarrio.test${path}`, { method }));

describe("la web dentro del Worker", () => {
  it("sirve los archivos con su tipo y caché", async () => {
    const js = get("/assets/app-1a2b.js")!;
    expect(js.headers.get("Content-Type")).toBe("text/javascript; charset=utf-8");
    expect(js.headers.get("Cache-Control")).toContain("immutable");
    expect(await js.text()).toBe("console.log(1)");
    expect(get("/fonts/Geist.ttf")!.headers.get("Content-Type")).toBe("font/ttf");
  });

  it("las rutas de la web dan la página y los archivos que no existen, 404 (de la API)", async () => {
    for (const path of ["/", "/cumbres", "/actividad/abc", "/u/lucia.pena"]) {
      const res = get(path)!;
      expect(res.headers.get("Content-Type")).toBe("text/html; charset=utf-8");
      expect(res.headers.get("Cache-Control")).toBe("no-cache");
      expect(await res.text()).toContain("Sarrio");
    }
    expect(get("/assets/no-existe.js")).toBeNull();
  });

  it("no toca la API ni otros métodos", () => {
    expect(get("/v1/me")).toBeNull();
    expect(get("/health")).toBeNull();
    expect(get("/avatars/u/k.jpg")).toBeNull();
    expect(get("/cumbres", "POST")).toBeNull();
    expect(isApiPath("/v1")).toBe(true);
    expect(isApiPath("/vista")).toBe(false);
  });

  it("HEAD sin cuerpo", async () => {
    const res = get("/index.html", "HEAD")!;
    expect(res.status).toBe(200);
    expect(await res.text()).toBe("");
  });
});
