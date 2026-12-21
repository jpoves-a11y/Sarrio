/**
 * Lector XML mínimo, por eventos (como XMLParser), para GPX y TCX. Funciona dentro de un Web Worker,
 * donde no hay DOMParser. Ignora comentarios, instrucciones y DOCTYPE; entiende CDATA y entidades.
 */
export interface SaxHandler {
  open(name: string, attrs: Record<string, string>): void;
  text(value: string): void;
  close(name: string): void;
}

const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'" };

export function decodeEntities(s: string): string {
  if (!s.includes("&")) return s;
  return s.replace(/&(#x[0-9a-fA-F]+|#\d+|\w+);/g, (m, e: string) => {
    if (e[0] === "#") {
      const code = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
      return Number.isFinite(code) ? String.fromCodePoint(code) : m;
    }
    return ENTITIES[e] ?? m;
  });
}

const ATTR = /([^\s=/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g;

/** Nombre sin prefijo de espacio de nombres (`gpxtpx:hr` → `hr`). */
export const localName = (name: string) => {
  const i = name.lastIndexOf(":");
  return i >= 0 ? name.slice(i + 1) : name;
};

export function sax(xml: string, h: SaxHandler): void {
  let i = 0;
  const n = xml.length;
  let depth = 0;
  let sawRoot = false;
  while (i < n) {
    const lt = xml.indexOf("<", i);
    if (lt < 0) {
      if (depth > 0) throw new Error("documento incompleto");
      h.text(decodeEntities(xml.slice(i)));
      break;
    }
    if (lt > i) h.text(decodeEntities(xml.slice(i, lt)));
    if (xml.startsWith("<!--", lt)) {
      const end = xml.indexOf("-->", lt + 4);
      if (end < 0) throw new Error("comentario sin cerrar");
      i = end + 3;
    } else if (xml.startsWith("<![CDATA[", lt)) {
      const end = xml.indexOf("]]>", lt + 9);
      if (end < 0) throw new Error("CDATA sin cerrar");
      h.text(xml.slice(lt + 9, end));
      i = end + 3;
    } else if (xml[lt + 1] === "?") {
      const end = xml.indexOf("?>", lt + 2);
      if (end < 0) throw new Error("instrucción sin cerrar");
      i = end + 2;
    } else if (xml[lt + 1] === "!") {
      const end = xml.indexOf(">", lt + 2);
      if (end < 0) throw new Error("DOCTYPE sin cerrar");
      i = end + 1;
    } else {
      const gt = xml.indexOf(">", lt + 1);
      if (gt < 0) throw new Error("etiqueta sin cerrar");
      const body = xml.slice(lt + 1, gt);
      i = gt + 1;
      if (body[0] === "/") {
        h.close(body.slice(1).trim());
        depth--;
        if (depth < 0) throw new Error("cierre sin apertura");
        continue;
      }
      const selfClosing = body.endsWith("/");
      const inner = selfClosing ? body.slice(0, -1) : body;
      const m = /^[^\s/>]+/.exec(inner);
      if (!m) throw new Error("etiqueta vacía");
      const name = m[0];
      const attrs: Record<string, string> = {};
      ATTR.lastIndex = name.length;
      for (let a; (a = ATTR.exec(inner)); ) attrs[a[1]!] = decodeEntities(a[2] ?? a[3] ?? "");
      if (depth === 0 && sawRoot) throw new Error("varias raíces");
      sawRoot = true;
      h.open(name, attrs);
      if (selfClosing) h.close(name);
      else depth++;
    }
  }
  if (depth !== 0) throw new Error("documento incompleto");
  if (!sawRoot) throw new Error("sin elementos");
}

/** Fechas ISO 8601 de GPX y TCX, con o sin fracción de segundo; null si no se entiende. */
export function parseISODate(value: string): number | undefined {
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})$/.test(value)) return undefined;
  const ms = Date.parse(value);
  return Number.isFinite(ms) ? ms : undefined;
}
