import Foundation

/// Algo que se puede leer a trozos: el ZIP entero en memoria o un archivo en disco (las
/// exportaciones pueden pesar varios GB, así que nunca se cargan enteras).
public protocol RandomAccessSource: Sendable {
    var size: UInt64 { get }
    func read(at offset: UInt64, count: Int) throws -> Data
}

public struct DataSource: RandomAccessSource {
    public let data: Data
    public init(_ data: Data) { self.data = data }
    public var size: UInt64 { UInt64(data.count) }

    public func read(at offset: UInt64, count: Int) throws -> Data {
        guard offset <= size, count >= 0, offset + UInt64(count) <= size else { throw ZipArchive.Error.corrupt }
        let start = data.startIndex + Int(offset)
        return data.subdata(in: start ..< start + count)
    }
}

/// Lee un archivo del disco a trozos.
public final class FileSource: RandomAccessSource, @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    public let size: UInt64

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = try handle.seekToEnd()
    }

    deinit { try? handle.close() }

    public func read(at offset: UInt64, count: Int) throws -> Data {
        guard offset + UInt64(count) <= size else { throw ZipArchive.Error.corrupt }
        lock.lock()
        defer { lock.unlock() }
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw ZipArchive.Error.corrupt }
        return data
    }
}

/// Lector mínimo de ZIP (con ZIP64): directorio central y entradas guardadas o comprimidas con DEFLATE.
public struct ZipArchive: Sendable {
    public enum Error: Swift.Error, Equatable {
        case notZip
        case corrupt
        case encrypted
        case unsupportedMethod(UInt16)
        case tooLarge
    }

    public struct Entry: Sendable, Equatable {
        public var path: String
        public var method: UInt16
        public var flags: UInt16
        public var compressedSize: UInt64
        public var uncompressedSize: UInt64
        public var localHeaderOffset: UInt64

        public var isDirectory: Bool { path.hasSuffix("/") }
    }

    public let entries: [Entry]
    private let source: any RandomAccessSource

    public init(source: any RandomAccessSource) throws {
        self.source = source
        entries = try Self.readCentralDirectory(source)
    }

    public init(data: Data) throws { try self.init(source: DataSource(data)) }

    public init(url: URL) throws { try self.init(source: FileSource(url: url)) }

    /// Entrada por ruta exacta.
    public func entry(_ path: String) -> Entry? { entries.first { $0.path == path } }

    /// Contenido descomprimido de una entrada.
    public func data(for entry: Entry) throws -> Data {
        guard entry.flags & 0x0001 == 0 else { throw Error.encrypted }
        guard entry.uncompressedSize <= UInt64(Inflate.maxOutput), entry.compressedSize <= UInt64(Inflate.maxOutput) else {
            throw Error.tooLarge
        }
        let header = [UInt8](try source.read(at: entry.localHeaderOffset, count: 30))
        guard Self.le32(header, 0) == 0x0403_4B50 else { throw Error.corrupt }
        let start = entry.localHeaderOffset + 30 + UInt64(Self.le16(header, 26)) + UInt64(Self.le16(header, 28))
        let raw = try source.read(at: start, count: Int(entry.compressedSize))
        switch entry.method {
        case 0: return raw
        case 8:
            do { return try Inflate.inflate(raw, expectedSize: Int(entry.uncompressedSize)) } catch Inflate.Error.tooLarge { throw Error.tooLarge } catch { throw Error.corrupt }
        default: throw Error.unsupportedMethod(entry.method)
        }
    }

    // MARK: - Directorio central

    private static func readCentralDirectory(_ source: any RandomAccessSource) throws -> [Entry] {
        guard source.size >= 22 else { throw Error.notZip }
        // El final del directorio central está en los últimos 22 bytes + hasta 64 KB de comentario
        let tailLength = Int(min(source.size, 22 + 0xFFFF))
        let tailStart = source.size - UInt64(tailLength)
        let tail = [UInt8](try source.read(at: tailStart, count: tailLength))
        guard let eocd = stride(from: tail.count - 22, through: 0, by: -1).first(where: { le32(tail, $0) == 0x0605_4B50 }) else {
            throw Error.notZip
        }
        var count = UInt64(le16(tail, eocd + 10))
        var size = UInt64(le32(tail, eocd + 12))
        var offset = UInt64(le32(tail, eocd + 16))

        // ZIP64: el localizador va justo antes del final normal
        if count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF {
            guard tailStart + UInt64(eocd) >= 20 else { throw Error.corrupt }
            let locatorOffset = tailStart + UInt64(eocd) - 20
            let locator = [UInt8](try source.read(at: locatorOffset, count: 20))
            guard le32(locator, 0) == 0x0706_4B50 else { throw Error.corrupt }
            let record = [UInt8](try source.read(at: le64(locator, 8), count: 56))
            guard le32(record, 0) == 0x0606_4B50 else { throw Error.corrupt }
            count = le64(record, 32)
            size = le64(record, 40)
            offset = le64(record, 48)
        }
        guard offset + size <= source.size, size <= 256 * 1024 * 1024 else { throw Error.corrupt }

        let directory = [UInt8](try source.read(at: offset, count: Int(size)))
        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(count, 1_000_000)))
        var p = 0
        while p + 46 <= directory.count, le32(directory, p) == 0x0201_4B50 {
            let flags = le16(directory, p + 8)
            let method = le16(directory, p + 10)
            var compressed = UInt64(le32(directory, p + 20))
            var uncompressed = UInt64(le32(directory, p + 24))
            let nameLength = Int(le16(directory, p + 28))
            let extraLength = Int(le16(directory, p + 30))
            let commentLength = Int(le16(directory, p + 32))
            var local = UInt64(le32(directory, p + 42))
            let nameStart = p + 46
            let extraStart = nameStart + nameLength
            let next = extraStart + extraLength + commentLength
            guard next <= directory.count else { throw Error.corrupt }
            let path = String(decoding: directory[nameStart ..< extraStart], as: UTF8.self)

            // Campo extra ZIP64 (id 1): solo trae los valores que en la cabecera valen 0xFFFFFFFF
            var e = extraStart
            while e + 4 <= extraStart + extraLength {
                let id = le16(directory, e)
                let length = Int(le16(directory, e + 2))
                var q = e + 4
                if id == 0x0001 {
                    if uncompressed == 0xFFFF_FFFF, q + 8 <= e + 4 + length { uncompressed = le64(directory, q); q += 8 }
                    if compressed == 0xFFFF_FFFF, q + 8 <= e + 4 + length { compressed = le64(directory, q); q += 8 }
                    if local == 0xFFFF_FFFF, q + 8 <= e + 4 + length { local = le64(directory, q) }
                }
                e += 4 + length
            }
            entries.append(Entry(
                path: path,
                method: method,
                flags: flags,
                compressedSize: compressed,
                uncompressedSize: uncompressed,
                localHeaderOffset: local
            ))
            p = next
        }
        return entries
    }

    static func le16(_ b: [UInt8], _ p: Int) -> UInt16 { UInt16(b[p]) | UInt16(b[p + 1]) << 8 }
    static func le32(_ b: [UInt8], _ p: Int) -> UInt32 { Inflate.readLE32(b, p) }
    static func le64(_ b: [UInt8], _ p: Int) -> UInt64 { UInt64(le32(b, p)) | UInt64(le32(b, p + 4)) << 32 }
}
