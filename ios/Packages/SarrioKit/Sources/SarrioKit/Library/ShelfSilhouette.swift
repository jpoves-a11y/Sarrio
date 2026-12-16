import Foundation

/// La silueta de un estante de «Tus picos», en 0…1 (x a lo ancho, y hacia arriba): la línea de la
/// sierra, otra más clara detrás (opcional), la nieve de las cimas altas y, en el perfil real, tus
/// cimas marcadas sobre la línea.
///
/// - Por cordillera: el perfil real del relieve (`RangeProfile`).
/// - Por altitud, por año, «Otras zonas», o mientras carga el relieve: una cordillera estándar
///   (`standard`), la misma siempre para cada estante y con el carácter de su altitud.
public enum ShelfSilhouette {
    public struct Point: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public struct Drawing: Sendable, Equatable, Codable {
        /// La sierra, de izquierda a derecha (x creciente, de 0 a 1).
        public var line: [Point]
        /// La sierra de detrás, más clara (vacía si no hay).
        public var back: [Point]
        /// La nieve: cada una, un polígono cerrado (la cresta por arriba y lenguas por abajo).
        public var snow: [[Point]]
        /// Tus cimas, sobre la línea.
        public var dots: [Point]

        public init(line: [Point], back: [Point] = [], snow: [[Point]] = [], dots: [Point] = []) {
            self.line = line
            self.back = back
            self.snow = snow
            self.dots = dots
        }
    }

    // MARK: Cordillera estándar

    /// El carácter de la sierra según la altitud de lo más alto del estante.
    struct Band: Sendable {
        var count: Int
        var high: Double
        var col: ClosedRange<Double>
        var rough: Double
        var pyramid: ClosedRange<Double>
        var lift: ClosedRange<Double>
        var falloff: ClosedRange<Double>
        var snow: Bool

        static func of(highest: Double?) -> Band {
            switch highest ?? 2_500 {
            case 4_000...:
                Band(count: 7, high: 1, col: 0.5...0.68, rough: 1.15, pyramid: 0.2...0.32, lift: 0.55...0.72, falloff: 0.3...0.6, snow: true)
            case 3_000..<4_000:
                Band(count: 6, high: 1, col: 0.48...0.66, rough: 1, pyramid: 0.22...0.34, lift: 0.52...0.7, falloff: 0.35...0.7, snow: true)
            case 2_000..<3_000:
                Band(count: 5, high: 0.84, col: 0.55...0.72, rough: 0.7, pyramid: 0.28...0.4, lift: 0.5...0.66, falloff: 0.45...0.85, snow: false)
            default:
                Band(count: 4, high: 0.62, col: 0.62...0.8, rough: 0.35, pyramid: 0.36...0.48, lift: 0.45...0.6, falloff: 0.6...1.1, snow: false)
            }
        }
    }

    /// Una cordillera estándar para el estante `id`: una cima principal fuera del centro y otras que
    /// bajan con la distancia a ella, collados entre medias, pirámides afiladas y roca. Con el carácter
    /// de su altitud (agujas y nieve en los tresmiles, lomas por debajo de 2.000 m). La misma siempre.
    public static func standard(id: String, highest: Double?) -> Drawing {
        let band = Band.of(highest: highest)
        let seed = Self.seed(id)
        let range = composed(seed: seed, band: band)
        var rng = SplitMix64(seed: seed ^ 0x5EED)
        var snow: [[Point]] = []
        if band.snow {
            for summit in range.summits where summit.y >= 0.8 {
                if let cap = snowCap(range.line, at: summit, depth: rng.range(0.13, 0.17), rng: &rng) { snow.append(cap) }
            }
        }
        return Drawing(line: range.line, snow: snow)
    }

    /// La sierra: las cimas (la principal a `band.high`), un hombro a cada lado de cada una, collados
    /// entre ellas y roca por desplazamiento del punto medio (tramos rectos). Ninguna roca pasa de la
    /// cima de su tramo, y en la pirámide de cada cima la roca va hacia dentro (sigue afilada).
    static func composed(seed: UInt64, band: Band) -> (line: [Point], summits: [Point]) {
        var rng = SplitMix64(seed: seed)
        let n = band.count
        let main = rng.range(0.38, 0.66)
        var xs = [main]
        for i in 0..<(n - 1) {
            xs.append(min(0.97, max(0.03, (Double(i) + 0.5) / Double(n) + rng.range(-0.3, 0.3) / Double(n))))
        }
        xs.sort()
        let tops = xs.map { x -> Point in
            let h = x == main ? 1.0 : max(0.38, 1 - abs(x - main) * rng.range(band.falloff) - rng.range(0.04, 0.16))
            return Point(x: x, y: h * band.high)
        }
        var keys = [Point(x: 0, y: tops[0].y * rng.range(0.25, 0.4))]
        var summitKeys: Set<Int> = []
        for (i, top) in tops.enumerated() {
            let left = keys[keys.count - 1]
            keys.append(Point(x: top.x - (top.x - left.x) * rng.range(band.pyramid), y: left.y + (top.y - left.y) * rng.range(band.lift)))
            summitKeys.insert(keys.count)
            keys.append(top)
            let col: Point
            if i + 1 < tops.count {
                let y = min(top.y, tops[i + 1].y) * rng.range(band.col)
                col = Point(x: top.x + (tops[i + 1].x - top.x) * rng.range(0.4, 0.6), y: y)
            } else {
                col = Point(x: 1, y: top.y * rng.range(0.25, 0.4))
            }
            keys.append(Point(x: top.x + (col.x - top.x) * rng.range(band.pyramid), y: col.y + (top.y - col.y) * rng.range(band.lift)))
            keys.append(col)
        }
        var line = [keys[0]]
        var summitAt: [Int] = []
        for k in 1..<keys.count {
            let a = keys[k - 1], b = keys[k]
            let pyramid = summitKeys.contains(k) || summitKeys.contains(k - 1)
            var segment = [a, b]
            var amplitude = band.rough * (0.15 * abs(b.y - a.y) + 0.35 * abs(b.x - a.x))
            for _ in 0..<5 {
                var next = [segment[0]]
                for j in 1..<segment.count {
                    let p = segment[j - 1], q = segment[j]
                    let x = (p.x + q.x) / 2 + rng.range(-0.12, 0.12) * (q.x - p.x)
                    var y = (p.y + q.y) / 2 + (pyramid ? rng.range(-1, 0.25) : rng.range(-1, 1)) * amplitude
                    y = min(y, max(a.y, b.y) - 0.002)
                    y = max(y, min(a.y, b.y) - 0.05, 0.03)
                    next.append(Point(x: x, y: y))
                    next.append(q)
                }
                segment = next
                amplitude *= 0.55
            }
            line.append(contentsOf: segment.dropFirst())
            if summitKeys.contains(k) { summitAt.append(line.count - 1) }
        }
        let summits = summitAt.map { line[$0] }
        return (simplify(line, tolerance: 0.003, keep: Set(summitAt)), summits)
    }

    // MARK: Nieve

    /// La nieve de la cima `summit` de la línea: lo que queda por encima de `depth` bajo ella, con
    /// lenguas que bajan por debajo.
    static func snowCap(_ line: [Point], at summit: Point, depth: Double, rng: inout SplitMix64) -> [Point]? {
        guard let top = line.firstIndex(where: { abs($0.x - summit.x) < 1e-9 && abs($0.y - summit.y) < 1e-9 }) else { return nil }
        return snowCap(line, from: top, snowLine: summit.y - depth, rng: &rng)
    }

    /// La nieve alrededor del punto `top` de la línea, por encima de `snowLine`: la cresta por arriba
    /// (con los cortes exactos con la línea de nieve) y lenguas por debajo.
    static func snowCap(_ line: [Point], from top: Int, snowLine: Double, rng: inout SplitMix64) -> [Point]? {
        guard line.indices.contains(top), line[top].y > snowLine else { return nil }
        var a = top, b = top
        while a > 0, line[a - 1].y > snowLine { a -= 1 }
        while b < line.count - 1, line[b + 1].y > snowLine { b += 1 }
        func cross(_ p: Point, _ q: Point) -> Point {
            let t = (snowLine - p.y) / (q.y - p.y)
            return Point(x: p.x + (q.x - p.x) * t, y: snowLine)
        }
        let left = a > 0 ? cross(line[a - 1], line[a]) : line[a]
        let right = b < line.count - 1 ? cross(line[b], line[b + 1]) : line[b]
        var cap = [left] + Array(line[a...b]) + [right]
        let depth = line[top].y - snowLine
        let teeth = max(2, min(6, Int((right.x - left.x) * 120)))
        for k in 1...teeth {
            let u = Double(k) / Double(teeth + 1)
            let tongue = depth * (k % 2 == 1 ? rng.range(0.3, 0.6) : rng.range(0, 0.12))
            cap.append(Point(x: right.x + (left.x - right.x) * u, y: max(0, snowLine - tongue)))
        }
        return cap
    }

    // MARK: Utilidades

    /// Douglas-Peucker: tramos rectos con sus esquinas. Los puntos de `keep` se quedan siempre.
    static func simplify(_ points: [Point], tolerance: Double, keep: Set<Int> = []) -> [Point] {
        guard points.count > 2 else { return points }
        var marked = [Bool](repeating: false, count: points.count)
        marked[0] = true
        marked[points.count - 1] = true
        for k in keep where points.indices.contains(k) { marked[k] = true }
        var stack = [(0, points.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let pa = points[a], pb = points[b]
            var worst = -1.0, index = -1
            for i in (a + 1)..<b {
                let t = (points[i].x - pa.x) / max(1e-12, pb.x - pa.x)
                let d = abs(points[i].y - (pa.y + (pb.y - pa.y) * t))
                if d > worst {
                    worst = d
                    index = i
                }
            }
            if worst > tolerance {
                marked[index] = true
                stack.append((a, index))
                stack.append((index, b))
            }
        }
        return points.indices.filter { marked[$0] }.map { points[$0] }
    }

    /// Una semilla estable a partir de un texto (FNV-1a).
    static func seed(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return hash
    }
}

/// Aleatorio con semilla (SplitMix64): la misma semilla, los mismos números en cualquier aparato.
struct SplitMix64: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// En [0, 1).
    mutating func unit() -> Double { Double(next() >> 11) / Double(UInt64(1) << 53) }

    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }

    mutating func range(_ r: ClosedRange<Double>) -> Double { range(r.lowerBound, r.upperBound) }
}
