import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";
import { createTestApp } from "./helpers";
import { webLogins } from "../src/db/schema";
import { deviceLabel } from "../src/lib/userAgent";
import { normalizeCode } from "../src/routes/webLogin";

type Start = { code: string; pollToken: string; expiresAt: number; deviceLabel: string; qrUrl: string };

describe("acceso a la web con el iPhone", () => {
  it("la web espera, el iPhone aprueba y la web recibe una sesión una sola vez", async () => {
    const { request, signIn } = await createTestApp();
    const { token: phone, user } = await signIn("001", "Lucía");

    const start = await request("POST", "/v1/auth/web/start");
    expect(start.status).toBe(201);
    const s = (await start.json()) as Start;
    expect(s.code).toMatch(/^[2-9A-HJKMNP-Z]{8}$/);
    expect(s.qrUrl).toBe(`sarrio://ordenador?code=${s.code}`);
    expect(s.expiresAt).toBeGreaterThan(Date.now());

    expect((await request("POST", "/v1/auth/web/poll", { body: { pollToken: s.pollToken } })).status).toBe(202);

    // El iPhone ve qué ordenador es, también con el código escrito a mano (minúsculas y guion)
    const typed = `${s.code.slice(0, 4)}-${s.code.slice(4)}`.toLowerCase();
    const peek = await request("GET", `/v1/auth/web/${typed}`, { token: phone });
    expect(peek.status).toBe(200);
    expect(((await peek.json()) as any).deviceLabel).toBeTypeOf("string");
    expect((await request("POST", "/v1/auth/web/approve", { token: phone, body: { code: typed } })).status).toBe(204);
    // Ya aprobado: no se puede aprobar otra vez
    expect((await request("POST", "/v1/auth/web/approve", { token: phone, body: { code: s.code } })).status).toBe(404);

    const done = await request("POST", "/v1/auth/web/poll", { body: { pollToken: s.pollToken } });
    expect(done.status).toBe(200);
    const session = (await done.json()) as { token: string; user: { id: string } };
    expect(session.user.id).toBe(user.id);
    expect((await request("GET", "/v1/me", { token: session.token })).status).toBe(200);

    // La sesión se entrega una vez
    expect((await request("POST", "/v1/auth/web/poll", { body: { pollToken: s.pollToken } })).status).toBe(410);
  });

  it("aprobar exige sesión y un código vigente", async () => {
    const { request, signIn, db } = await createTestApp();
    const { token: phone } = await signIn("001");
    const s = (await (await request("POST", "/v1/auth/web/start")).json()) as Start;

    expect((await request("POST", "/v1/auth/web/approve", { body: { code: s.code } })).status).toBe(401);
    expect((await request("POST", "/v1/auth/web/approve", { token: phone, body: { code: "ZZZZZZZZ" } })).status).toBe(404);
    expect((await request("POST", "/v1/auth/web/approve", { token: phone, body: { code: "123" } })).status).toBe(404);

    // Caducado
    await db.update(webLogins).set({ expiresAt: new Date(Date.now() - 1000) }).where(eq(webLogins.code, s.code));
    expect((await request("POST", "/v1/auth/web/approve", { token: phone, body: { code: s.code } })).status).toBe(404);
    expect((await request("POST", "/v1/auth/web/poll", { body: { pollToken: s.pollToken } })).status).toBe(410);
  });

  it("un pollToken ajeno o inventado no da sesión", async () => {
    const { request, signIn } = await createTestApp();
    const { token: phone } = await signIn("001");
    const a = (await (await request("POST", "/v1/auth/web/start")).json()) as Start;
    const b = (await (await request("POST", "/v1/auth/web/start")).json()) as Start;
    expect(a.code).not.toBe(b.code);
    await request("POST", "/v1/auth/web/approve", { token: phone, body: { code: a.code } });

    expect((await request("POST", "/v1/auth/web/poll", { body: { pollToken: b.pollToken } })).status).toBe(202);
    expect((await request("POST", "/v1/auth/web/poll", { body: { pollToken: "x".repeat(43) } })).status).toBe(410);
    expect((await request("POST", "/v1/auth/web/poll", { body: {} })).status).toBe(400);
  });

  it("normaliza los códigos", () => {
    expect(normalizeCode("k7qf-m2xp")).toBe("K7QFM2XP");
    expect(normalizeCode(" K7QF M2XP ")).toBe("K7QFM2XP");
    expect(normalizeCode("K7QF-M2X0")).toBeNull(); // el 0 no existe
    expect(normalizeCode(42)).toBeNull();
  });

  it("describe el ordenador por su navegador", () => {
    expect(
      deviceLabel("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36"),
    ).toBe("Chrome en macOS");
    expect(deviceLabel("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15")).toBe(
      "Safari en macOS",
    );
    expect(deviceLabel("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0 Safari/537.36 Edg/131.0")).toBe("Edge en Windows");
    expect(deviceLabel("Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0")).toBe("Firefox en Linux");
    expect(deviceLabel(undefined)).toBe("Un navegador");
  });
});

describe("GET /v1/config", () => {
  it("da el token de Mapbox de la web", async () => {
    const { request } = await createTestApp({ env: { MAPBOX_WEB_TOKEN: "pk.test" } });
    expect(await (await request("GET", "/v1/config")).json()).toEqual({ mapboxToken: "pk.test" });
  });
});
