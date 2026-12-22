import { describe, expect, it } from "vitest";
import { orbit, pivotInView, type OrbitCamera } from "../src/kit/orbit";

// Mismos casos y valores que PivotOrbitTests.swift.
const near = (a: number, b: number, eps = 1e-6) => expect(Math.abs(a - b)).toBeLessThan(eps);
const length = (v: [number, number, number]) => Math.hypot(v[0], v[1], v[2]);

/** Cámaras y giros fijos (los mismos en Swift). */
const CASES: [OrbitCamera, number, number][] = [
  [{ offset: [0, -1000, 1000], bearing: 0, pitch: 45 }, 30, 10],
  [{ offset: [350, -820, 640], bearing: 12, pitch: 52 }, -75, -20],
  [{ offset: [-1200, 300, 2500], bearing: 260, pitch: 30 }, 140, 25],
  [{ offset: [80, 40, 900], bearing: 95, pitch: 5 }, 10, 40],
  [{ offset: [-60, -2400, 410], bearing: 333, pitch: 78 }, -200, -60],
];

describe("PivotOrbit", () => {
  it("el pivote no se mueve en la pantalla y la distancia se conserva", () => {
    for (const [camera, db, dp] of CASES) {
      const before = pivotInView(camera);
      const after = orbit(camera, db, dp);
      const seen = pivotInView(after);
      for (let i = 0; i < 3; i++) near(seen[i]!, before[i]!, 1e-6);
      near(length(after.offset), length(camera.offset), 1e-6);
    }
  });

  it("casos exactos", () => {
    const start: OrbitCamera = { offset: [0, -1000, 1000], bearing: 0, pitch: 45 };
    // +90° de rumbo: 1 km al oeste, mirando al este
    const turned = orbit(start, 90, 0);
    near(turned.offset[0], -1000);
    near(turned.offset[1], 0);
    near(turned.offset[2], 1000);
    expect(turned.bearing).toBe(90);
    // +15° de inclinación: 1.224,7 m en horizontal y 707,1 m de altura
    const tilted = orbit(start, 0, 15);
    near(tilted.offset[0], 0);
    near(tilted.offset[1], -1224.7449, 1e-3);
    near(tilted.offset[2], 707.1068, 1e-3);
    expect(tilted.pitch).toBe(60);
    // Una vuelta entera la deja igual
    const round = orbit(start, 360, 0);
    for (let i = 0; i < 3; i++) near(round.offset[i]!, start.offset[i]!);
    near(round.bearing, 0);
  });

  it("la inclinación no pasa de 85° ni baja de 0°", () => {
    const start: OrbitCamera = { offset: [0, -1000, 1000], bearing: 0, pitch: 45 };
    const top = orbit(start, 0, 70);
    expect(top.pitch).toBe(85);
    const seen = pivotInView(top);
    pivotInView(start).forEach((v, i) => near(seen[i]!, v));
    expect(orbit(start, 0, -90).pitch).toBe(0);
  });
});
