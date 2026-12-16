import Foundation

/// El perfil real de una cordillera para la silueta de su estante (Cumbres, agrupado por cordillera):
/// la sierra como se ve de lejos desde el sur. Para cada longitud, la altura máxima del relieve en la
/// franja de sus picos; detrás, más clara, la franja de más al norte. Con nieve por encima de 3.000 m
/// y tus cimas sobre la línea (las que se ven).
public enum RangeProfile {
    public struct Peak: Sendable, Hashable {
        public var lat: Double
        public var lon: Double
        public var ele: Double?

        public init(lat: Double, lon: Double, ele: Double?) {
            self.lat = lat
            self.lon = lon
            self.ele = ele
        }
    }

    /// El rectángulo que se dibuja (los picos con un margen). La franja de detrás llega `backDepth`
    /// grados más al norte.
    public struct Region: Sendable, Equatable {
        public var west: Double
        public var east: Double
        public var south: Double
        public var north: Double

        public static let backDepth = 0.3
    }

    /// Lo que abarca como mucho una cordillera para dibujar su perfil real: más repartida, la estándar.
    public static let maxLonSpan = 3.0
    public static let maxLatSpan = 1.0

    /// nil si no hay picos o están demasiado repartidos.
    public static func region(for peaks: [Peak]) -> Region? {
        guard let minLon = peaks.map(\.lon).min(), let maxLon = peaks.map(\.lon).max(),
              let minLat = peaks.map(\.lat).min(), let maxLat = peaks.map(\.lat).max(),
              maxLon - minLon <= maxLonSpan, maxLat - minLat <= maxLatSpan else { return nil }
        let margin = max(0.04, (maxLon - minLon) * 0.05)
        return Region(west: minLon - margin, east: maxLon + margin, south: minLat - 0.04, north: maxLat + 0.05)
    }

    /// Las teselas de relieve de la región (con su franja de detrás): el zoom con más detalle, de 11 a
    /// 8, que no pase de `maxTiles` (con 8, las que sean).
    public static func tiles(for region: Region, maxTiles: Int = 20) -> (zoom: Int, tiles: [(x: Int, y: Int)]) {
        var result: (zoom: Int, tiles: [(x: Int, y: Int)]) = (8, [])
        for zoom in [11, 10, 9, 8] {
            let a = WebMercator.tilePosition(lat: min(85, region.north + Region.backDepth), lon: region.west, zoom: zoom)
            let b = WebMercator.tilePosition(lat: max(-85, region.south), lon: region.east, zoom: zoom)
            let xs = Int(a.x.rounded(.down))...Int(b.x.rounded(.down))
            let ys = Int(a.y.rounded(.down))...Int(b.y.rounded(.down))
            result = (zoom, ys.flatMap { y in xs.map { (x: $0, y: y) } })
            if result.tiles.count <= maxTiles { break }
        }
        return result
    }

    /// El perfil, con el relieve de `model` (las teselas de `tiles(for:)`). nil sin relieve o si los
    /// picos están demasiado repartidos.
    public static func drawing(peaks: [Peak], model: ElevationModel, columns: Int = 80, pool: Int = 5,
                               snowFrom: Double = 3_000) -> ShelfSilhouette.Drawing? {
        guard let region = region(for: peaks), !model.isEmpty, columns > 1, pool > 0 else { return nil }
        // Medio píxel del relieve en latitud: no se salta ninguna cima
        let zoom = model.mosaics.first?.zoom ?? 10
        let step = 0.55 * 360 / (256 * pow(2, Double(zoom)))
        let fine = columns * pool

        /// La altura máxima en cada columna entre dos latitudes (agrupadas de `pool` en `pool`).
        func profile(from south: Double, to north: Double) -> [Double]? {
            var raw = (0..<fine).map { j -> Double in
                let lon = region.west + (region.east - region.west) * (Double(j) + 0.5) / Double(fine)
                var best = -Double.infinity
                var lat = south
                while lat <= north {
                    if let h = model.elevation(lat: lat, lon: lon), h > best { best = h }
                    lat += step
                }
                return best
            }
            guard let first = raw.first(where: \.isFinite) else { return nil }
            // Sin datos: lo del vecino
            for j in raw.indices where !raw[j].isFinite { raw[j] = j > 0 ? raw[j - 1] : first }
            return stride(from: 0, to: fine, by: pool).map { raw[$0..<min(fine, $0 + pool)].max() ?? first }
        }

        guard let main = profile(from: region.south, to: region.north) else { return nil }
        let back = profile(from: region.north, to: region.north + Region.backDepth)
        let top = max(main.max() ?? 1, peaks.compactMap(\.ele).max() ?? 1)
        let lowest = main.min() ?? 0
        let base = lowest - (top - lowest) * 0.06
        func y(_ h: Double) -> Double { max(0, (h - base) / max(1, top - base)) }
        func x(_ j: Int) -> Double { (Double(j) + 0.5) / Double(columns) }
        typealias Point = ShelfSilhouette.Point

        func line(_ heights: [Double], scale: Double = 1) -> [Point] {
            var points = heights.indices.map { Point(x: x($0), y: min(1, y(heights[$0]) * scale)) }
            points.insert(Point(x: 0, y: points[0].y), at: 0)
            points.append(Point(x: 1, y: points[points.count - 1].y))
            return points
        }
        // Las columnas de tus cimas no se simplifican (su punto queda en la línea)
        let peakColumns = Set(peaks.map { p in
            min(columns - 1, max(0, Int((p.lon - region.west) / (region.east - region.west) * Double(columns)))) + 1
        })
        let skyline = ShelfSilhouette.simplify(line(main), tolerance: 0.015, keep: peakColumns)
        let behind = back.map { ShelfSilhouette.simplify(line($0, scale: 0.96), tolerance: 0.015) } ?? []

        // Nieve: lo que pasa de `snowFrom`, alrededor de cada máximo
        var snow: [[Point]] = []
        if top >= snowFrom {
            var rng = SplitMix64(seed: ShelfSilhouette.seed("\(region.west),\(region.east),\(region.south),\(region.north)"))
            let snowLine = y(snowFrom)
            var i = 0
            while i < skyline.count {
                guard skyline[i].y > snowLine else {
                    i += 1
                    continue
                }
                var j = i, best = i
                while j + 1 < skyline.count, skyline[j + 1].y > snowLine {
                    j += 1
                    if skyline[j].y > skyline[best].y { best = j }
                }
                if let cap = ShelfSilhouette.snowCap(skyline, from: best, snowLine: snowLine, rng: &rng) { snow.append(cap) }
                i = j + 1
            }
        }

        // Tus cimas: sobre la línea si se ven (a su altura o casi); las tapadas, no
        func lineY(at px: Double) -> Double {
            guard let k = skyline.firstIndex(where: { $0.x >= px }), k > 0 else { return skyline.first?.y ?? 0 }
            let a = skyline[k - 1], b = skyline[k]
            return a.y + (b.y - a.y) * (px - a.x) / max(1e-12, b.x - a.x)
        }
        let dots = peaks.compactMap { p -> Point? in
            guard let ele = p.ele else { return nil }
            let px = (p.lon - region.west) / (region.east - region.west)
            let ly = lineY(at: px)
            return y(ele) >= ly - 0.05 ? Point(x: px, y: ly) : nil
        }
        return ShelfSilhouette.Drawing(line: skyline, back: behind, snow: snow, dots: dots)
    }
}
