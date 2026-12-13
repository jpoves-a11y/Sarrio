import { and, eq, inArray, lt } from "drizzle-orm";
import type { Db } from "../db/client";
import { activities, appSettings, polarPending, providerConnections } from "../db/schema";
import type { Env } from "../env";
import { decryptToken, encryptToken } from "../lib/crypto";
import {
  activateWebhook,
  createWebhook,
  deleteWebhook,
  getExercise,
  isMountainSport,
  listWebhooks,
  PolarError,
  type Fetch,
} from "./polar";
import { sendToUser } from "./push";

/**
 * Entrenos de Polar al momento:
 *
 * 1. Polar llama al webhook (`POST /v1/providers/polar/webhook`) en cuanto el entreno llega a Polar Flow.
 * 2. Si es de los que sube la app (con ruta, o de montaña), se apunta como pendiente y se despierta la
 *    app con una notificación silenciosa: la app lo descarga, detecta las cumbres, lo sube y avisa.
 * 3. iOS no despierta una app cerrada del todo: si a los pocos minutos sigue sin subir, el cron
 *    manda una notificación normal para que el usuario abra la app.
 */

export const POLAR_WEBHOOK_PATH = "/v1/providers/polar/webhook";
const SETTING = "polar_webhook";
/** Cada cuánto se comprueba que el webhook sigue existiendo y activo. */
const CHECK_EVERY_MS = 6 * 3600_000;
/** Tiempo que se da a la app para subir el entreno antes de avisar al usuario. */
export const PENDING_GRACE_MS = 5 * 60_000;

type StoredWebhook = { id: string; secretEnc: string; url: string; checkedAt: number };

function polarCredentials(env: Env) {
  if (!env.POLAR_CLIENT_ID || !env.POLAR_CLIENT_SECRET) return null;
  return { clientId: env.POLAR_CLIENT_ID, clientSecret: env.POLAR_CLIENT_SECRET };
}

export function webhookUrl(env: Env) {
  return env.PUBLIC_API_URL ? `${env.PUBLIC_API_URL.replace(/\/$/, "")}${POLAR_WEBHOOK_PATH}` : null;
}

async function readStored(db: Db): Promise<StoredWebhook | null> {
  const row = await db.select().from(appSettings).where(eq(appSettings.key, SETTING)).get();
  if (!row) return null;
  try {
    return JSON.parse(row.value) as StoredWebhook;
  } catch {
    return null;
  }
}

async function writeStored(db: Db, value: StoredWebhook) {
  const json = JSON.stringify(value);
  await db
    .insert(appSettings)
    .values({ key: SETTING, value: json })
    .onConflictDoUpdate({ target: appSettings.key, set: { value: json, updatedAt: new Date() } });
}

/** Clave para comprobar la firma de los avisos (null si aún no hay webhook). */
export async function webhookSecret(env: Env, db: Db): Promise<string | null> {
  const stored = await readStored(db);
  return stored ? decryptToken(stored.secretEnc, env.TOKEN_ENCRYPTION_KEY) : null;
}

/**
 * Crea el webhook si no existe (Polar solo da la clave de firma al crearlo, así que si hay uno que
 * no conocemos se borra y se crea otro) y lo reactiva si Polar lo desactivó. Lo llama el cron.
 */
export async function ensurePolarWebhook(env: Env, db: Db, fetcher: Fetch, now = Date.now()): Promise<string> {
  const credentials = polarCredentials(env);
  const url = webhookUrl(env);
  if (!credentials || !url) return "skipped";
  const stored = await readStored(db);
  if (stored && stored.url === url && now - stored.checkedAt < CHECK_EVERY_MS) return "fresh";

  const existing = await listWebhooks(fetcher, credentials);
  const ours = stored && stored.url === url ? existing.find((w) => w.id === stored.id) : undefined;
  if (ours) {
    if (!ours.active) await activateWebhook(fetcher, credentials);
    await writeStored(db, { ...stored!, checkedAt: now });
    return ours.active ? "ok" : "activated";
  }
  for (const w of existing) await deleteWebhook(fetcher, credentials, w.id);
  const created = await createWebhook(fetcher, credentials, url);
  await writeStored(db, {
    id: created.id,
    secretEnc: await encryptToken(created.secret, env.TOKEN_ENCRYPTION_KEY),
    url,
    checkedAt: now,
  });
  return "created";
}

/** Aviso EXERCISE: apunta el entreno y despierta la app. Devuelve qué se ha hecho (para tests y logs). */
export async function handleExerciseEvent(
  env: Env,
  db: Db,
  fetcher: Fetch,
  event: { polarUserId: string; exerciseId: string },
  wake: (userId: string, data: Record<string, string>) => void,
): Promise<string> {
  const connection = await db
    .select()
    .from(providerConnections)
    .where(and(eq(providerConnections.provider, "polar"), eq(providerConnections.externalUserId, event.polarUserId)))
    .get();
  if (!connection) return "unknown_user";

  const imported = await db
    .select({ id: activities.id })
    .from(activities)
    .where(and(eq(activities.userId, connection.userId), eq(activities.source, "polar"), eq(activities.externalId, event.exerciseId)))
    .get();
  if (imported) return "already_imported";

  try {
    const token = await decryptToken(connection.accessTokenEnc, env.TOKEN_ENCRYPTION_KEY);
    const exercise = await getExercise(fetcher, token, event.exerciseId);
    if (!exercise.hasRoute && !isMountainSport(exercise.sport)) return "ignored";
  } catch (err) {
    // Sin poder mirarlo, se intenta igual: la app decide
    if (err instanceof PolarError && (err.status === 401 || err.status === 403)) return "revoked";
    console.error("polar webhook: exercise", err);
  }

  await db
    .insert(polarPending)
    .values({ exerciseId: event.exerciseId, userId: connection.userId })
    .onConflictDoNothing();
  wake(connection.userId, { sync: "polar" });
  return "queued";
}

/**
 * Cron: entrenos avisados hace más de unos minutos que la app no ha subido (estaba cerrada del todo).
 * Se avisa con una notificación normal, una sola vez por usuario.
 */
export async function remindPendingPolar(env: Env, db: Db, fetcher: Fetch, now = Date.now()) {
  const due = await db.select().from(polarPending).where(lt(polarPending.receivedAt, new Date(now - PENDING_GRACE_MS)));
  if (!due.length) return { reminded: 0, imported: 0 };

  const imported = new Set(
    (
      await db
        .select({ externalId: activities.externalId })
        .from(activities)
        .where(
          and(
            eq(activities.source, "polar"),
            inArray(
              activities.externalId,
              due.map((d) => d.exerciseId),
            ),
          ),
        )
    ).map((r) => r.externalId),
  );
  const waiting = new Map<string, number>();
  for (const d of due) if (!imported.has(d.exerciseId)) waiting.set(d.userId, (waiting.get(d.userId) ?? 0) + 1);

  await db.delete(polarPending).where(
    inArray(
      polarPending.exerciseId,
      due.map((d) => d.exerciseId),
    ),
  );
  const canPush = !!(env.APNS_KEY && env.APNS_KEY_ID && env.APNS_TEAM_ID);
  for (const [userId, count] of canPush ? waiting : []) {
    await sendToUser(env, db, fetcher, userId, {
      title: count > 1 ? "Tienes salidas nuevas de Polar" : "Tienes una salida nueva de Polar",
      body: count > 1 ? "Abre Sarrio para subirlas a tu biblioteca" : "Abre Sarrio para subirla a tu biblioteca",
      data: { open: "polar" },
    }).catch((e) => console.error("polar reminder push", e));
  }
  return { reminded: waiting.size, imported: due.length - [...waiting.values()].reduce((a, b) => a + b, 0) };
}

/** Lo que hace el cron (cada pocos minutos). */
export async function polarCron(env: Env, db: Db, fetcher: Fetch, now = Date.now()) {
  const webhook = await ensurePolarWebhook(env, db, fetcher, now).catch((e) => {
    console.error("polar webhook: ensure", e);
    return "error";
  });
  const pending = await remindPendingPolar(env, db, fetcher, now);
  return { webhook, ...pending };
}
