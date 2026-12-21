import type { TrackPoint } from "./types";

/**
 * Un GPX 1.1 con tus puntos, para llevar una ruta o una salida al reloj o a otra app.
 * `route: true` lo escribe como recorrido para seguir (sin horas).
 */
export function toGPX(o: { name: string; segments: TrackPoint[][]; type?: string; description?: string; withTimes?: boolean }): string {
  const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
  const fix = (v: number, d: number) => Number(v.toFixed(d)).toString();
  const segs = o.segments
    .filter((s) => s.length >= 2)
    .map(
      (seg) =>
        `    <trkseg>\n${seg
          .map((p) => {
            const ele = p.ele != null ? `<ele>${fix(p.ele, 1)}</ele>` : "";
            const time = o.withTimes && p.time != null ? `<time>${new Date(p.time).toISOString().replace(/\.\d{3}Z$/, "Z")}</time>` : "";
            return `      <trkpt lat="${fix(p.lat, 6)}" lon="${fix(p.lon, 6)}">${ele}${time}</trkpt>`;
          })
          .join("\n")}\n    </trkseg>`,
    )
    .join("\n");
  const desc = o.description ? `\n    <desc>${esc(o.description)}</desc>` : "";
  const type = o.type ? `\n    <type>${esc(o.type)}</type>` : "";
  return `<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="Sarrio" xmlns="http://www.topografix.com/GPX/1/1">
  <metadata><name>${esc(o.name)}</name></metadata>
  <trk>
    <name>${esc(o.name)}</name>${desc}${type}
${segs}
  </trk>
</gpx>
`;
}

/** Descarga un texto como archivo. */
export function downloadText(text: string, fileName: string, mime = "application/gpx+xml") {
  const url = URL.createObjectURL(new Blob([text], { type: mime }));
  const a = document.createElement("a");
  a.href = url;
  a.download = fileName;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

/** «Aneto por la normal» → «aneto-por-la-normal». */
export const slug = (s: string) =>
  s.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || "ruta";
