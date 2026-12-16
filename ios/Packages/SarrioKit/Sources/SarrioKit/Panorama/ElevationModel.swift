import Foundation

/// Teselas de Web Mercator (las de los mapas web: zoom, x e y desde arriba a la izquierda).
public enum WebMercator {
    /// Posición normalizada (0…1 en x e y) de un punto en el mundo de Web Mercator.
    public static func normalized(lat: Double, lon: Double) -> (x: Double, y: Double) {
        let clamped = min(85.05112878, max(-85.05112878, lat)) * .pi / 180
        return ((lon + 180) / 360, (1 - log(tan(clamped) + 1 / cos(clamped)) / .pi) / 2)
    }

    /// Posición fraccionaria en teselas de `zoom` (la parte entera es la tesela).
    public static func tilePosition(lat: Double, lon: Double, zoom: Int) -> (x: Double, y: Double) {
        let p = normalized(lat: lat, lon: lon)
        let n = Double(1 << zoom)
        return (p.x * n, p.y * n)
    }

    /// Latitud y longitud de una posición en teselas.
    public static func coordinate(x: Double, y: Double, zoom: Int) -> (lat: Double, lon: Double) {
        let n = Double(1 << zoom)
        return (atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi, x / n * 360 - 180)
    }

    /// Las teselas de `zoom` que cubren un círculo de `radius` metros alrededor de un punto.
    public static func tiles(around lat: Double, lon: Double, radius: Double, zoom: Int) -> [(x: Int, y: Int)] {
        let dLat = radius / 111_320, dLon = radius / (111_320 * max(0.05, cos(lat * .pi / 180)))
        let a = tilePosition(lat: min(85, lat + dLat), lon: lon - dLon, zoom: zoom)
        let b = tilePosition(lat: max(-85, lat - dLat), lon: lon + dLon, zoom: zoom)
        let maxIndex = (1 << zoom) - 1
        var result: [(x: Int, y: Int)] = []
        for y in max(0, Int(a.y))...min(maxIndex, Int(b.y)) {
            for x in Int(a.x.rounded(.down))...Int(b.x.rounded(.down)) {
                result.append(((x % (maxIndex + 1) + maxIndex + 1) % (maxIndex + 1), y))
            }
        }
        return result
    }
}

/// Una tesela de relieve: alturas en metros, `size`×`size`, fila a fila desde arriba.
public struct ElevationTile: Sendable {
    public let zoom: Int
    public let x: Int
    public let y: Int
    public let size: Int
    public let heights: [Float]

    public init(zoom: Int, x: Int, y: Int, size: Int, heights: [Float]) {
        self.zoom = zoom
        self.x = x
        self.y = y
        self.size = size
        self.heights = heights
    }

    /// Una tesela Terrarium (la de los Terrain Tiles abiertos de AWS): altura = R·256 + G + B/256 − 32768.
    /// `rgb`: tres bytes por píxel (rojo, verde y azul), fila a fila.
    public static func terrarium(zoom: Int, x: Int, y: Int, size: Int, rgb: [UInt8]) -> ElevationTile? {
        guard size > 0, rgb.count >= size * size * 3 else { return nil }
        var heights = [Float](repeating: 0, count: size * size)
        for i in 0..<(size * size) {
            heights[i] = Float(rgb[i * 3]) * 256 + Float(rgb[i * 3 + 1]) + Float(rgb[i * 3 + 2]) / 256 - 32768
        }
        return ElevationTile(zoom: zoom, x: x, y: y, size: size, heights: heights)
    }
}

/// Teselas contiguas del mismo zoom en una sola rejilla: lectura rápida y sin costuras entre teselas.
public struct ElevationMosaic: Sendable {
    public let zoom: Int
    /// Primera tesela (arriba a la izquierda) y cuántas hay a lo ancho y a lo alto.
    public let originX: Int
    public let originY: Int
    public let columns: Int
    public let rows: Int
    public let tileSize: Int
    /// Alturas de todo el mosaico (NaN donde falta una tesela), fila a fila.
    private let heights: [Float]
    private let width: Int
    private let height: Int

    /// nil sin teselas. Usa las del zoom y tamaño de la primera.
    public init?(tiles: [ElevationTile]) {
        guard let first = tiles.first else { return nil }
        let same = tiles.filter { $0.zoom == first.zoom && $0.size == first.size && $0.heights.count == first.size * first.size }
        guard let minX = same.map(\.x).min(), let maxX = same.map(\.x).max(),
              let minY = same.map(\.y).min(), let maxY = same.map(\.y).max() else { return nil }
        zoom = first.zoom
        tileSize = first.size
        originX = minX
        originY = minY
        columns = maxX - minX + 1
        rows = maxY - minY + 1
        width = columns * tileSize
        height = rows * tileSize
        var grid = [Float](repeating: .nan, count: width * height)
        for tile in same {
            let left = (tile.x - minX) * tileSize, top = (tile.y - minY) * tileSize
            for row in 0..<tileSize {
                let from = row * tileSize, to = (top + row) * width + left
                for col in 0..<tileSize { grid[to + col] = tile.heights[from + col] }
            }
        }
        heights = grid
    }

    /// Altura (bilineal) en una posición normalizada de Web Mercator; nil fuera o sin datos.
    public func elevation(normalizedX nx: Double, normalizedY ny: Double) -> Double? {
        let scale = Double(1 << zoom) * Double(tileSize)
        // Cada valor es el centro de su píxel
        let px = nx * scale - Double(originX * tileSize) - 0.5
        let py = ny * scale - Double(originY * tileSize) - 0.5
        guard px >= 0, py >= 0, px <= Double(width - 1), py <= Double(height - 1) else { return nil }
        let x0 = Int(px), y0 = Int(py)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let fx = Float(px - Double(x0)), fy = Float(py - Double(y0))
        let top = heights[y0 * width + x0] * (1 - fx) + heights[y0 * width + x1] * fx
        let bottom = heights[y1 * width + x0] * (1 - fx) + heights[y1 * width + x1] * fx
        let value = top * (1 - fy) + bottom * fy
        return value.isNaN ? nil : Double(value)
    }

    public func elevation(lat: Double, lon: Double) -> Double? {
        let p = WebMercator.normalized(lat: lat, lon: lon)
        return elevation(normalizedX: p.x, normalizedY: p.y)
    }
}

/// El relieve de una zona: mosaicos de varios zoom; se lee del más detallado que cubra el punto.
public struct ElevationModel: Sendable {
    /// De más detalle a menos.
    public let mosaics: [ElevationMosaic]

    public init(mosaics: [ElevationMosaic]) {
        self.mosaics = mosaics.sorted { $0.zoom > $1.zoom }
    }

    /// Sin relieve (sin conexión y sin nada guardado): los picos se ven sin saber qué los tapa.
    public static let empty = ElevationModel(mosaics: [])
    public var isEmpty: Bool { mosaics.isEmpty }

    public func elevation(lat: Double, lon: Double) -> Double? {
        guard !mosaics.isEmpty else { return nil }
        let p = WebMercator.normalized(lat: lat, lon: lon)
        for mosaic in mosaics {
            if let value = mosaic.elevation(normalizedX: p.x, normalizedY: p.y) { return value }
        }
        return nil
    }
}
