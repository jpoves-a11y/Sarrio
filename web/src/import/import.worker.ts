/// Importación en un Web Worker: lee el ZIP (o los archivos), detecta las cumbres y sube cada salida
/// con la sesión, sin congelar la página. Lo mismo que hace la app con la exportación de Strava
/// (`ActivitySync.importStravaExport`): solo salidas de montaña y el mismo `externalId`.

import { detectSummits } from "../kit/peakDetector";
import { uploadable } from "../kit/sport";
import { activitySport, filesSource, NotStravaExport, readExport, readTrack, zipSource, type ExportActivity, type ExportSource } from "../kit/stravaExport";
import { fingerprint, parseTrackFile } from "../kit/trackFile";
import { startTime } from "../kit/types";
import { plannedRouteBody } from "../kit/routeEstimate";
import { readOrigin } from "../kit/trackOrigin";
import { buildUpload } from "../kit/upload";
import { ZipArchive, ZipError } from "../kit/zip";
import type { ActivityWithAscents } from "../api/types";
import { PeakStore } from "./peakStore";
import type { FromWorker, ImportInput, ItemResult, ToWorker } from "./protocol";

const ctx = self as unknown as { postMessage(m: FromWorker): void; onmessage: ((e: MessageEvent<ToWorker>) => void) | null };
const post = (m: FromWorker) => ctx.postMessage(m);

let cancelled = false;

class Fatal extends Error {
  constructor(readonly kind: "offline" | "unauthorized", message: string) {
    super(message);
  }
}

ctx.onmessage = (e) => {
  if (e.data.type === "cancel") cancelled = true;
  else if (e.data.type === "start") void run(e.data.input, e.data.token);
};

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** Sube una salida (o una ruta por hacer) con reintentos; 400/413/422 la saltan (como la app), 401 corta. */
async function upload<T = ActivityWithAscents>(body: unknown, token: string, path = "/v1/activities"): Promise<T | null> {
  for (let attempt = 0; ; attempt++) {
    let res: Response;
    try {
      res = await fetch(path, {
        method: "POST",
        headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
        body: JSON.stringify(body),
      });
    } catch {
      if (attempt >= 3) throw new Fatal("offline", "Se ha cortado la conexión.");
      await sleep(1000 * 3 ** attempt);
      continue;
    }
    if (res.ok) return (await res.json()) as T;
    if (res.status === 401) throw new Fatal("unauthorized", "Tu sesión ha caducado.");
    if ([400, 413, 422].includes(res.status)) return null;
    if (attempt >= 3) throw new Fatal("offline", `El servidor no responde (${res.status}).`);
    await sleep(1000 * 3 ** attempt);
  }
}

async function open(input: ImportInput): Promise<{ source: ExportSource; activities: ExportActivity[]; isExport: boolean; intent: "done" | "planned" }> {
  if (input.kind === "zip") {
    const source = zipSource(await ZipArchive.open(input.file));
    return { source, activities: await readExport(source), isExport: true, intent: "done" };
  }
  const source = filesSource(input.files);
  // Una carpeta con activities.csv es una exportación; si no, archivos sueltos
  const isExport = input.files.some((f) => f.path === "activities.csv" || f.path.endsWith("/activities.csv"));
  return { source, activities: await readExport(source), isExport, intent: input.intent ?? "done" };
}

async function run(input: ImportInput, token: string) {
  cancelled = false;
  post({ type: "reading" });
  let opened;
  try {
    opened = await open(input);
  } catch (err) {
    if (err instanceof NotStravaExport) post({ type: "error", kind: "notExport", message: "No hay actividades (GPX, FIT o TCX) en lo que has elegido." });
    else if (err instanceof ZipError) post({ type: "error", kind: "notZip", message: "No se puede leer el ZIP. ¿Está completo?" });
    else post({ type: "error", kind: "other", message: (err as Error).message });
    return;
  }
  const { source, activities, isExport, intent } = opened;
  post({ type: "begin", total: activities.length, isExport });
  const peaks = new PeakStore();

  try {
    for (let index = 0; index < activities.length; index++) {
      if (cancelled) break;
      const activity = activities[index]!;
      const stravaSport = activitySport(activity);
      const fileName = activity.path.slice(activity.path.lastIndexOf("/") + 1).replace(/(\.(gpx|fit|tcx))?(\.gz)?$/i, "");
      post({ type: "current", index, title: activity.name ?? fileName });
      const result: ItemResult = { index, title: activity.name ?? fileName, sport: stravaSport ?? null, date: null, status: "failed", ascents: [], newBadges: [] };

      try {
        const { data, format } = await readTrack(source, activity);
        const parsed = parseTrackFile(data, format);
        result.title = activity.name ?? parsed.name ?? fileName;
        result.date = startTime(parsed) ?? null;
        // Archivos sueltos: ¿salida hecha o ruta para hacer? (como `TrackOrigin` en la app)
        const planned = !isExport && parsed.points.length >= 2 && (intent === "planned" || readOrigin(parsed).verdict === "planned");
        if (planned) {
          const summits = detectSummits(parsed.points, await peaks.candidates(parsed.points));
          const body = plannedRouteBody(parsed, summits, { externalId: `file:${fingerprint(data)}`, title: parsed.name ?? fileName });
          const response = await upload<{ route: { id: string; title: string | null; sportType: string; peaks: ItemResult["ascents"][number]["peak"][] }; created: boolean }>(body, token, "/v1/routes");
          if (response) {
            result.status = "planned";
            result.routeId = response.route.id;
            result.title = response.route.title ?? result.title;
            result.sport = response.route.sportType as ItemResult["sport"];
          }
        } else if (parsed.points.length >= 2) {
          // De una exportación, solo salidas de montaña; los archivos sueltos se suben todos
          const sport = isExport
            ? uploadable(stravaSport && stravaSport !== "other" ? stravaSport : parsed.sport, parsed.points)
            : (parsed.sport ?? undefined);
          result.sport = sport ?? stravaSport ?? parsed.sport ?? null;
          if (isExport && sport == null) {
            result.status = "notMountain";
          } else {
            const summits = detectSummits(parsed.points, await peaks.candidates(parsed.points));
            const body = buildUpload(parsed, summits, {
              externalId: `file:${fingerprint(data)}`,
              sport: sport ?? undefined,
              title: activity.name ?? parsed.name ?? (isExport ? undefined : fileName),
            });
            const response = await upload(body, token);
            if (response) {
              result.status = response.created === false ? "existing" : "new";
              result.activityId = response.activity.id;
              result.sport = response.activity.sportType as ItemResult["sport"];
              result.ascents = response.ascents;
              result.newBadges = response.newBadges ?? [];
            }
          }
        }
      } catch (err) {
        if (err instanceof Fatal) throw err;
        // Archivo dañado o sin GPS: se salta
        result.status = "failed";
      }
      post({ type: "item", result });
    }
    post({ type: "done", cancelled });
  } catch (err) {
    if (err instanceof Fatal) post({ type: "error", kind: err.kind, message: err.message });
    else post({ type: "error", kind: "other", message: (err as Error).message });
  }
}
