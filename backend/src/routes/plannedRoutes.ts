import { and, desc, eq } from "drizzle-orm";
import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import type { AppBindings } from "../env";
import { requireAuth } from "../auth/session";
import { plannedRouteTracks, plannedRoutes } from "../db/schema";
import { newId } from "../lib/ids";
import type { TrackPoint } from "../lib/geo";
import { boundingBox, decodeTrack, encodeTrack, parseTrack, serializeSegments, trackReaches } from "../lib/track";
import { peaksById } from "../services/activities";
import type { Db } from "../db/client";

/**
 * Rutas por hacer (`/v1/routes`): un GPX de Wikiloc, Komoot… o una ruta diseñada en Sarrio.
 * Son privadas: solo las ve, cambia o borra su dueño. Las diseñadas guardan sus puntos de paso
 * (para volver a editarlas) y sus estadísticas (terreno, dificultad, avisos), calculadas en la app.
 */
export const plannedRoutesRoutes = new Hono<AppBindings>();
plannedRoutesRoutes.use("*", requireAuth);

const SPORT_RE = /^[a-z_]{2,30}$/;
const MAX_PEAKS = 50;
const MAX_WAYPOINTS = 40;
const MAX_STATS_BYTES = 20_000;
const WAYPOINT_KINDS = new Set(["start", "summit", "via", "parking"]);
const ORIGINS = new Set(["file", "designed"]);
const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v >= 0;

type RouteRow = typeof plannedRoutes.$inferSelect;

async function toRoute(db: Db, row: RouteRow, detail = false) {
  const ids = JSON.parse(row.peakIds) as number[];
  const peakMap = await peaksById(db, ids);
  return {
    id: row.id,
    title: row.title,
    sportType: row.sportType,
    origin: row.origin,
    distanceM: row.distanceM,
    elevGainM: row.elevGainM,
    elevLossM: row.elevLossM,
    bbox: row.minLat == null ? null : { minLat: row.minLat, minLon: row.minLon, maxLat: row.maxLat, maxLon: row.maxLon },
    peaks: ids.map((id) => peakMap.get(id)).filter((p) => p != null),
    createdAt: row.createdAt.getTime(),
    updatedAt: row.updatedAt?.getTime() ?? null,
    ...(detail
      ? {
          waypoints: row.waypoints ? JSON.parse(row.waypoints) : null,
          stats: row.stats ? JSON.parse(row.stats) : null,
        }
      : {}),
  };
}

type Parsed = {
  title: string | null;
  sportType: string;
  origin: "file" | "designed";
  distanceM: number | null;
  elevGainM: number | null;
  elevLossM: number | null;
  track: TrackPoint[];
  peakIds: number[];
  waypoints: string | null;
  stats: string | null;
};

/** Los puntos de paso de una ruta diseñada, solo con los campos conocidos (o null si no valen). */
function parseWaypoints(raw: unknown): string | null | undefined {
  if (raw == null) return null;
  if (!Array.isArray(raw) || raw.length > MAX_WAYPOINTS) return undefined;
  const clean = [];
  for (const w of raw as Record<string, unknown>[]) {
    if (!w || typeof w !== "object") return undefined;
    const { id, lat, lon, kind, mode, name, peakId, ele } = w;
    if (typeof lat !== "number" || typeof lon !== "number" || Math.abs(lat) > 90 || Math.abs(lon) > 180) return undefined;
    if (typeof kind !== "string" || !WAYPOINT_KINDS.has(kind)) return undefined;
    if (mode != null && mode !== "trails" && mode !== "straight") return undefined;
    if (name != null && (typeof name !== "string" || name.length > 120)) return undefined;
    if (peakId != null && !Number.isInteger(peakId)) return undefined;
    if (ele != null && (typeof ele !== "number" || !Number.isFinite(ele))) return undefined;
    if (id != null && (typeof id !== "string" || id.length > 64)) return undefined;
    clean.push({ id: id ?? null, lat, lon, kind, mode: mode ?? "trails", name: name ?? null, peakId: peakId ?? null, ele: ele ?? null });
  }
  return JSON.stringify(clean);
}

function parseBody(body: Record<string, any> | null): Parsed | { error: string } {
  if (!body || typeof body !== "object") return { error: "invalid_body" };
  const { title, sportType, distanceM, elevGainM, elevLossM } = body;
  if (typeof sportType !== "string" || !SPORT_RE.test(sportType)) return { error: "invalid_sport" };
  if (title != null && (typeof title !== "string" || title.length > 120)) return { error: "invalid_title" };
  if (![distanceM, elevGainM, elevLossM].every((v) => v == null || isNum(v))) return { error: "invalid_stats" };
  const track = parseTrack(body.track);
  if (!track || track.length < 2) return { error: "invalid_track" };
  const rawPeaks: unknown[] = Array.isArray(body.peakIds) ? body.peakIds : [];
  if (rawPeaks.length > MAX_PEAKS || !rawPeaks.every(Number.isInteger)) return { error: "invalid_peaks" };
  const origin = body.origin ?? "file";
  if (!ORIGINS.has(origin)) return { error: "invalid_origin" };
  const waypoints = parseWaypoints(body.waypoints);
  if (waypoints === undefined) return { error: "invalid_waypoints" };
  let stats: string | null = null;
  if (body.stats != null) {
    if (typeof body.stats !== "object" || Array.isArray(body.stats)) return { error: "invalid_route_stats" };
    stats = JSON.stringify(body.stats);
    if (stats.length > MAX_STATS_BYTES) return { error: "invalid_route_stats" };
  }
  return {
    title: typeof title === "string" ? title.trim() || null : null,
    sportType,
    origin,
    distanceM: distanceM ?? null,
    elevGainM: elevGainM ?? null,
    elevLossM: elevLossM ?? null,
    // Sin tiempos: una ruta por hacer no tiene horas
    track: track.map(([lat, lon, ele]): TrackPoint => [lat, lon, ele]),
    peakIds: [...new Set(rawPeaks as number[])],
    waypoints,
    stats,
  };
}

/** Las columnas de una ruta a partir de lo recibido (picos comprobados contra la ruta). */
async function columns(db: Db, parsed: Parsed) {
  const peakMap = await peaksById(db, parsed.peakIds);
  const peakIds = [...peakMap.values()].filter((p) => trackReaches(parsed.track, p.lat, p.lon)).map((p) => p.id);
  const box = boundingBox(parsed.track)!;
  return {
    title: parsed.title,
    sportType: parsed.sportType,
    origin: parsed.origin,
    distanceM: parsed.distanceM,
    elevGainM: parsed.elevGainM,
    elevLossM: parsed.elevLossM,
    ...box,
    peakIds: JSON.stringify(peakIds),
    waypoints: parsed.waypoints,
    stats: parsed.stats,
  };
}

/** Guarda una ruta. Si la misma (por su huella) ya estaba, devuelve la existente. */
plannedRoutesRoutes.post("/", bodyLimit({ maxSize: 4 * 1024 * 1024 }), async (c) => {
  const body = await c.req.json<Record<string, any>>().catch(() => null);
  const externalId = body?.externalId;
  if (typeof externalId !== "string" || externalId.length < 1 || externalId.length > 200)
    return c.json({ error: "invalid_external_id" }, 400);
  const parsed = parseBody(body);
  if ("error" in parsed) return c.json({ error: parsed.error }, 400);

  const db = c.var.db;
  const userId = c.var.userId;
  const existing = await db
    .select()
    .from(plannedRoutes)
    .where(and(eq(plannedRoutes.userId, userId), eq(plannedRoutes.externalId, externalId)))
    .get();
  if (existing) return c.json({ route: await toRoute(db, existing, true), created: false });

  const routeId = newId();
  const [row] = await db
    .insert(plannedRoutes)
    .values({ id: routeId, userId, externalId, ...(await columns(db, parsed)) })
    .returning();
  const data = await encodeTrack(parsed.track);
  await db.insert(plannedRouteTracks).values({ routeId, pointCount: parsed.track.length, data: Buffer.from(data) });
  return c.json({ route: await toRoute(db, row!, true), created: true }, 201);
});

/** Las rutas del usuario, de la más nueva a la más antigua (sin la ruta en sí ni sus estadísticas). */
plannedRoutesRoutes.get("/", async (c) => {
  const db = c.var.db;
  const rows = await db
    .select()
    .from(plannedRoutes)
    .where(eq(plannedRoutes.userId, c.var.userId))
    .orderBy(desc(plannedRoutes.createdAt));
  return c.json({ routes: await Promise.all(rows.map((r) => toRoute(db, r))) });
});

async function ownRoute(c: { var: { db: Db; userId: string } }, id: string) {
  return c.var.db
    .select()
    .from(plannedRoutes)
    .where(and(eq(plannedRoutes.id, id), eq(plannedRoutes.userId, c.var.userId)))
    .get();
}

/** Una ruta con su recorrido `[[[lat, lon, ele?]]]` (un solo segmento), sus puntos y sus estadísticas. */
plannedRoutesRoutes.get("/:id", async (c) => {
  const row = await ownRoute(c, c.req.param("id"));
  if (!row) return c.json({ error: "not_found" }, 404);
  const stored = await c.var.db.select().from(plannedRouteTracks).where(eq(plannedRouteTracks.routeId, row.id)).get();
  const points = stored ? await decodeTrack(stored.data) : [];
  return c.json({ route: await toRoute(c.var.db, row, true), track: serializeSegments(points.length ? [points] : []) });
});

/** Guardar los cambios de una ruta editada en el diseñador: recorrido, puntos, estadísticas y nombre. */
plannedRoutesRoutes.put("/:id", bodyLimit({ maxSize: 4 * 1024 * 1024 }), async (c) => {
  const row = await ownRoute(c, c.req.param("id"));
  if (!row) return c.json({ error: "not_found" }, 404);
  const parsed = parseBody(await c.req.json<Record<string, any>>().catch(() => null));
  if ("error" in parsed) return c.json({ error: parsed.error }, 400);
  const db = c.var.db;
  const [updated] = await db
    .update(plannedRoutes)
    .set({ ...(await columns(db, parsed)), updatedAt: new Date() })
    .where(eq(plannedRoutes.id, row.id))
    .returning();
  const data = await encodeTrack(parsed.track);
  await db.delete(plannedRouteTracks).where(eq(plannedRouteTracks.routeId, row.id));
  await db.insert(plannedRouteTracks).values({ routeId: row.id, pointCount: parsed.track.length, data: Buffer.from(data) });
  return c.json({ route: await toRoute(db, updated!, true) });
});

/** Cambiar el título. */
plannedRoutesRoutes.patch("/:id", async (c) => {
  const row = await ownRoute(c, c.req.param("id"));
  if (!row) return c.json({ error: "not_found" }, 404);
  const body = await c.req.json<Record<string, any>>().catch(() => null);
  const title = body?.title;
  if (typeof title !== "string" || title.length > 120) return c.json({ error: "invalid_title" }, 400);
  const [updated] = await c.var.db
    .update(plannedRoutes)
    .set({ title: title.trim() || null, updatedAt: new Date() })
    .where(eq(plannedRoutes.id, row.id))
    .returning();
  return c.json({ route: await toRoute(c.var.db, updated!, true) });
});

plannedRoutesRoutes.delete("/:id", async (c) => {
  const row = await ownRoute(c, c.req.param("id"));
  if (!row) return c.json({ error: "not_found" }, 404);
  await c.var.db.delete(plannedRouteTracks).where(eq(plannedRouteTracks.routeId, row.id));
  await c.var.db.delete(plannedRoutes).where(eq(plannedRoutes.id, row.id));
  return c.body(null, 204);
});
