import { describe, expect, it } from "vitest";
import { slopeClass, slopeGradientExpression, slopeStops, slopeStopsForTrack } from "../src/kit/slope";
import { surroundingPeaks } from "../src/kit/surroundingPeaks";
import type { Peak, TrackPoint } from "../src/kit/types";

// Port de MapExtrasTests.swift: mismos casos y mismos resultados que la app.
describe("SlopeGradient", () => {
  it("umbrales de las clases", () => {
    expect([0, 4.99, 5, 9.99, 10, -12, 20, 30, -45].map(slopeClass)).toEqual([0, 0, 1, 1, 2, 2, 3, 4, 4]);
  });

  it("una ruta llana es llana en todas partes", () => {
    const d = Array.from({ length: 11 }, (_, i) => i * 100);
    const stops = slopeStops(d, d.map(() => 1000), 20);
    expect(stops).toHaveLength(21);
    expect(stops[0]!.progress).toBe(0);
    expect(stops.at(-1)!.progress).toBe(1);
    expect(stops.every((s) => s.grade === 0 && slopeClass(s.grade) === 0)).toBe(true);
  });

  it("subida y bajada constantes", () => {
    const d = Array.from({ length: 101 }, (_, i) => i * 10);
    const up = slopeStops(d, d.map((x) => 2000 + x * 0.25), 10);
    expect(up.every((s) => Math.abs(s.grade - 25) < 0.001 && slopeClass(s.grade) === 3)).toBe(true);
    const down = slopeStops(d, d.map((x) => 2000 - x * 0.12), 10);
    expect(down.every((s) => Math.abs(s.grade + 12) < 0.001 && slopeClass(s.grade) === 2)).toBe(true);
  });

  it("subida y luego llano cambia de color a lo largo de la línea", () => {
    const d = Array.from({ length: 101 }, (_, i) => i * 10);
    const stops = slopeStops(d, d.map((x) => (x <= 500 ? x * 0.35 : 175)), 20);
    expect(slopeClass(stops[2]!.grade)).toBe(4);
    expect(slopeClass(stops[18]!.grade)).toBe(0);
  });

  it("altitudes que faltan: se interpolan, o nada", () => {
    expect(slopeStops([0, 100, 200], [null, null, null])).toEqual([]);
    expect(slopeStops([0, 100, 200], [null, 1500, null])).toEqual([]);
    expect(slopeStops([0, 100, 200, 300], [1000, null, null, 1030], 3).every((s) => Math.abs(s.grade - 10) < 0.001)).toBe(true);
  });

  it("desde un track y como expresión de Mapbox", () => {
    const track: TrackPoint[] = Array.from({ length: 201 }, (_, i) => ({ lat: 42.6 + (i * 10) / 111_195, lon: 0.65, ele: 1500 + i * 10 * 0.15 }));
    const stops = slopeStopsForTrack(track, 20);
    expect(stops).toHaveLength(21);
    expect(stops.every((s) => slopeClass(s.grade) === 2)).toBe(true);
    const expr = slopeGradientExpression(stops)!;
    expect(expr.slice(0, 3)).toEqual(["interpolate", ["linear"], ["line-progress"]]);
    expect(expr).toHaveLength(3 + 21 * 2);
  });
});

describe("SurroundingPeaks", () => {
  const route = Array.from({ length: 61 }, (_, i) => ({ lat: 42.6 + i * 0.001, lon: 0.6569 }));
  const aneto = { lat: 42.6311, lon: 0.6569 };
  const peak = (id: number, name: string, ele: number | null, lat: number, lon: number): Peak => ({ id, name, ele, lat, lon });

  it("elige picos visibles sin repetir ni amontonar", () => {
    const candidates = [
      peak(1, "Aneto", 3404, 42.6311, 0.6569),
      peak(2, "Pico Coronas", 3293, 42.632, 0.657),
      peak(3, "Maladeta", 3308, 42.646, 0.64),
      peak(4, "Pico Maldito", 3350, 42.647, 0.642),
      peak(5, "Tempestades", 3290, 42.629, 0.67),
      peak(6, "Sin altitud", null, 42.62, 0.66),
      peak(7, "Lejano", 3000, 42.7, 0.75),
      peak(8, "  ", 3100, 42.61, 0.66),
    ];
    expect(surroundingPeaks(candidates, route, { excluding: [aneto] }).map((p) => p.name)).toEqual(["Pico Maldito", "Tempestades"]);
  });

  it("uno cerca y algo más bajo gana a uno más alto en el horizonte", () => {
    const k = 111_320 * Math.cos((42.63 * Math.PI) / 180);
    const candidates = [peak(1, "Lejos", 2600, 42.63, 0.6569 + 2000 / k), peak(2, "Cerca", 2500, 42.63, 0.6569 + 100 / k)];
    expect(surroundingPeaks(candidates, route, { limit: 1 }).map((p) => p.name)).toEqual(["Cerca"]);
  });

  it("respeta el límite y ordena por altitud", () => {
    const east = 500 / (111_320 * Math.cos((42.63 * Math.PI) / 180));
    const candidates = Array.from({ length: 30 }, (_, i) => peak(i, `Pico ${i}`, 2000 + i * 10, 42.6 + i * 0.009, 0.6569 + east));
    const chosen = surroundingPeaks(candidates, route, { limit: 5 });
    expect(chosen).toHaveLength(5);
    expect(chosen.map((p) => p.ele)).toEqual([...chosen.map((p) => p.ele)].sort((a, b) => b! - a!));
  });

  it("alrededor de una sola cima", () => {
    const candidates = [peak(1, "Aneto", 3404, 42.6311, 0.6569), peak(2, "Tempestades", 3290, 42.629, 0.67)];
    expect(surroundingPeaks(candidates, [aneto], { excluding: [aneto] }).map((p) => p.name)).toEqual(["Tempestades"]);
    expect(surroundingPeaks(candidates, [])).toEqual([]);
  });
});
