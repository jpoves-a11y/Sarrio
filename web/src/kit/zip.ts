/**
 * Lector de ZIP para el navegador (como `ZipArchive.swift`, con ZIP64): lee el directorio central
 * a trozos con `Blob.slice`, así que una exportación de varios GB no se carga entera en memoria.
 * Descomprime DEFLATE con `DecompressionStream`.
 */
export class ZipError extends Error {
  constructor(readonly kind: "notZip" | "corrupt" | "encrypted" | "unsupportedMethod" | "tooLarge") {
    super(kind);
  }
}

export interface ZipEntry {
  path: string;
  method: number;
  flags: number;
  compressedSize: number;
  uncompressedSize: number;
  localHeaderOffset: number;
}

export const isDirectory = (e: ZipEntry) => e.path.endsWith("/");

/** Tope por entrada: una actividad no pesa tanto; protege de ZIP malformados. */
const MAX_ENTRY = 512 * 1024 * 1024;

const le16 = (b: Uint8Array, p: number) => b[p]! | (b[p + 1]! << 8);
const le32 = (b: Uint8Array, p: number) => (b[p]! | (b[p + 1]! << 8) | (b[p + 2]! << 16) | (b[p + 3]! << 24)) >>> 0;
const le64 = (b: Uint8Array, p: number) => le32(b, p) + le32(b, p + 4) * 0x100000000;

async function read(blob: Blob, offset: number, count: number): Promise<Uint8Array> {
  if (offset < 0 || offset + count > blob.size) throw new ZipError("corrupt");
  return new Uint8Array(await blob.slice(offset, offset + count).arrayBuffer());
}

export class ZipArchive {
  private constructor(
    private readonly blob: Blob,
    readonly entries: ZipEntry[],
  ) {}

  static async open(blob: Blob): Promise<ZipArchive> {
    return new ZipArchive(blob, await readCentralDirectory(blob));
  }

  entry(path: string): ZipEntry | undefined {
    return this.entries.find((e) => e.path === path);
  }

  /** Contenido descomprimido de una entrada. */
  async data(entry: ZipEntry): Promise<Uint8Array> {
    if (entry.flags & 0x0001) throw new ZipError("encrypted");
    if (entry.uncompressedSize > MAX_ENTRY || entry.compressedSize > MAX_ENTRY) throw new ZipError("tooLarge");
    const header = await read(this.blob, entry.localHeaderOffset, 30);
    if (le32(header, 0) !== 0x04034b50) throw new ZipError("corrupt");
    const start = entry.localHeaderOffset + 30 + le16(header, 26) + le16(header, 28);
    const raw = this.blob.slice(start, start + entry.compressedSize);
    if (start + entry.compressedSize > this.blob.size) throw new ZipError("corrupt");
    if (entry.method === 0) return new Uint8Array(await raw.arrayBuffer());
    if (entry.method === 8) {
      try {
        return await decompress(raw, "deflate-raw");
      } catch {
        throw new ZipError("corrupt");
      }
    }
    throw new ZipError("unsupportedMethod");
  }
}

export async function decompress(data: Blob | Uint8Array, format: "deflate-raw" | "gzip"): Promise<Uint8Array> {
  const blob = data instanceof Blob ? data : new Blob([data as Uint8Array<ArrayBuffer>]);
  const stream = blob.stream().pipeThrough(new DecompressionStream(format));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}

export const isGzip = (d: Uint8Array) => d.length >= 2 && d[0] === 0x1f && d[1] === 0x8b;

async function readCentralDirectory(blob: Blob): Promise<ZipEntry[]> {
  if (blob.size < 22) throw new ZipError("notZip");
  // El final del directorio está en los últimos 22 bytes + hasta 64 KB de comentario
  const tailLength = Math.min(blob.size, 22 + 0xffff);
  const tailStart = blob.size - tailLength;
  const tail = await read(blob, tailStart, tailLength);
  let eocd = -1;
  for (let p = tail.length - 22; p >= 0; p--) {
    if (le32(tail, p) === 0x06054b50) {
      eocd = p;
      break;
    }
  }
  if (eocd < 0) throw new ZipError("notZip");
  let count = le16(tail, eocd + 10);
  let size = le32(tail, eocd + 12);
  let offset = le32(tail, eocd + 16);
  if (count === 0xffff || size === 0xffffffff || offset === 0xffffffff) {
    // ZIP64: el localizador va justo antes del final normal
    if (tailStart + eocd < 20) throw new ZipError("corrupt");
    const locator = await read(blob, tailStart + eocd - 20, 20);
    if (le32(locator, 0) !== 0x07064b50) throw new ZipError("corrupt");
    const record = await read(blob, le64(locator, 8), 56);
    if (le32(record, 0) !== 0x06064b50) throw new ZipError("corrupt");
    count = le64(record, 32);
    size = le64(record, 40);
    offset = le64(record, 48);
  }
  if (offset + size > blob.size || size > 256 * 1024 * 1024) throw new ZipError("corrupt");
  const dir = await read(blob, offset, size);
  const decoder = new TextDecoder();
  const entries: ZipEntry[] = [];
  let p = 0;
  while (p + 46 <= dir.length && le32(dir, p) === 0x02014b50) {
    const flags = le16(dir, p + 8);
    const method = le16(dir, p + 10);
    let compressed = le32(dir, p + 20);
    let uncompressed = le32(dir, p + 24);
    const nameLength = le16(dir, p + 28);
    const extraLength = le16(dir, p + 30);
    const commentLength = le16(dir, p + 32);
    let local = le32(dir, p + 42);
    const nameStart = p + 46;
    const extraStart = nameStart + nameLength;
    const next = extraStart + extraLength + commentLength;
    if (next > dir.length) throw new ZipError("corrupt");
    const path = decoder.decode(dir.subarray(nameStart, extraStart));
    // Campo extra ZIP64 (id 1): solo los valores que en la cabecera valen 0xFFFFFFFF
    let e = extraStart;
    while (e + 4 <= extraStart + extraLength) {
      const id = le16(dir, e);
      const length = le16(dir, e + 2);
      let q = e + 4;
      if (id === 0x0001) {
        if (uncompressed === 0xffffffff && q + 8 <= e + 4 + length) { uncompressed = le64(dir, q); q += 8; }
        if (compressed === 0xffffffff && q + 8 <= e + 4 + length) { compressed = le64(dir, q); q += 8; }
        if (local === 0xffffffff && q + 8 <= e + 4 + length) local = le64(dir, q);
      }
      e += 4 + length;
    }
    entries.push({ path, method, flags, compressedSize: compressed, uncompressedSize: uncompressed, localHeaderOffset: local });
    p = next;
  }
  return entries;
}
