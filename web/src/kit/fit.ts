import { sportFromFit } from "./sport";
import { emptyClues, TrackParseError, type ParsedTrack, type SportType, type TrackClues, type TrackPoint } from "./types";

/**
 * Lector mínimo de FIT (port de `FITParser.swift`): mensajes `record` (posición, altitud, hora) y el
 * deporte de `session`. Cabeceras de 12 y 14 bytes, ambos órdenes de bytes, hora comprimida, campos
 * de desarrollador y archivos encadenados.
 */
const FIT_EPOCH_OFFSET_S = 631_065_600;
const SEMICIRCLE = 180 / 2_147_483_648;
const MSG_FILE_ID = 0;
const MSG_SESSION = 18;
const MSG_RECORD = 20;

interface State {
  sport?: SportType;
  clues: TrackClues;
}

interface Definition {
  global: number;
  bigEndian: boolean;
  fields: { number: number; size: number }[];
  developerBytes: number;
}

function readUInt(b: Uint8Array, offset: number, size: number, bigEndian: boolean): number {
  let value = 0;
  for (let k = 0; k < size; k++) value = value * 256 + b[offset + (bigEndian ? k : size - 1 - k)]!;
  return value;
}

export function parseFIT(bytes: Uint8Array): ParsedTrack {
  const points: TrackPoint[] = [];
  const state: State = { clues: emptyClues() };
  let offset = 0;
  while (offset + 12 <= bytes.length) {
    const end = parseFile(bytes, offset, points, state);
    if (end <= offset) break;
    offset = end;
  }
  if (!points.length) throw new TrackParseError("noPoints");
  return { points, sport: state.sport, clues: state.clues };
}

function parseFile(b: Uint8Array, start: number, points: TrackPoint[], state: State): number {
  const headerSize = b[start]!;
  if ((headerSize !== 12 && headerSize !== 14) || start + headerSize > b.length) throw new TrackParseError("invalidFIT", "cabecera");
  if (b[start + 8] !== 0x2e || b[start + 9] !== 0x46 || b[start + 10] !== 0x49 || b[start + 11] !== 0x54)
    throw new TrackParseError("invalidFIT", "no es un archivo .FIT");
  const dataSize = readUInt(b, start + 4, 4, false);
  let i = start + headerSize;
  const end = Math.min(i + dataSize, b.length);
  const definitions = new Map<number, Definition>();
  const ts = { last: 0 };

  while (i < end) {
    const header = b[i++]!;
    if (header & 0x80) {
      // Hora comprimida: mensaje de datos con desfase de 5 bits
      const local = (header >> 5) & 0x03;
      const delta = header & 0x1f;
      let t = ts.last - (ts.last % 32) + delta;
      if (delta < ts.last % 32) t += 0x20;
      ts.last = t;
      const def = definitions.get(local);
      if (!def) throw new TrackParseError("invalidFIT", "mensaje sin definición");
      i = readData(b, i, end, def, t, ts, points, state);
    } else if (header & 0x40) {
      const local = header & 0x0f;
      const hasDeveloperData = (header & 0x20) !== 0;
      if (i + 5 > end) throw new TrackParseError("invalidFIT", "definición truncada");
      const bigEndian = b[i + 1] === 1;
      const global = readUInt(b, i + 2, 2, bigEndian);
      const count = b[i + 4]!;
      i += 5;
      if (i + count * 3 > end) throw new TrackParseError("invalidFIT", "definición truncada");
      const fields = [];
      for (let f = 0; f < count; f++) fields.push({ number: b[i + f * 3]!, size: b[i + f * 3 + 1]! });
      i += count * 3;
      let developerBytes = 0;
      if (hasDeveloperData) {
        if (i >= end) throw new TrackParseError("invalidFIT", "definición truncada");
        const devCount = b[i++]!;
        if (i + devCount * 3 > end) throw new TrackParseError("invalidFIT", "definición truncada");
        for (let f = 0; f < devCount; f++) developerBytes += b[i + f * 3 + 1]!;
        i += devCount * 3;
      }
      definitions.set(local, { global, bigEndian, fields, developerBytes });
    } else {
      const def = definitions.get(header & 0x0f);
      if (!def) throw new TrackParseError("invalidFIT", "mensaje sin definición");
      i = readData(b, i, end, def, null, ts, points, state);
    }
  }
  return end + 2; // CRC
}

function readData(
  b: Uint8Array,
  start: number,
  end: number,
  def: Definition,
  compressedTimestamp: number | null,
  ts: { last: number },
  points: TrackPoint[],
  state: State,
): number {
  const total = def.fields.reduce((s, f) => s + f.size, 0) + def.developerBytes;
  if (start + total > end) throw new TrackParseError("invalidFIT", "mensaje truncado");
  const values = new Map<number, { offset: number; size: number }>();
  let i = start;
  for (const field of def.fields) {
    values.set(field.number, { offset: i, size: field.size });
    i += field.size;
  }
  const uint = (number: number, size: number): number | undefined => {
    const v = values.get(number);
    if (!v || v.size !== size) return undefined;
    return readUInt(b, v.offset, size, def.bigEndian);
  };

  const t253 = uint(253, 4);
  if (t253 != null && t253 !== 0xffffffff) ts.last = t253;

  if (def.global === MSG_FILE_ID) {
    // Tipo de archivo: 4 actividad, 6 curso (un recorrido para seguir)
    const type = uint(0, 1);
    if (type === 4) state.clues.kind = "activity";
    else if (type === 6) state.clues.kind = "course";
  } else if (def.global === MSG_RECORD) {
    const hr = uint(3, 1), cad = uint(4, 1), power = uint(7, 2), temp = uint(13, 1);
    if (hr != null && hr !== 0xff && hr > 0) state.clues.sensors.add("heartRate");
    if (cad != null && cad !== 0xff && cad > 0) state.clues.sensors.add("cadence");
    if (power != null && power !== 0xffff && power > 0) state.clues.sensors.add("power");
    if (temp != null && temp !== 0x7f) state.clues.sensors.add("temperature");
    const rawLat = uint(0, 4);
    const rawLon = uint(1, 4);
    if (rawLat != null && rawLon != null && rawLat !== 0x7fffffff && rawLon !== 0x7fffffff) {
      const lat = (rawLat | 0) * SEMICIRCLE;
      const lon = (rawLon | 0) * SEMICIRCLE;
      if (Math.abs(lat) <= 90 && Math.abs(lon) <= 180) {
        const p: TrackPoint = { lat, lon };
        const e78 = uint(78, 4);
        const e2 = uint(2, 2);
        if (e78 != null && e78 !== 0xffffffff) p.ele = e78 / 5 - 500;
        else if (e2 != null && e2 !== 0xffff) p.ele = e2 / 5 - 500;
        const t = compressedTimestamp ?? (t253 == null || t253 === 0xffffffff ? undefined : t253);
        if (t != null) p.time = (t + FIT_EPOCH_OFFSET_S) * 1000;
        points.push(p);
      }
    }
  } else if (def.global === MSG_SESSION && state.sport == null) {
    const s = uint(5, 1);
    if (s != null && s !== 0xff) {
      const sub = uint(6, 1);
      state.sport = sportFromFit(s, sub == null || sub === 0xff ? undefined : sub);
    }
  }
  return i + def.developerBytes;
}
