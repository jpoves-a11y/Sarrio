import { describe, expect, it } from "vitest";
import { createTestApp } from "./helpers";
import { peaks } from "../src/db/schema";

const ANETO = { id: 1001, name: "Aneto", ele: 3404, lat: 42.6311, lon: 0.6569, geohash: "sp86w" };
const MALADETA = { id: 1002, name: "Maladeta", ele: 3308, lat: 42.6467, lon: 0.6378, geohash: "sp86x" };

const route = (extra: Record<string, unknown> = {}) => ({
  externalId: "file:wikiloc-aneto",
  title: "Aneto por La Besurta (Wikiloc)",
  sportType: "hiking",
  distanceM: 14800,
  elevGainM: 1500,
  elevLossM: 1500,
  track: [
    [42.6476, 0.6626, 1900],
    [42.64, 0.66, 2400],
    [42.6312, 0.657, 3398],
    [42.6476, 0.6626, 1900],
  ],
  peakIds: [ANETO.id, MALADETA.id, 999999],
  ...extra,
});

async function setup() {
  const t = await createTestApp();
  await t.db.insert(peaks).values([ANETO, MALADETA]);
  const ana = await t.signIn("ana", "Ana");
  const bea = await t.signIn("bea", "Bea");
  return { ...t, ana, bea };
}

describe("/v1/routes", () => {
  it("saves a route with only the peaks it passes", async () => {
    const { request, ana } = await setup();
    const res = await request("POST", "/v1/routes", { token: ana.token, body: route() });
    expect(res.status).toBe(201);
    const body = (await res.json()) as any;
    expect(body.created).toBe(true);
    expect(body.route.peaks.map((p: any) => p.name)).toEqual(["Aneto"]);
    expect(body.route.elevLossM).toBe(1500);
  });

  it("does not save the same file twice", async () => {
    const { request, ana } = await setup();
    const first = (await (await request("POST", "/v1/routes", { token: ana.token, body: route() })).json()) as any;
    const again = await request("POST", "/v1/routes", { token: ana.token, body: route() });
    expect(again.status).toBe(200);
    expect(((await again.json()) as any).route.id).toBe(first.route.id);
  });

  it("lists, reads, renames and deletes only your own routes", async () => {
    const { request, ana, bea } = await setup();
    const { route: saved } = (await (await request("POST", "/v1/routes", { token: ana.token, body: route() })).json()) as any;

    const list = (await (await request("GET", "/v1/routes", { token: ana.token })).json()) as any;
    expect(list.routes.map((r: any) => r.id)).toEqual([saved.id]);
    expect(((await (await request("GET", "/v1/routes", { token: bea.token })).json()) as any).routes).toEqual([]);

    const detail = (await (await request("GET", `/v1/routes/${saved.id}`, { token: ana.token })).json()) as any;
    expect(detail.track[0]).toHaveLength(4);
    expect(detail.track[0][2].slice(0, 3)).toEqual([42.6312, 0.657, 3398]);

    expect((await request("GET", `/v1/routes/${saved.id}`, { token: bea.token })).status).toBe(404);
    expect((await request("DELETE", `/v1/routes/${saved.id}`, { token: bea.token })).status).toBe(404);

    const renamed = (await (await request("PATCH", `/v1/routes/${saved.id}`, { token: ana.token, body: { title: "Aneto en julio" } })).json()) as any;
    expect(renamed.route.title).toBe("Aneto en julio");

    expect((await request("DELETE", `/v1/routes/${saved.id}`, { token: ana.token })).status).toBe(204);
    expect((await request("GET", `/v1/routes/${saved.id}`, { token: ana.token })).status).toBe(404);
  });

  it("saves a designed route with its waypoints and stats, and updates it", async () => {
    const { request, ana, bea } = await setup();
    const waypoints = [
      { id: "a", lat: 42.6476, lon: 0.6626, kind: "start", mode: "trails", name: "Besurta" },
      { id: "b", lat: 42.6312, lon: 0.657, kind: "summit", peakId: ANETO.id, ele: 3404, name: "Aneto" },
    ];
    const stats = { distance: 14800, kinds: { path: 9000, track: 5800 }, warnings: ["400 m de T4 o más"] };
    const created = await request("POST", "/v1/routes", {
      token: ana.token,
      body: route({ externalId: "design:1", origin: "designed", waypoints, stats, title: "Aneto desde la Besurta" }),
    });
    expect(created.status).toBe(201);
    const { route: saved } = (await created.json()) as any;
    expect(saved.origin).toBe("designed");
    expect(saved.waypoints).toHaveLength(2);
    expect(saved.waypoints[1]).toMatchObject({ kind: "summit", peakId: ANETO.id, mode: "trails" });
    expect(saved.stats.kinds.track).toBe(5800);

    // La lista va sin estadísticas ni puntos (ligera)
    const list = (await (await request("GET", "/v1/routes", { token: ana.token })).json()) as any;
    expect(list.routes[0].origin).toBe("designed");
    expect(list.routes[0].stats).toBeUndefined();

    // Editar: otra ruta, otro nombre y otras estadísticas
    const edited = await request("PUT", `/v1/routes/${saved.id}`, {
      token: ana.token,
      body: route({
        origin: "designed",
        title: "Aneto por el Portillón",
        waypoints: [...waypoints, { lat: 42.64, lon: 0.66, kind: "via" }],
        stats: { distance: 16000 },
        distanceM: 16000,
        track: [[42.6476, 0.6626, 1900], [42.64, 0.66, 2400], [42.6312, 0.657, 3398]],
      }),
    });
    expect(edited.status).toBe(200);
    const after = (await edited.json()) as any;
    expect(after.route.title).toBe("Aneto por el Portillón");
    expect(after.route.waypoints).toHaveLength(3);
    expect(after.route.stats).toEqual({ distance: 16000 });
    expect(after.route.updatedAt).toBeGreaterThan(0);
    const detail = (await (await request("GET", `/v1/routes/${saved.id}`, { token: ana.token })).json()) as any;
    expect(detail.track[0]).toHaveLength(3);
    expect(detail.route.distanceM).toBe(16000);

    // Solo su dueño
    expect((await request("PUT", `/v1/routes/${saved.id}`, { token: bea.token, body: route() })).status).toBe(404);
    expect((await request("PUT", `/v1/routes/${saved.id}`, { body: route() })).status).toBe(401);
  });

  it("rejects bad waypoints and oversized stats", async () => {
    const { request, ana } = await setup();
    const bad = async (extra: Record<string, unknown>) =>
      (await request("POST", "/v1/routes", { token: ana.token, body: route({ externalId: "design:x", ...extra }) })).status;
    expect(await bad({ waypoints: [{ lat: 95, lon: 0, kind: "start" }] })).toBe(400);
    expect(await bad({ waypoints: [{ lat: 42, lon: 0, kind: "teleport" }] })).toBe(400);
    expect(await bad({ waypoints: Array.from({ length: 41 }, () => ({ lat: 42, lon: 0, kind: "via" })) })).toBe(400);
    expect(await bad({ stats: { notes: "x".repeat(25_000) } })).toBe(400);
    expect(await bad({ stats: [1, 2] })).toBe(400);
    expect(await bad({ origin: "stolen" })).toBe(400);
  });

  it("validates the payload and requires a session", async () => {
    const { request, ana } = await setup();
    const bad = async (extra: Record<string, unknown>) =>
      (await request("POST", "/v1/routes", { token: ana.token, body: route(extra) })).status;
    expect(await bad({ track: [[42.6, 0.6]] })).toBe(400);
    expect(await bad({ sportType: "Hiking!" })).toBe(400);
    expect(await bad({ peakIds: ["x"] })).toBe(400);
    expect(await bad({ distanceM: -1 })).toBe(400);
    expect((await request("GET", "/v1/routes")).status).toBe(401);
  });
});
