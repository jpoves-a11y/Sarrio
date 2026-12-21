import { parseFIT } from "./fit";
import { parseGPX } from "./gpx";
import { parseTCX } from "./tcx";
import { TrackParseError, type ParsedTrack } from "./types";

export type TrackFileFormat = "gpx" | "fit" | "tcx";

export function formatFromExtension(ext: string): TrackFileFormat | null {
  const e = ext.toLowerCase();
  return e === "gpx" || e === "fit" || e === "tcx" ? e : null;
}

/** Formato por el contenido (archivos sin extensión). */
export function sniffFormat(data: Uint8Array): TrackFileFormat | null {
  if (data.length >= 12 && data[8] === 0x2e && data[9] === 0x46 && data[10] === 0x49 && data[11] === 0x54) return "fit";
  const head = new TextDecoder().decode(data.subarray(0, 1024));
  if (head.includes("<gpx")) return "gpx";
  if (head.includes("<TrainingCenterDatabase")) return "tcx";
  return null;
}

export function parseTrackFile(data: Uint8Array, format?: TrackFileFormat | null): ParsedTrack {
  const f = format ?? sniffFormat(data);
  if (!f) throw new TrackParseError("unsupportedFormat", "desconocido");
  if (f === "fit") return parseFIT(data);
  const xml = new TextDecoder().decode(data);
  return f === "gpx" ? parseGPX(xml) : parseTCX(xml);
}

/**
 * Huella estable del archivo (FNV-1a de 64 bits) y su tamaño, igual que `TrackFile.fingerprint`
 * en la app: así el mismo archivo subido desde el iPhone o desde la web no se duplica.
 */
export function fingerprint(data: Uint8Array): string {
  // Dos mitades de 32 bits para no usar BigInt en el bucle (es mucho más rápido)
  let hi = 0xcbf29ce4;
  let lo = 0x84222325;
  for (let k = 0; k < data.length; k++) {
    lo = (lo ^ data[k]!) >>> 0;
    // × 0x100000001b3 = × (2^40 + 0x1b3), en 64 bits
    const loMul = lo * 0x1b3;
    const carry = Math.floor(loMul / 0x100000000);
    const newLo = loMul >>> 0;
    const newHi = (hi * 0x1b3 + carry + ((lo << 8) >>> 0)) >>> 0;
    hi = newHi;
    lo = newLo;
  }
  return hi.toString(16).padStart(8, "0") + lo.toString(16).padStart(8, "0") + `-${data.length}`;
}
