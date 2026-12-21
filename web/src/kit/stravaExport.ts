import { sportFromStrava } from "./sport";
import { formatFromExtension, type TrackFileFormat } from "./trackFile";
import type { SportType } from "./types";
import { decompress, isDirectory, isGzip, ZipArchive } from "./zip";

/**
 * La exportación que cada usuario descarga de su cuenta de Strava (port de `StravaExport.swift`):
 * `activities.csv` y la carpeta `activities/` con un GPX, FIT o TCX por actividad (a menudo `.gz`).
 * Son los datos del propio usuario: no se usa la API de Strava.
 *
 * Sirve igual para el ZIP, para la carpeta ya descomprimida o para archivos sueltos.
 */
export interface ExportSource {
  /** Rutas de todos los archivos (sin carpetas). */
  paths: string[];
  read(path: string): Promise<Uint8Array>;
}

export function zipSource(zip: ZipArchive): ExportSource {
  const byPath = new Map(zip.entries.filter((e) => !isDirectory(e)).map((e) => [e.path, e]));
  return { paths: [...byPath.keys()], read: (path) => zip.data(byPath.get(path)!) };
}

/** Archivos elegidos o soltados (con la ruta relativa de su carpeta, si la hay). */
export function filesSource(files: { path: string; file: Blob }[]): ExportSource {
  const byPath = new Map(files.map((f) => [f.path, f.file]));
  return { paths: [...byPath.keys()], read: async (path) => new Uint8Array(await byPath.get(path)!.arrayBuffer()) };
}

export class NotStravaExport extends Error {
  constructor() {
    super("notStravaExport");
  }
}

export interface ExportActivity {
  /** Id de Strava (o la ruta del archivo si el CSV no lo trae). */
  id: string;
  name?: string;
  /** Tipo tal como lo escribe Strava («Hike», «Senderismo»…). */
  type?: string;
  path: string;
}

export const activitySport = (a: ExportActivity): SportType | undefined => (a.type ? sportFromStrava(a.type) : undefined);

const basename = (path: string) => path.slice(path.lastIndexOf("/") + 1);

/** `activities/123.fit.gz` → `fit`. */
export function trackFormat(path: string): TrackFileFormat | null {
  let name = basename(path).toLowerCase();
  if (name.endsWith(".gz")) name = name.slice(0, -3);
  const dot = name.lastIndexOf(".");
  return dot >= 0 ? formatFromExtension(name.slice(dot + 1)) : null;
}

export async function readExport(source: ExportSource): Promise<ExportActivity[]> {
  const files = source.paths.filter((p) => trackFormat(p) != null);
  // El CSV puede estar en la raíz o dentro de una carpeta (si se volvió a comprimir)
  const csvPath = source.paths
    .filter((p) => p === "activities.csv" || p.endsWith("/activities.csv"))
    .sort((a, b) => a.length - b.length)[0];

  let activities: ExportActivity[] = [];
  if (csvPath) {
    let csv: string | null = null;
    try {
      csv = new TextDecoder().decode(await source.read(csvPath));
    } catch {
      csv = null;
    }
    if (csv != null) {
      const root = csvPath.slice(0, -"activities.csv".length);
      const byPath = new Set(files);
      const byName = new Map<string, string>();
      for (const f of files) if (!byName.has(basename(f))) byName.set(basename(f), f);
      for (const row of csvRows(csv)) {
        const path = byPath.has(root + row.filename) ? root + row.filename : byName.get(basename(row.filename));
        if (!path) continue;
        activities.push({ id: row.id ?? path, name: row.name, type: row.type, path });
      }
    }
  }
  // Sin CSV (o sin filas útiles): todos los archivos de actividad
  if (!activities.length) activities = files.map((path) => ({ id: path, path }));
  if (!activities.length) throw new NotStravaExport();
  return activities;
}

/**
 * El archivo de una actividad, ya descomprimido, y su formato. Los TCX y GPX de Strava a veces
 * llevan espacios antes de `<?xml`: se quitan (y la huella se calcula después, como en la app).
 */
export async function readTrack(source: ExportSource, activity: ExportActivity): Promise<{ data: Uint8Array; format: TrackFileFormat | null }> {
  let data = await source.read(activity.path);
  if (activity.path.toLowerCase().endsWith(".gz") || isGzip(data)) data = await decompress(data, "gzip");
  const format = trackFormat(activity.path);
  if (format !== "fit") {
    let first = 0;
    while (first < data.length && (data[first] === 0x20 || data[first] === 0x09 || data[first] === 0x0a || data[first] === 0x0d)) first++;
    if (first > 0) data = data.subarray(first);
  }
  return { data, format };
}

// ---------------------------------------------------------------------------
// activities.csv
// ---------------------------------------------------------------------------

export interface CsvRow {
  id?: string;
  name?: string;
  type?: string;
  filename: string;
}

/** Filas con archivo. Columnas por nombre (inglés o español) o por las posiciones de Strava. */
export function csvRows(csv: string): CsvRow[] {
  const table = parseCSV(csv);
  const header = table[0]?.map((h) => h.trim().toLowerCase());
  if (!header) return [];
  const body = table.slice(1);
  const column = (names: string[], fallback: number | null): number | null => {
    const i = header.findIndex((h) => names.includes(h));
    if (i >= 0) return i;
    return fallback != null && fallback < header.length ? fallback : null;
  };
  const idColumn = column(["activity id", "id de la actividad", "id de actividad"], 0);
  const nameColumn = column(["activity name", "nombre de la actividad", "nombre de actividad"], 2);
  const typeColumn = column(["activity type", "tipo de actividad", "tipo de la actividad"], 3);
  let fileColumn = column(["filename", "nombre del archivo", "nombre de archivo", "archivo"], null);
  if (fileColumn == null) {
    for (let i = 0; i < header.length && fileColumn == null; i++) {
      if (body.some((r) => i < r.length && r[i]!.startsWith("activities/"))) fileColumn = i;
    }
  }
  if (fileColumn == null) return [];
  const value = (row: string[], c: number | null) => {
    if (c == null || c >= row.length) return undefined;
    const t = row[c]!.trim();
    return t === "" ? undefined : t;
  };
  const out: CsvRow[] = [];
  for (const row of body) {
    const file = value(row, fileColumn);
    if (!file) continue;
    const r: CsvRow = { filename: file };
    const id = value(row, idColumn);
    const name = value(row, nameColumn);
    const type = value(row, typeColumn);
    if (id) r.id = id;
    if (name) r.name = name;
    if (type) r.type = type;
    out.push(r);
  }
  return out;
}

/** CSV RFC 4180: comillas, comillas dobles escapadas y saltos de línea dentro de un campo. */
export function parseCSV(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let field = "";
  let quoted = false;
  let i = 0;
  if (text.charCodeAt(0) === 0xfeff) i = 1; // BOM
  for (; i < text.length; i++) {
    const c = text[i]!;
    if (quoted) {
      if (c === '"') {
        if (text[i + 1] === '"') {
          field += '"';
          i++;
        } else quoted = false;
      } else field += c;
      continue;
    }
    if (c === '"') quoted = true;
    else if (c === ",") {
      row.push(field);
      field = "";
    } else if (c === "\r") {
      // nada
    } else if (c === "\n") {
      row.push(field);
      field = "";
      if (!(row.length === 1 && row[0] === "")) rows.push(row);
      row = [];
    } else field += c;
  }
  if (field !== "" || row.length) {
    row.push(field);
    rows.push(row);
  }
  return rows;
}
