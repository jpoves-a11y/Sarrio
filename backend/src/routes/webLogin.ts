import { and, eq, gt, lt } from "drizzle-orm";
import { Hono } from "hono";
import type { AppBindings } from "../env";
import type { Db } from "../db/client";
import { sha256Hex } from "../auth/apple";
import { issueSessionToken, requireAuth, WEB_SESSION_TTL } from "../auth/session";
import { users, webLogins } from "../db/schema";
import { newId } from "../lib/ids";
import { deviceLabel } from "../lib/userAgent";
import { toMe } from "../services/users";

/**
 * Entrar en la web desde un ordenador confirmándolo con el iPhone (como WhatsApp Web):
 *
 * 1. La web pide `POST /v1/auth/web/start` y enseña el código en un QR (`sarrio://ordenador?code=…`).
 * 2. El iPhone, con su sesión, mira de qué ordenador se trata (`GET /v1/auth/web/:code`) y lo
 *    aprueba (`POST /v1/auth/web/approve`).
 * 3. La web, que consulta `POST /v1/auth/web/poll` con su `pollToken`, recibe una sesión de 30 días.
 */
export const webLoginRoutes = new Hono<AppBindings>();

/** Sin 0/O, 1/I/L: se puede dictar y escribir sin dudas. */
const CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
const CODE_LENGTH = 8;
export const WEB_LOGIN_TTL_MS = 5 * 60 * 1000;

function randomCode(): string {
  let out = "";
  while (out.length < CODE_LENGTH) {
    for (const byte of crypto.getRandomValues(new Uint8Array(16))) {
      // Rechazo para que todas las letras salgan igual de a menudo
      if (byte < 248 && out.length < CODE_LENGTH) out += CODE_ALPHABET[byte % CODE_ALPHABET.length];
    }
  }
  return out;
}

/** «k7qf-m2xp» → «K7QFM2XP». */
export function normalizeCode(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const code = raw.toUpperCase().replace(/[^0-9A-Z]/g, "");
  if (code.length !== CODE_LENGTH || [...code].some((ch) => !CODE_ALPHABET.includes(ch))) return null;
  return code;
}

function randomToken(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** Nuevo acceso pendiente. Sin sesión: lo pide la web antes de entrar. */
webLoginRoutes.post("/start", async (c) => {
  const db = c.var.db;
  const now = Date.now();
  await db.delete(webLogins).where(lt(webLogins.expiresAt, new Date(now)));

  const pollToken = randomToken();
  const expiresAt = now + WEB_LOGIN_TTL_MS;
  const label = deviceLabel(c.req.header("User-Agent"));
  for (let attempt = 0; attempt < 5; attempt++) {
    const code = randomCode();
    const taken = await db.select({ id: webLogins.id }).from(webLogins).where(eq(webLogins.code, code)).get();
    if (taken) continue;
    await db.insert(webLogins).values({
      id: newId(),
      code,
      pollSecretHash: await sha256Hex(pollToken),
      deviceLabel: label,
      expiresAt: new Date(expiresAt),
    });
    return c.json({ code, pollToken, expiresAt, deviceLabel: label, qrUrl: `sarrio://ordenador?code=${code}` }, 201);
  }
  return c.json({ error: "try_again" }, 503);
});

/** Acceso pendiente y vigente con ese código (que nadie haya aprobado aún). */
async function pendingByCode(db: Db, code: string) {
  return db
    .select()
    .from(webLogins)
    .where(and(eq(webLogins.code, code), gt(webLogins.expiresAt, new Date())))
    .get()
    .then((row) => (row && row.userId == null ? row : undefined));
}

/** El iPhone mira qué ordenador quiere entrar antes de aprobarlo. */
webLoginRoutes.get("/:code", requireAuth, async (c) => {
  const code = normalizeCode(c.req.param("code"));
  const row = code ? await pendingByCode(c.var.db, code) : undefined;
  if (!row) return c.json({ error: "not_found" }, 404);
  return c.json({ deviceLabel: row.deviceLabel, expiresAt: row.expiresAt.getTime() });
});

/** El iPhone aprueba el acceso con su sesión. Body: `{ code }`. */
webLoginRoutes.post("/approve", requireAuth, async (c) => {
  const body = await c.req.json<{ code?: unknown }>().catch(() => null);
  const code = normalizeCode(body?.code);
  const row = code ? await pendingByCode(c.var.db, code) : undefined;
  if (!row) return c.json({ error: "not_found" }, 404);
  await c.var.db.update(webLogins).set({ userId: c.var.userId }).where(eq(webLogins.id, row.id));
  return c.body(null, 204);
});

/**
 * La web pregunta si ya la han aprobado. Body: `{ pollToken }`.
 * 202 mientras espera; 200 con la sesión (una sola vez); 410 si caducó o ya se usó.
 */
webLoginRoutes.post("/poll", async (c) => {
  const body = await c.req.json<{ pollToken?: unknown }>().catch(() => null);
  if (typeof body?.pollToken !== "string" || body.pollToken.length < 20 || body.pollToken.length > 100)
    return c.json({ error: "invalid_poll_token" }, 400);
  const db = c.var.db;
  const row = await db
    .select()
    .from(webLogins)
    .where(eq(webLogins.pollSecretHash, await sha256Hex(body.pollToken)))
    .get();
  if (!row) return c.json({ error: "expired" }, 410);
  if (row.userId == null) {
    if (row.expiresAt.getTime() <= Date.now()) {
      await db.delete(webLogins).where(eq(webLogins.id, row.id));
      return c.json({ error: "expired" }, 410);
    }
    return c.json({ status: "pending" }, 202);
  }
  await db.delete(webLogins).where(eq(webLogins.id, row.id));
  const user = await db.select().from(users).where(eq(users.id, row.userId)).get();
  if (!user) return c.json({ error: "expired" }, 410);
  const token = await issueSessionToken(user.id, c.env.JWT_SECRET, WEB_SESSION_TTL);
  return c.json({ token, user: toMe(user) });
});
