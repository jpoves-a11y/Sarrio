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
