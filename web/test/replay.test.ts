import { describe, expect, it } from "vitest";
import { MAX_POINTS, ReplayPlan, withoutKnots } from "../src/kit/replay/plan";
import { interpolateCamera, ReplayDirector, ReplayTimeline, shortestTurn, TOP_SUMMIT_DWELL, type ReplayFrame } from "../src/kit/replay/director";
import { lightPreset, sunElevation } from "../src/kit/replay/sun";
import { distance } from "../src/kit/geo";
import type { TrackPoint } from "../src/kit/types";

// Port de ReplayTests.swift: los mismos casos, para que el vuelo de la web sea el de la app.

/** Una subida en zigzag de ~6 km hacia el norte, con la cima a mitad de camino. */
function zigzagTrack(): TrackPoint[] {
  return Array.from({ length: 600 }, (_, i) => ({
    lat: 42.6 + i * 0.00009,
    lon: 0.65 + Math.sin(i / 25) * 0.002,
    ele: 1800 + 1500 * Math.sin((Math.PI * i) / 599),
    time: (1_784_000_000 + i * 30) * 1000,
  }));
}

const plan = (track = zigzagTrack(), summits: { lat: number; lon: number }[] = []) => ReplayPlan.create(track, summits)!;

describe("ReplayPlan", () => {
  it("mide y suaviza la ruta", () => {
    const p = plan();
    expect(p.points.length).toBeLessThanOrEqual(MAX_POINTS + 1);
    expect(p.length).toBeGreaterThan(5000);
    expect(p.length).toBeLessThan(9000);
    expect(p.cumulative.at(-1)).toBe(p.length);
    expect(p.extent).toBeGreaterThan(500);
    expect(Math.abs(p.elevation(p.length / 2)! - 3300)).toBeLessThan(30);
    expect(p.elevationGain(p.length)).toBeGreaterThan(1400);
  });

  it("sitúa las cumbres a lo largo de la ruta", () => {
    const track = zigzagTrack();
    const p = plan(track, [{ lat: track[300]!.lat, lon: track[300]!.lon }]);
    expect(p.summitDistances).toHaveLength(1);
    expect(Math.abs(p.summitDistances[0]! - p.length / 2)).toBeLessThan(p.length * 0.05);
  });

  it("quita los nudos del GPS", () => {
    const track: TrackPoint[] = Array.from({ length: 50 }, (_, i) => ({ lat: 42 + i * 0.0001, lon: 0 }));
    const stop = track[25]!;
    const knot = Array.from({ length: 20 }, (_, k) => ({ lat: stop.lat + 0.00006 * Math.cos(k), lon: 0.00008 * Math.sin(k) }));
    track.splice(26, 0, ...knot);
    const cleaned = withoutKnots(track);
    expect(cleaned.length).toBeLessThan(track.length - 10);
    expect(cleaned.at(-1)).toEqual(track.at(-1));
  });

  it("rechaza rutas degeneradas", () => {
    expect(ReplayPlan.create([{ lat: 42, lon: 0 }])).toBeNull();
    expect(ReplayPlan.create([{ lat: 0, lon: 0 }, { lat: 0, lon: 0 }])).toBeNull();
  });
});

describe("ReplayTimeline", () => {
  it("las fases siguen los tiempos de KM2", () => {
    const t = new ReplayTimeline(plan());
    expect(t.runStart).toBeCloseTo(0.8 + 4.2 + 0.8, 10);
    expect(t.run).toBeGreaterThanOrEqual(14);
    expect(t.run).toBeLessThanOrEqual(32);
    expect(t.distanceAtElapsed(0)).toBe(0);
    expect(t.distanceAtElapsed(t.runEnd + 1)).toBe(t.plan.length);
    let last = 0;
    for (let k = 0; k <= 200; k++) {
      const d = t.distanceAtRunTime((t.run * k) / 200);
      expect(d).toBeGreaterThanOrEqual(last - 1e-6);
      last = d;
    }
    expect(Math.abs(last - t.plan.length)).toBeLessThan(1e-6);
  });

  it("una ruta larga llega a los 32 s de marcha", () => {
    const long: TrackPoint[] = Array.from({ length: 1000 }, (_, i) => ({ lat: 42.4 + i * 0.00027, lon: 0.6 + Math.sin(i / 40) * 0.003, ele: 1500 + i }));
    const p = plan(long);
    expect(p.length).toBeGreaterThan(25_000);
    expect(new ReplayTimeline(p).run).toBe(32);
  });

  const timeNear = (t: ReplayTimeline, center: number, radius: number, steps = 4000) => {
    let inside = 0;
    for (let k = 0; k < steps; k++) if (Math.abs(t.distanceAtRunTime((t.run * k) / steps) - center) < radius) inside += t.run / steps;
    return inside;
  };

  it("frena en las cumbres", () => {
    const track = zigzagTrack();
    const plain = new ReplayTimeline(plan(track));
    const withSummit = new ReplayTimeline(plan(track, [{ lat: track[300]!.lat, lon: track[300]!.lon }]));
    const center = withSummit.plan.summitDistances[0]!;
    expect(timeNear(withSummit, center, 100)).toBeGreaterThan(1.8 * timeNear(plain, center, 100));
  });

  it("frena más y para en la cumbre más alta", () => {
    const track = zigzagTrack();
    const low = { lat: track[150]!.lat, lon: track[150]!.lon };
    const high = { lat: track[300]!.lat, lon: track[300]!.lon };
    const t = new ReplayTimeline(plan(track, [low, high]));
    const top = t.topSummitDistance!;
    expect(Math.abs(top - t.plan.summitDistances[1]!)).toBeLessThan(1);
    expect(timeNear(t, top, 100, 8000)).toBeGreaterThan(2 * timeNear(t, t.plan.summitDistances[0]!, 100, 8000));
    expect(timeNear(t, top, 30, 8000)).toBeGreaterThan(TOP_SUMMIT_DWELL * 0.7);
  });
});

describe("ReplayDirector", () => {
  it("la cámara se desliza sin saltos y no pierde al montañero", () => {
    const track = zigzagTrack();
    const p = plan(track, [{ lat: track[300]!.lat, lon: track[300]!.lon }]);
    const director = new ReplayDirector(new ReplayTimeline(p));
    const t = director.timeline;
    const dt = 1 / 60;
    let previous: ReplayFrame | null = null;
    let reachedSummit = false;
    for (let elapsed = 0; elapsed <= director.end + dt; elapsed += dt) {
      const f = director.frame(elapsed, dt);
      if (elapsed > t.runStart + 0.5 && elapsed < t.runEnd) {
        const offset = distance(f.camera.center.lat, f.camera.center.lon, f.hiker.lat, f.hiker.lon);
        expect(offset).toBeLessThanOrEqual(t.followDistance * 0.12 + 1);
        if (previous) expect(Math.abs(shortestTurn(previous.camera.heading, f.camera.heading))).toBeLessThanOrEqual(24 * dt + 1e-6);
      }
      if (f.summitsReached === 1) reachedSummit = true;
      previous = f;
    }
    expect(reachedSummit).toBe(true);
    expect(previous!.isOver).toBe(true);
    expect(previous!.trail).toBe(p.length);
  });

  it("interpola el zoom en escala logarítmica y gira por el lado corto", () => {
    const a = { center: { lat: 0, lon: 0 }, distance: 100, pitch: 0, heading: 350 };
    const b = { center: { lat: 1, lon: 1 }, distance: 10_000, pitch: 60, heading: 10 };
    const mid = interpolateCamera(a, b, 0.5);
    expect(Math.abs(mid.distance - 1000)).toBeLessThan(1);
    expect(Math.abs(mid.heading - 360)).toBeLessThan(1e-9);
    expect(mid.pitch).toBeLessThan(30);
    expect(interpolateCamera(a, b, 1).center).toEqual(b.center);
  });

  it("precarga un número razonable de vistas", () => {
    const t = new ReplayTimeline(plan());
    const cameras = ReplayDirector.preloadCameras(t);
    expect(cameras.length).toBeGreaterThan(10);
    expect(cameras.length).toBeLessThan(160);
    expect(ReplayDirector.startCameras(t).at(-1)).toEqual(t.overviewCamera);
  });
});

describe("SunPosition", () => {
  const aneto = { lat: 42.6311, lon: 0.6569 };
  it("alto a mediodía de verano y bajo el horizonte de noche", () => {
    const noon = 1_782_043_200_000;
    const night = 1_782_082_800_000;
    expect(sunElevation(aneto, noon)).toBeGreaterThan(65);
    expect(sunElevation(aneto, night)).toBeLessThan(-10);
    expect(lightPreset(aneto, noon)).toBe("day");
    expect(lightPreset(aneto, night)).toBe("night");
  });

  it("el horario de cámaras va en orden, cada 0,2 s y hasta el final", () => {
    const t = new ReplayTimeline(plan());
    const end = new ReplayDirector(t).end;
    const schedule = ReplayDirector.cameraSchedule(t);
    expect(schedule.length).toBeGreaterThan(end / 0.2 - 2);
    expect(schedule.every((s, i) => i === 0 || s.t > schedule[i - 1]!.t)).toBe(true);
    expect(schedule[0]!.t).toBe(0);
    expect(schedule.at(-1)!.t).toBeGreaterThan(end - 0.1);
    const late = ReplayDirector.cameraSchedule(t, { from: 5, until: 8, every: 1 });
    expect(late.map((s) => Math.round(s.t))).toEqual([5, 6, 7, 8]);
  });
});
