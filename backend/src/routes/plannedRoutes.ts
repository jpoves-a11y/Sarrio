import { and, desc, eq } from "drizzle-orm";
import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import type { AppBindings } from "../env";
import { requireAuth } from "../auth/session";
import { plannedRouteTracks, plannedRoutes } from "../db/schema";
import { newId } from "../lib/ids";
import { boundingBox, decodeTrack, encodeTrack, parseTrack, serializeSegments, trackReaches } from "../lib/track";
import { peaksById } from "../services/activities";
import type { Db } from "../db/client";

/**
 * Rutas por hacer (`/v1/routes`): un GPX de Wikiloc, Komoot… que el usuario quiere hacer.
 * Son privadas: solo las ve, cambia o borra su dueño.
 */
export const plannedRoutesRoutes = new Hono<AppBindings>();
plannedRoutesRoutes.use("*", requireAuth);

const SPORT_RE = /^[a-z_]{2,30}$/;
const MAX_PEAKS = 50;
const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v >= 0;

type RouteRow = typeof plannedRoutes.$inferSelect;

async function toRoute(db: Db, row: RouteRow) {
  const ids = JSON.parse(row.peakIds) as number[];
  const peakMap = await peaksById(db, ids);
  return {
    id: row.id,
    title: row.title,
    sportType: row.sportType,
    distanceM: row.distanceM,
    elevGainM: row.elevGainM,
    elevLossM: row.elevLossM,
    bbox: row.minLat == null ? null : { minLat: row.minLat, minLon: row.minLon, maxLat: row.maxLat, maxLon: row.maxLon },
    peaks: ids.map((id) => peakMap.get(id)).filter((p) => p != null),
    createdAt: row.createdAt.getTime(),
  };
}

/** Guarda una ruta. Si la misma (por su huella) ya estaba, devuelve la existente. */
plannedRoutesRoutes.post("/", bodyLimit({ maxSize: 4 * 1024 * 1024 }), async (c) => {
  const body = await c.req.json<Record<string, any>>().catch(() => null);
  if (!body || typeof body !== "object") return c.json({ error: "invalid_body" }, 400);
  const { externalId, title, sportType, distanceM, elevGainM, elevLossM } = body;
  if (typeof externalId !== "string" || externalId.length < 1 || externalId.length > 200)
    return c.json({ error: "invalid_external_id" }, 400);
  if (typeof sportType !== "string" || !SPORT_RE.test(sportType)) return c.json({ error: "invalid_sport" }, 400);
  if (title != null && (typeof title !== "string" || title.length > 120)) return c.json({ error: "invalid_title" }, 400);
  if (![distanceM, elevGainM, elevLossM].every((v) => v == null || isNum(v))) return c.json({ error: "invalid_stats" }, 400);
  const track = parseTrack(body.track);
  if (!track || track.length < 2) return c.json({ error: "invalid_track" }, 400);
  const rawPeaks: unknown[] = Array.isArray(body.peakIds) ? body.peakIds : [];
  if (rawPeaks.length > MAX_PEAKS || !rawPeaks.every(Number.isInteger)) return c.json({ error: "invalid_peaks" }, 400);

  const db = c.var.db;
  const userId = c.var.userId;
  const existing = await db
    .select()
    .from(plannedRoutes)
    .where(and(eq(plannedRoutes.userId, userId), eq(plannedRoutes.externalId, externalId)))
    .get();
  if (existing) return c.json({ route: await toRoute(db, existing), created: false });

  // Solo los picos reales por los que pasa la ruta
  const peakMap = await peaksById(db, [...new Set(rawPeaks as number[])]);
  const peakIds = [...peakMap.values()].filter((p) => trackReaches(track, p.lat, p.lon)).map((p) => p.id);

  const box = boundingBox(track)!;
  const routeId = newId();
  const [row] = await db
    .insert(plannedRoutes)
    .values({
      id: routeId,
      userId,
      externalId,
      title: typeof title === "string" ? title.trim() || null : null,
      sportType,
      distanceM: distanceM ?? null,
      elevGainM: elevGainM ?? null,
      elevLossM: elevLossM ?? null,
      ...box,
      peakIds: JSON.stringify(peakIds),
    })
    .returning();
  // Sin tiempos: una ruta por hacer no tiene horas
  const data = await encodeTrack(track.map(([lat, lon, ele]) => [lat, lon, ele]));
  await db.insert(plannedRouteTracks).values({ routeId, pointCount: track.length, data: Buffer.from(data) });
  return c.json({ route: await toRoute(db, row!), created: true }, 201);
});

/** Las rutas del usuario, de la más nueva a la más antigua (sin la ruta en sí). */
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

/** Una ruta con su recorrido `[[[lat, lon, ele?]]]` (un solo segmento). */
plannedRoutesRoutes.get("/:id", async (c) => {
  const row = await ownRoute(c, c.req.param("id"));
  if (!row) return c.json({ error: "not_found" }, 404);
  const stored = await c.var.db.select().from(plannedRouteTracks).where(eq(plannedRouteTracks.routeId, row.id)).get();
  const points = stored ? await decodeTrack(stored.data) : [];
  return c.json({ route: await toRoute(c.var.db, row), track: serializeSegments(points.length ? [points] : []) });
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
    .set({ title: title.trim() || null })
    .where(eq(plannedRoutes.id, row.id))
    .returning();
  return c.json({ route: await toRoute(c.var.db, updated!) });
});

plannedRoutesRoutes.delete("/:id", async (c) => {
  const row = await ownRoute(c, c.req.param("id"));
  if (!row) return c.json({ error: "not_found" }, 404);
  await c.var.db.delete(plannedRouteTracks).where(eq(plannedRouteTracks.routeId, row.id));
  await c.var.db.delete(plannedRoutes).where(eq(plannedRoutes.id, row.id));
  return c.body(null, 204);
});
