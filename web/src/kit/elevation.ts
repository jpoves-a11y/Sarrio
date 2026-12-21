/**
 * El relieve de una zona (port de `ElevationModel.swift`): teselas Terrarium de los Terrain Tiles
 * abiertos de AWS en Web Mercator, juntas en un mosaico y leídas con interpolación bilineal.
 */

/** Posición normalizada (0…1 en x e y) de un punto en el mundo de Web Mercator. */
export function normalized(lat: number, lon: number): { x: number; y: number } {
  const clamped = (Math.min(85.05112878, Math.max(-85.05112878, lat)) * Math.PI) / 180;
  return { x: (lon + 180) / 360, y: (1 - Math.log(Math.tan(clamped) + 1 / Math.cos(clamped)) / Math.PI) / 2 };
}

/** Posición fraccionaria en teselas de `zoom` (la parte entera es la tesela). */
export function tilePosition(lat: number, lon: number, zoom: number) {
  const p = normalized(lat, lon);
  const n = 2 ** zoom;
  return { x: p.x * n, y: p.y * n };
}

/** Las teselas de `zoom` que cubren un círculo de `radius` metros alrededor de un punto. */
export function tilesAround(lat: number, lon: number, radius: number, zoom: number): { x: number; y: number }[] {
  const dLat = radius / 111_320, dLon = radius / (111_320 * Math.max(0.05, Math.cos((lat * Math.PI) / 180)));
  const a = tilePosition(Math.min(85, lat + dLat), lon - dLon, zoom);
  const b = tilePosition(Math.max(-85, lat - dLat), lon + dLon, zoom);
  const n = 2 ** zoom;
  const out: { x: number; y: number }[] = [];
  for (let y = Math.max(0, Math.trunc(a.y)); y <= Math.min(n - 1, Math.trunc(b.y)); y++)
    for (let x = Math.floor(a.x); x <= Math.floor(b.x); x++) out.push({ x: ((x % n) + n) % n, y });
  return out;
}

/** Una tesela de relieve: alturas en metros, `size`×`size`, fila a fila desde arriba. */
export interface ElevationTile {
  zoom: number;
  x: number;
  y: number;
  size: number;
  heights: Float32Array;
}

/**
 * Una tesela Terrarium: altura = R·256 + G + B/256 − 32768. `rgba`: los píxeles tal cual (4 bytes
 * por píxel, como los da un canvas), sin gestión de color.
 */
export function terrarium(zoom: number, x: number, y: number, size: number, rgba: Uint8ClampedArray | Uint8Array): ElevationTile | null {
  if (size <= 0 || rgba.length < size * size * 4) return null;
  const heights = new Float32Array(size * size);
  for (let i = 0; i < size * size; i++) heights[i] = rgba[i * 4]! * 256 + rgba[i * 4 + 1]! + rgba[i * 4 + 2]! / 256 - 32768;
  return { zoom, x, y, size, heights };
}

/** Teselas contiguas del mismo zoom en una sola rejilla: lectura rápida y sin costuras. */
export class ElevationMosaic {
  readonly zoom: number;
  readonly originX: number;
  readonly originY: number;
  readonly tileSize: number;
  private readonly width: number;
  private readonly height: number;
  private readonly heights: Float32Array;

  private constructor(zoom: number, originX: number, originY: number, columns: number, rows: number, tileSize: number) {
    this.zoom = zoom;
    this.originX = originX;
    this.originY = originY;
    this.tileSize = tileSize;
    this.width = columns * tileSize;
    this.height = rows * tileSize;
    this.heights = new Float32Array(this.width * this.height).fill(NaN);
  }

  /** `null` sin teselas. Usa las del zoom y tamaño de la primera. */
  static from(tiles: ElevationTile[]): ElevationMosaic | null {
    const first = tiles[0];
    if (!first) return null;
    const same = tiles.filter((t) => t.zoom === first.zoom && t.size === first.size && t.heights.length === first.size * first.size);
    const xs = same.map((t) => t.x), ys = same.map((t) => t.y);
    const minX = Math.min(...xs), minY = Math.min(...ys);
    const m = new ElevationMosaic(first.zoom, minX, minY, Math.max(...xs) - minX + 1, Math.max(...ys) - minY + 1, first.size);
    for (const t of same) {
      const left = (t.x - minX) * m.tileSize, top = (t.y - minY) * m.tileSize;
      for (let row = 0; row < m.tileSize; row++) m.heights.set(t.heights.subarray(row * m.tileSize, (row + 1) * m.tileSize), (top + row) * m.width + left);
    }
    return m;
  }

  /** Altura (bilineal) en una posición normalizada; `null` fuera o sin datos. */
  elevationAt(nx: number, ny: number): number | null {
    const scale = 2 ** this.zoom * this.tileSize;
    // Cada valor es el centro de su píxel
    const px = nx * scale - this.originX * this.tileSize - 0.5;
    const py = ny * scale - this.originY * this.tileSize - 0.5;
    if (px < 0 || py < 0 || px > this.width - 1 || py > this.height - 1) return null;
    const x0 = Math.trunc(px), y0 = Math.trunc(py);
    const x1 = Math.min(x0 + 1, this.width - 1), y1 = Math.min(y0 + 1, this.height - 1);
    const fx = px - x0, fy = py - y0;
    const h = this.heights, w = this.width;
    const top = h[y0 * w + x0]! * (1 - fx) + h[y0 * w + x1]! * fx;
    const bottom = h[y1 * w + x0]! * (1 - fx) + h[y1 * w + x1]! * fx;
    const value = top * (1 - fy) + bottom * fy;
    return Number.isNaN(value) ? null : value;
  }

  elevation(lat: number, lon: number): number | null {
    const p = normalized(lat, lon);
    return this.elevationAt(p.x, p.y);
  }
}

/** El relieve de una zona: se lee del mosaico más detallado que cubra el punto. */
export class ElevationModel {
  readonly mosaics: ElevationMosaic[];
  constructor(mosaics: ElevationMosaic[]) {
    this.mosaics = mosaics.slice().sort((a, b) => b.zoom - a.zoom);
  }
  static readonly empty = new ElevationModel([]);
  get isEmpty() {
    return !this.mosaics.length;
  }
  elevation(lat: number, lon: number): number | null {
    if (!this.mosaics.length) return null;
    const p = normalized(lat, lon);
    for (const m of this.mosaics) {
      const v = m.elevationAt(p.x, p.y);
      if (v != null) return v;
    }
    return null;
  }
}
