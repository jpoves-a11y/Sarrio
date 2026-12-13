import { describe, expect, it } from "vitest";
import { exportPKCS8, generateKeyPair } from "jose";
import { eq } from "drizzle-orm";
import { createTestApp, testEnv } from "./helpers";
import { activities, appSettings, devices, polarPending, providerConnections } from "../src/db/schema";
import { encryptToken } from "../src/lib/crypto";
import { webhookSignature } from "../src/services/polar";
import { PENDING_GRACE_MS, polarCron } from "../src/services/polarWebhook";
import type { Env } from "../src/env";

const API = "https://www.polaraccesslink.com/v3";

type Call = { url: string; method: string; headers: Record<string, string>; body?: string };

/** Polar y APNs falsos. */
function fakeServices(state: { webhooks?: { id: string; url: string; events: string[]; active: boolean }[]; exercise?: Record<string, unknown> } = {}) {
  const calls: Call[] = [];
  let webhooks = state.webhooks ?? [];
  const fake: typeof fetch = async (input, init) => {
    const url = String(input);
    const method = init?.method ?? "GET";
    const headers = Object.fromEntries(new Headers(init?.headers).entries());
    calls.push({ url, method, headers, body: init?.body?.toString() });
    if (url.startsWith("https://api.push.apple.com") || url.startsWith("https://api.sandbox.push.apple.com")) return new Response("", { status: 200 });
    if (url === `${API}/webhooks` && method === "GET") return Response.json({ data: webhooks });
    if (url === `${API}/webhooks` && method === "POST") {
      const body = JSON.parse(String(init?.body));
      webhooks = [{ id: "wh-new", url: body.url, events: body.events, active: true }];
      return Response.json({ data: { id: "wh-new", events: body.events, url: body.url, signature_secret_key: "s3cr3t" } }, { status: 201 });
    }
    if (url.startsWith(`${API}/webhooks/`) && method === "DELETE") {
      webhooks = webhooks.filter((w) => !url.endsWith(`/${w.id}`));
      return new Response(null, { status: 204 });
    }
    if (url === `${API}/webhooks/activate`) return new Response(null, { status: 204 });
    if (url.startsWith(`${API}/exercises/`)) {
      return Response.json(state.exercise ?? { id: "ex9", start_time: "2026-12-12T09:00:00", sport: "HIKING", has_route: true });
    }
    return new Response("not found", { status: 404 });
  };
  return { fake, calls };
}

async function apnsEnv() {
  const { privateKey } = await generateKeyPair("ES256", { extractable: true });
  return { APNS_KEY: await exportPKCS8(privateKey), APNS_KEY_ID: "KEY123", APNS_TEAM_ID: "TEAM123" };
}

const POLAR_ENV = { POLAR_CLIENT_ID: "client-1", POLAR_CLIENT_SECRET: "secret-1", PUBLIC_API_URL: "https://api.test" };

async function setup(state: Parameters<typeof fakeServices>[0] = {}) {
  const { fake, calls } = fakeServices(state);
  const extra = { ...POLAR_ENV, ...(await apnsEnv()) };
  const t = await createTestApp({ fetch: fake, env: extra as Partial<Env> });
  const env = { ...testEnv, ...extra } as Env;
  const ana = await t.signIn("ana", "Ana");
  await t.db.insert(providerConnections).values({
    userId: ana.user.id,
    provider: "polar",
    externalUserId: "4242",
    accessTokenEnc: await encryptToken("polar-token", env.TOKEN_ENCRYPTION_KEY),
  });
  await t.db.insert(devices).values({ token: "device-ana", userId: ana.user.id, environment: "production" });
  const post = (body: unknown, signature?: string) => {
    const raw = JSON.stringify(body);
    return t.app.request(
      "/v1/providers/polar/webhook",
      {
        method: "POST",
        headers: { "Content-Type": "application/json", ...(signature ? { "Polar-Webhook-Signature": signature } : {}) },
        body: raw,
      },
      env,
    );
  };
  const signed = async (body: unknown) => post(body, await webhookSignature("s3cr3t", JSON.stringify(body)));
  return { ...t, env, ana, calls, fake, post, signed };
}

const exerciseEvent = { event: "EXERCISE", user_id: 4242, entity_id: "ex9", timestamp: "2026-12-12T12:00:00Z", url: `${API}/exercises/ex9` };

describe("Polar webhook: registration (cron)", () => {
  it("creates the webhook once, stores its secret encrypted and only rechecks every few hours", async () => {
    const t = await setup();
    const now = Date.now();
    expect((await polarCron(t.env, t.db, t.fake, now)).webhook).toBe("created");
    const create = t.calls.find((c) => c.url === `${API}/webhooks` && c.method === "POST")!;
    expect(JSON.parse(create.body!)).toEqual({ events: ["EXERCISE"], url: "https://api.test/v1/providers/polar/webhook" });
    expect(create.headers.authorization).toBe(`Basic ${btoa("client-1:secret-1")}`);
    const stored = await t.db.select().from(appSettings).where(eq(appSettings.key, "polar_webhook")).get();
    expect(stored!.value).not.toContain("s3cr3t");

    expect((await polarCron(t.env, t.db, t.fake, now + 60_000)).webhook).toBe("fresh");
    expect((await polarCron(t.env, t.db, t.fake, now + 7 * 3600_000)).webhook).toBe("ok");
  });

  it("replaces a webhook whose secret it does not know", async () => {
    const t = await setup({ webhooks: [{ id: "old", url: "https://elsewhere", events: ["EXERCISE"], active: true }] });
    expect((await polarCron(t.env, t.db, t.fake)).webhook).toBe("created");
    expect(t.calls.some((c) => c.method === "DELETE" && c.url === `${API}/webhooks/old`)).toBe(true);
  });

  it("does nothing without Polar credentials", async () => {
    const t = await setup();
    const env = { ...t.env, POLAR_CLIENT_ID: undefined } as Env;
    expect((await polarCron(env, t.db, t.fake)).webhook).toBe("skipped");
  });
});

describe("Polar webhook: events", () => {
  it("answers the PING sent while creating the webhook", async () => {
    const t = await setup();
    expect((await t.post({ event: "PING", timestamp: "2026-12-12T12:00:00Z" })).status).toBe(200);
  });

  it("rejects unsigned or badly signed events", async () => {
    const t = await setup();
    await polarCron(t.env, t.db, t.fake);
    expect((await t.post(exerciseEvent)).status).toBe(401);
    expect((await t.post(exerciseEvent, "00".repeat(32))).status).toBe(401);
  });

  it("queues a new outing and wakes the app with a silent push", async () => {
    const t = await setup();
    await polarCron(t.env, t.db, t.fake);
    expect((await t.signed(exerciseEvent)).status).toBe(200);
    const pending = await t.db.select().from(polarPending);
    expect(pending).toMatchObject([{ exerciseId: "ex9", userId: t.ana.user.id }]);
    // La notificación sale sin hacer esperar a Polar (waitUntil)
    await new Promise((r) => setTimeout(r, 50));
    const push = t.calls.find((c) => c.url === "https://api.push.apple.com/3/device/device-ana")!;
    expect(push.headers["apns-push-type"]).toBe("background");
    expect(push.headers["apns-priority"]).toBe("5");
    expect(JSON.parse(push.body!)).toEqual({ aps: { "content-available": 1 }, sync: "polar" });
  });

  it("ignores workouts the app would not upload, unknown users and imported ones", async () => {
    const t = await setup({ exercise: { id: "ex9", sport: "RUNNING", has_route: false } });
    await polarCron(t.env, t.db, t.fake);
    await t.signed(exerciseEvent);
    await t.signed({ ...exerciseEvent, user_id: 1 });
    await new Promise((r) => setTimeout(r, 50));
    expect(await t.db.select().from(polarPending)).toEqual([]);
    expect(t.calls.some((c) => c.url.includes("push.apple.com"))).toBe(false);
  });
});

describe("Polar webhook: reminders (cron)", () => {
  it("tells the user to open the app when it could not upload the outing", async () => {
    const t = await setup();
    await polarCron(t.env, t.db, t.fake);
    await t.signed(exerciseEvent);
    const now = Date.now();
    expect((await polarCron(t.env, t.db, t.fake, now)).reminded).toBe(0);

    const result = await polarCron(t.env, t.db, t.fake, now + PENDING_GRACE_MS + 60_000);
    expect(result.reminded).toBe(1);
    const alert = t.calls.filter((c) => c.url.includes("push.apple.com")).at(-1)!;
    expect(alert.headers["apns-push-type"]).toBe("alert");
    expect(JSON.parse(alert.body!)).toMatchObject({ aps: { alert: { title: "Tienes una salida nueva de Polar" } }, open: "polar" });
    expect(await t.db.select().from(polarPending)).toEqual([]);
  });

  it("stays quiet when the app already uploaded it", async () => {
    const t = await setup();
    await polarCron(t.env, t.db, t.fake);
    await t.signed(exerciseEvent);
    await t.db.insert(activities).values({
      id: "act1",
      userId: t.ana.user.id,
      source: "polar",
      externalId: "ex9",
      sportType: "hiking",
      startAt: new Date(),
      visibility: "friends",
    } as typeof activities.$inferInsert);
    const result = await polarCron(t.env, t.db, t.fake, Date.now() + PENDING_GRACE_MS + 60_000);
    expect(result).toMatchObject({ reminded: 0, imported: 1 });
  });
});
