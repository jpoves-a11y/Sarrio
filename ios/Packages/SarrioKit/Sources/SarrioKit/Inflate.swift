import Foundation

/// Descompresor DEFLATE (RFC 1951) y gzip (RFC 1952) en Swift puro, para leer los ZIP y los
/// `.gz` de las exportaciones sin depender de `Compression` (que no existe en Linux).
public enum Inflate {
    public enum Error: Swift.Error, Equatable {
        case corrupt
        case notGzip
        case checksumMismatch
        case tooLarge
    }

    /// Límite de seguridad: ningún archivo de actividad descomprimido pasa de esto.
    public static let maxOutput = 512 * 1024 * 1024

    /// ¿Empieza por la firma de gzip?
    public static func isGzip(_ data: Data) -> Bool {
        data.count >= 18 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    /// Descomprime un flujo DEFLATE crudo (sin cabecera zlib ni gzip).
    public static func inflate(_ data: Data, expectedSize: Int? = nil) throws -> Data {
        var decoder = Decoder(input: [UInt8](data), expectedSize: expectedSize)
        try decoder.run()
        return Data(decoder.output)
    }

    /// Descomprime un archivo `.gz` (con uno o varios miembros) y comprueba su CRC.
    public static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        var pos = 0
        repeat {
            let start = try headerEnd(bytes, from: pos)
            var decoder = Decoder(input: bytes, start: start, expectedSize: nil)
            try decoder.run()
            let trailer = decoder.bytePosition
            guard trailer + 8 <= bytes.count else { throw Error.corrupt }
            let crc = readLE32(bytes, trailer)
            let size = readLE32(bytes, trailer + 4)
            guard CRC32.checksum(decoder.output) == crc, UInt32(truncatingIfNeeded: decoder.output.count) == size else {
                throw Error.checksumMismatch
            }
            output.append(contentsOf: decoder.output)
            guard output.count <= maxOutput else { throw Error.tooLarge }
            pos = trailer + 8
        } while pos + 18 <= bytes.count && bytes[pos] == 0x1F && bytes[pos + 1] == 0x8B
        return Data(output)
    }

    /// Salta la cabecera de un miembro gzip y devuelve dónde empieza el flujo DEFLATE.
    private static func headerEnd(_ b: [UInt8], from start: Int) throws -> Int {
        guard b.count - start >= 18, b[start] == 0x1F, b[start + 1] == 0x8B else { throw Error.notGzip }
        guard b[start + 2] == 8 else { throw Error.corrupt }
        let flags = b[start + 3]
        var p = start + 10
        if flags & 0x04 != 0 { // FEXTRA
            guard p + 2 <= b.count else { throw Error.corrupt }
            p += 2 + (Int(b[p]) | Int(b[p + 1]) << 8)
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 { // FNAME, FCOMMENT: terminados en 0
            while p < b.count, b[p] != 0 { p += 1 }
            p += 1
        }
        if flags & 0x02 != 0 { p += 2 } // FHCRC
        guard p < b.count else { throw Error.corrupt }
        return p
    }

    static func readLE32(_ b: [UInt8], _ p: Int) -> UInt32 {
        UInt32(b[p]) | UInt32(b[p + 1]) << 8 | UInt32(b[p + 2]) << 16 | UInt32(b[p + 3]) << 24
    }

    // MARK: - Decodificador

    private struct Huffman {
        /// Cuántos códigos hay de cada longitud (0…15).
        var count = [Int](repeating: 0, count: 16)
        /// Símbolos ordenados por código canónico.
        var symbol: [Int]

        init(lengths: ArraySlice<Int>) throws {
            symbol = [Int](repeating: 0, count: lengths.count)
            for length in lengths { count[length] += 1 }
            // Comprueba que no sobran códigos (un código incompleto se admite, como hace zlib)
            var left = 1
            for length in 1 ... 15 {
                left <<= 1
                left -= count[length]
                if left < 0 { throw Error.corrupt }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for length in 1 ..< 15 { offsets[length + 1] = offsets[length] + count[length] }
            for (i, length) in lengths.enumerated() where length != 0 {
                symbol[offsets[length]] = i
                offsets[length] += 1
            }
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    /// Orden de las longitudes del código de longitudes (bloques dinámicos).
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static let fixedTables: (Huffman, Huffman) = {
        var lengths = [Int](repeating: 8, count: 288)
        for i in 144 ..< 256 { lengths[i] = 9 }
        for i in 256 ..< 280 { lengths[i] = 7 }
        // swiftlint:disable:next force_try
        let lit = try! Huffman(lengths: lengths[...])
        // swiftlint:disable:next force_try
        let dist = try! Huffman(lengths: [Int](repeating: 5, count: 30)[...])
        return (lit, dist)
    }()

    private struct Decoder {
        let input: [UInt8]
        var pos: Int
        var bitBuffer: UInt64 = 0
        var bitCount = 0
        var output: [UInt8] = []

        init(input: [UInt8], start: Int = 0, expectedSize: Int?) {
            self.input = input
            pos = start
            output.reserveCapacity(min(expectedSize ?? input.count * 4, Inflate.maxOutput))
        }

        /// Primer byte después del flujo (lo que quede en el búfer de bits se descarta).
        var bytePosition: Int { pos - bitCount / 8 }

        mutating func bits(_ n: Int) throws -> Int {
            while bitCount < n {
                guard pos < input.count else { throw Error.corrupt }
                bitBuffer |= UInt64(input[pos]) << UInt64(bitCount)
                pos += 1
                bitCount += 8
            }
            let value = Int(bitBuffer & ((1 << UInt64(n)) - 1))
            bitBuffer >>= UInt64(n)
            bitCount -= n
            return value
        }

        mutating func decode(_ h: Huffman) throws -> Int {
            var code = 0, first = 0, index = 0
            for length in 1 ... 15 {
                code |= try bits(1)
                let count = h.count[length]
                if code - count < first { return h.symbol[index + (code - first)] }
                index += count
                first += count
                first <<= 1
                code <<= 1
            }
            throw Error.corrupt
        }

        mutating func run() throws {
            var last = 0
            repeat {
                last = try bits(1)
                switch try bits(2) {
                case 0: try stored()
                case 1: try codes(Inflate.fixedTables.0, Inflate.fixedTables.1)
                case 2:
                    let (lit, dist) = try dynamicTables()
                    try codes(lit, dist)
                default: throw Error.corrupt
                }
            } while last == 0
        }

        mutating func stored() throws {
            // Se descarta lo que quede del byte en curso
            pos = bytePosition
            bitBuffer = 0
            bitCount = 0
            guard pos + 4 <= input.count else { throw Error.corrupt }
            let length = Int(input[pos]) | Int(input[pos + 1]) << 8
            let check = Int(input[pos + 2]) | Int(input[pos + 3]) << 8
            guard length == ~check & 0xFFFF else { throw Error.corrupt }
            pos += 4
            guard pos + length <= input.count else { throw Error.corrupt }
            output.append(contentsOf: input[pos ..< pos + length])
            pos += length
            guard output.count <= Inflate.maxOutput else { throw Error.tooLarge }
        }

        mutating func dynamicTables() throws -> (Huffman, Huffman) {
            let nlen = try bits(5) + 257
            let ndist = try bits(5) + 1
            let ncode = try bits(4) + 4
            guard nlen <= 286, ndist <= 30 else { throw Error.corrupt }
            var lengths = [Int](repeating: 0, count: 320)
            for i in 0 ..< ncode { lengths[Inflate.codeLengthOrder[i]] = try bits(3) }
            let lencode = try Huffman(lengths: lengths[0 ..< 19])
            var index = 0
            while index < nlen + ndist {
                var symbol = try decode(lencode)
                if symbol < 16 {
                    lengths[index] = symbol
                    index += 1
                    continue
                }
                var value = 0
                if symbol == 16 {
                    guard index > 0 else { throw Error.corrupt }
                    value = lengths[index - 1]
                    symbol = 3 + (try bits(2))
                } else if symbol == 17 {
                    symbol = 3 + (try bits(3))
                } else {
                    symbol = 11 + (try bits(7))
                }
                guard index + symbol <= nlen + ndist else { throw Error.corrupt }
                for _ in 0 ..< symbol {
                    lengths[index] = value
                    index += 1
                }
            }
            guard lengths[256] != 0 else { throw Error.corrupt } // sin código de fin de bloque
            return (try Huffman(lengths: lengths[0 ..< nlen]), try Huffman(lengths: lengths[nlen ..< nlen + ndist]))
        }

        mutating func codes(_ lit: Huffman, _ dist: Huffman) throws {
            while true {
                var symbol = try decode(lit)
                if symbol < 256 {
                    output.append(UInt8(symbol))
                } else if symbol == 256 {
                    return
                } else {
                    symbol -= 257
                    guard symbol < 29 else { throw Error.corrupt }
                    let length = Inflate.lengthBase[symbol] + (try bits(Inflate.lengthExtra[symbol]))
                    let d = try decode(dist)
                    guard d < 30 else { throw Error.corrupt }
                    let distance = Inflate.distBase[d] + (try bits(Inflate.distExtra[d]))
                    guard distance <= output.count else { throw Error.corrupt }
                    let from = output.count - distance
                    for i in 0 ..< length { output.append(output[from + i]) }
                    guard output.count <= Inflate.maxOutput else { throw Error.tooLarge }
                }
            }
        }
    }
}

/// CRC-32 (IEEE), el de gzip y ZIP.
enum CRC32 {
    private static let table: [UInt32] = (0 ..< 256).map { n in
        var c = UInt32(n)
        for _ in 0 ..< 8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}
