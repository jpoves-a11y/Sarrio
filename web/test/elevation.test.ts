import { describe, expect, it } from "vitest";
import { ElevationModel, ElevationMosaic, terrarium, tilePosition, tilesAround } from "../src/kit/elevation";

// Port de ElevationModelTests (PanoramaTests.swift).
describe("ElevationModel", () => {
  it("Web Mercator y las teselas alrededor", () => {
    const p = tilePosition(42.6311, 0.6569, 12);
    expect(Math.trunc(p.x)).toBe(2055);
    const tiles = tilesAround(42.6311, 0.6569, 12_000, 12);
    expect(tiles.some((t) => t.x === Math.trunc(p.x) && t.y === Math.trunc(p.y))).toBe(true);
    expect(tiles.length).toBeGreaterThanOrEqual(9);
  });

  it("decodifica Terrarium", () => {
    const rgba = new Uint8Array([141, 76, 0, 255, 128, 0, 0, 255, 127, 255, 128, 255, 0, 0, 0, 255]);
    const tile = terrarium(0, 0, 0, 2, rgba)!;
    expect([...tile.heights]).toEqual([3404, 0, -0.5, -32768]);
    expect(terrarium(0, 0, 0, 2, new Uint8Array([1, 2, 3]))).toBeNull();
  });

  it("el mosaico lee entre teselas y sabe dónde acaba", () => {
    const west = { zoom: 1, x: 0, y: 0, size: 4, heights: new Float32Array(16).fill(100) };
    const east = { zoom: 1, x: 1, y: 0, size: 4, heights: new Float32Array(16).fill(300) };
    const mosaic = ElevationMosaic.from([west, east])!;
    expect(mosaic.elevation(40, -90)!).toBeCloseTo(100, 3);
    expect(mosaic.elevation(40, 90)!).toBeCloseTo(300, 3);
    expect(mosaic.elevation(40, 0)!).toBeCloseTo(200, 3);
    expect(mosaic.elevation(-40, 10)).toBeNull();
    expect(new ElevationModel([mosaic]).elevation(40, 90)!).toBeCloseTo(300, 3);
    expect(ElevationModel.empty.elevation(40, 90)).toBeNull();
  });
});
