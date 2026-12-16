import Foundation

/// El horizonte calculado como función del acimut, con lo lejos que está en cada dirección: lo que la
/// calibración compara con lo que ve la cámara.
public struct SkylineProfile: Sendable {
    public let elevation: [Double]
    public let distance: [Double]

    public init(elevation: [Double], distance: [Double]) {
        self.elevation = elevation
        self.distance = distance.count == elevation.count ? distance : Array(repeating: 10_000, count: elevation.count)
    }

    public var isEmpty: Bool { elevation.isEmpty }
    var step: Double { 360 / Double(max(1, elevation.count)) }

    /// La elevación del horizonte en un acimut cualquiera (interpolada).
    public func angle(at azimuth: Double) -> Double {
        let n = elevation.count
        guard n > 0 else { return 0 }
        let x = Sight.normalizedAzimuth(azimuth) / step
        let i = Int(x) % n, j = (i + 1) % n
        let f = x - Double(Int(x))
        return elevation[i] * (1 - f) + elevation[j] * f
    }

    /// A qué distancia está el horizonte en ese acimut (metros).
    public func distance(at azimuth: Double) -> Double {
        let n = distance.count
        guard n > 0 else { return 10_000 }
        return distance[Int((Sight.normalizedAzimuth(azimuth) / step).rounded()) % n]
    }

    /// Pendiente del horizonte (grados de elevación por grado de acimut), medida en ±`span` grados.
    public func slope(at azimuth: Double, span: Double = 0.5) -> Double {
        (angle(at: azimuth + span) - angle(at: azimuth - span)) / (2 * span)
    }

    /// Lo que se puede equivocar el horizonte calculado en esa dirección (grados): el relieve tiene
    /// celdas de unos 30 m, que de cerca son varios grados y de lejos casi nada.
    public func uncertainty(at azimuth: Double) -> Double {
        0.04 + atan(25 / max(200, distance(at: azimuth))) * 180 / .pi
    }

    /// Lo más alto y lo más bajo que puede quedar el horizonte en cada rayo con un giro de la brújula
    /// entre `headings` (lo que se ve es horizonte(acimut − giro)).
    public struct Envelope: Sendable {
        let upper: [Double]
        let lower: [Double]
    }

    public func envelope(headings: ClosedRange<Double>) -> Envelope {
        let n = elevation.count
        guard n > 0 else { return Envelope(upper: [], lower: []) }
        let from = Int((headings.lowerBound / step).rounded(.down)), to = Int((headings.upperBound / step).rounded(.up))
        var upper = [Double](repeating: -90, count: n), lower = [Double](repeating: 90, count: n)
        for b in 0..<n {
            var high = -90.0, low = 90.0
            for k in from...max(from, to) {
                let v = elevation[((b - k) % n + n) % n]
                high = max(high, v)
                low = min(low, v)
            }
            upper[b] = high
            lower[b] = low
        }
        return Envelope(upper: upper, lower: lower)
    }

    /// Los límites en un acimut cualquiera (con los dos rayos vecinos, por si acaso).
    func envelope(_ envelope: Envelope, at azimuth: Double) -> (upper: Double, lower: Double) {
        let n = envelope.upper.count
        guard n > 0 else { return (90, -90) }
        let x = Sight.normalizedAzimuth(azimuth) / step
        let i = Int(x) % n, j = (i + 1) % n
        return (max(envelope.upper[i], envelope.upper[j]), min(envelope.lower[i], envelope.lower[j]))
    }
}

/// Encaja el horizonte calculado con lo que ve la cámara, sin extraer antes una línea (que se
/// rompería con un árbol, una nube o el destello del sol):
/// 1. Búsqueda global: para cada giro y desfase, cuánto cuadra el horizonte calculado con el mapa de
///    cielo y monte de la imagen (cielo encima y monte debajo, en cada columna), con cada columna
///    acotada (lo que tapa el horizonte no manda) y pesada por lo fiable que es el relieve a esa
///    distancia.
/// 2. Ajuste fino: el borde de cada franja a resolución completa y mínimos cuadrados robustos sobre
///    el giro y el desfase, con su incertidumbre. Con un horizonte plano, el giro no se puede saber.
///
/// Lo que se ve es horizonte(acimut − giro) + desfase.
public enum SkylineAligner {
    public struct Search: Sendable, Equatable {
        public var heading: Double
        public var pitch: Double
        /// Media por columna de lo que se aparta de su mejor borde (0 perfecto; −`truncation`, nada).
        public var score: Double
        /// 0…1: cuánto gana el mejor encaje al mejor con otro giro (a más de 1,5°).
        public var distinctness: Double
        /// 0…1: parte de las columnas (por su peso) que cuadran con el encaje.
        public var agreement: Double
    }

    public struct BoundaryPoint: Sendable, Equatable {
        public var azimuth: Double
        public var elevation: Double

        public init(azimuth: Double, elevation: Double) {
            self.azimuth = azimuth
            self.elevation = elevation
        }
    }

    public struct Measurement: Sendable, Equatable {
        public var heading: Double
        public var pitch: Double
        /// Incertidumbre (grados, una desviación típica); infinita si no se puede saber.
        public var headingSigma: Double
        public var pitchSigma: Double
        /// 0…1: lo que se fía de esta medida.
        public var quality: Double
        /// El borde de las montañas encontrado (direcciones tal como las da la cámara), para pintarlo.
        public var boundary: [BoundaryPoint]

        public init(heading: Double, pitch: Double, headingSigma: Double, pitchSigma: Double, quality: Double,
                    boundary: [BoundaryPoint] = []) {
            self.heading = heading
            self.pitch = pitch
            self.headingSigma = headingSigma
            self.pitchSigma = pitchSigma
            self.quality = quality
            self.boundary = boundary
        }

        /// Si el horizonte tenía forma suficiente para saber el giro.
        public var headingObservable: Bool { headingSigma.isFinite }
    }

    /// Lo que cuenta como máximo una columna que no cuadra (en unidades de log-probabilidad): unas
    /// tres celdas de cielo o monte claros.
    public static let truncation = 24.0

    // MARK: Búsqueda global

    /// Una columna de la rejilla preparada para puntuar bordes: su geometría, su puntuación de cielo
    /// encima y monte debajo en cada posición (con la tolerancia del relieve) y su mejor valor.
    struct Column {
        var elevation: [Double]
        /// Acimut seguido (sin saltar en el norte)
        var azimuth: [Double]
        /// Puntuación (con tolerancia) con el borde en cada posición entera 0…filas
        var tolerant: [Double] = []
        var best = 0.0
        var weight = 1.0

        var rows: Int { elevation.count }

        /// El acimut en una posición de borde (las celdas tienen su centro en fila + 0,5).
        func azimuth(atBoundary y: Double) -> Double {
            let t = min(Double(rows - 1), max(0, y - 0.5))
            let i = min(rows - 2, Int(t)), f = t - Double(i)
            return azimuth[i] * (1 - f) + azimuth[i + 1] * f
        }

        /// La posición del borde (0…filas) donde la elevación vale `target`; fuera de la imagen, en el borde.
        func row(for target: Double) -> Double {
            let n = rows
            if target >= elevation[0] {
                return max(0, 0.5 - (target - elevation[0]) / max(1e-6, elevation[0] - elevation[1]))
            }
            if target <= elevation[n - 1] {
                return min(Double(n), Double(n) - 0.5 + (elevation[n - 1] - target) / max(1e-6, elevation[n - 2] - elevation[n - 1]))
            }
            var low = 0, high = n - 1
            while high - low > 1 {
                let mid = (low + high) / 2
                if elevation[mid] >= target { low = mid } else { high = mid }
            }
            return Double(low) + 0.5 + (elevation[low] - target) / max(1e-9, elevation[low] - elevation[high])
        }

        /// Dónde cruza esta columna el horizonte calculado con ese giro y desfase.
        func crossing(heading: Double, pitch: Double, profile: SkylineProfile, hint: Double) -> Double {
            var y = hint
            for _ in 0..<2 { y = row(for: profile.angle(at: azimuth(atBoundary: y) - heading) + pitch) }
            return y
        }

        func value(at y: Double) -> Double {
            let t = min(Double(rows), max(0, y))
            let i = min(rows - 1, Int(t)), f = t - Double(i)
            return tolerant[i] * (1 - f) + tolerant[i + 1] * f
        }
    }

    /// La geometría de una columna; nil si no baja de arriba abajo (el móvil boca abajo o al cielo).
    static func geometry(_ grid: SkyGrid, column c: Int) -> Column? {
        let rows = grid.rows, columns = grid.columns
        var elevation = [Double](repeating: 0, count: rows), azimuth = [Double](repeating: 0, count: rows)
        for r in 0..<rows {
            elevation[r] = Double(grid.elevation[r * columns + c])
            let a = Double(grid.azimuth[r * columns + c])
            azimuth[r] = r == 0 ? a : azimuth[r - 1] + Sight.azimuthDifference(azimuth[r - 1], a)
            if r > 0, elevation[r] >= elevation[r - 1] { return nil }
        }
        return Column(elevation: elevation, azimuth: azimuth)
    }

    static func columns(grid: SkyGrid, logOdds: [Float], profile: SkylineProfile, headings: ClosedRange<Double>,
                        pitches: ClosedRange<Double>) -> [Column] {
        let rows = grid.rows, columns = grid.columns
        let envelope = profile.envelope(headings: headings)
        let center = (headings.lowerBound + headings.upperBound) / 2
        var result: [Column] = []
        result.reserveCapacity(columns)
        for c in 0..<columns {
            guard var column = geometry(grid, column: c) else { continue }
            // Puntuación con el borde en y: lo de arriba, cielo; lo de abajo, monte
            var prefix = [Double](repeating: 0, count: rows + 1)
            for r in 0..<rows { prefix[r + 1] = prefix[r] + Double(logOdds[r * columns + c]) }
            let total = prefix[rows]
            let region = prefix.map { 2 * $0 - total }
            // Tolerancia: lo que se puede equivocar el relieve en esta dirección
            let middle = column.azimuth[rows / 2]
            let sigma = profile.uncertainty(at: middle - center)
            let degreesPerRow = max(1e-6, (column.elevation[0] - column.elevation[rows - 1]) / Double(rows - 1))
            let window = Int((0.7 * sigma / degreesPerRow).rounded())
            var tolerant = region
            if window > 0 {
                for y in 0...rows {
                    var m = -Double.infinity
                    for k in max(0, y - window)...min(rows, y + window) { m = max(m, region[k]) }
                    tolerant[y] = m
                }
            }
            column.tolerant = tolerant
            // Su mejor borde, donde puede estar el horizonte
            let bounds = profile.envelope(envelope, at: middle)
            let top = Int(column.row(for: bounds.upper + pitches.upperBound + 1).rounded(.down))
            let bottom = Int(column.row(for: bounds.lower + pitches.lowerBound - 1).rounded(.up))
            let low = max(0, min(rows, top)), high = max(low, min(rows, bottom))
            column.best = tolerant[low...high].max() ?? 0
            column.weight = max(0.05, 1 / (1 + (sigma / 0.25) * (sigma / 0.25)))
            result.append(column)
        }
        return result
    }

    static func score(_ columns: [Column], heading: Double, pitch: Double, profile: SkylineProfile, hints: inout [Double]) -> Double {
        var total = 0.0, weights = 0.0
        for i in columns.indices {
            let column = columns[i]
            let y = column.crossing(heading: heading, pitch: pitch, profile: profile, hint: hints[i])
            hints[i] = y
            total += column.weight * max(-truncation, column.value(at: y) - column.best)
            weights += column.weight
        }
        return weights > 0 ? total / weights : -truncation
    }

    static func values(_ range: ClosedRange<Double>, step: Double) -> [Double] {
        guard range.upperBound - range.lowerBound > 1e-9 else { return [range.lowerBound] }
        var result: [Double] = []
        var v = range.lowerBound
        while v < range.upperBound - 1e-9 {
            result.append(v)
            v += step
        }
        result.append(range.upperBound)
        return result
    }

    /// El giro y el desfase que mejor encajan el horizonte calculado con el mapa de cielo de la imagen
    /// (`logOdds`, de `SkyClassifier`), buscando en `headings` × `pitches`.
    public static func search(grid: SkyGrid, logOdds: [Float], profile: SkylineProfile, headings: ClosedRange<Double>,
                              pitches: ClosedRange<Double>, headingStep: Double = 0.5, pitchStep: Double = 0.2) -> Search? {
        guard grid.isValid, logOdds.count == grid.columns * grid.rows, !profile.isEmpty else { return nil }
        let prepared = columns(grid: grid, logOdds: logOdds, profile: profile, headings: headings, pitches: pitches)
        guard prepared.count >= max(4, grid.columns / 4) else { return nil }
        var hints = prepared.map { Double($0.rows) / 2 }

        var coarse: [(heading: Double, pitch: Double, score: Double)] = []
        for h in values(headings, step: headingStep) {
            for p in values(pitches, step: pitchStep) {
                coarse.append((h, p, score(prepared, heading: h, pitch: p, profile: profile, hints: &hints)))
            }
        }
        guard var best = coarse.max(by: { $0.score < $1.score }) else { return nil }
        // Afinar alrededor del mejor
        let fineHeadings = max(headings.lowerBound, best.heading - headingStep * 1.2)...min(headings.upperBound, best.heading + headingStep * 1.2)
        let finePitches = max(pitches.lowerBound, best.pitch - pitchStep * 1.5)...min(pitches.upperBound, best.pitch + pitchStep * 1.5)
        for h in values(fineHeadings, step: 0.05) {
            for p in values(finePitches, step: 0.05) {
                let s = score(prepared, heading: h, pitch: p, profile: profile, hints: &hints)
                if s > best.score { best = (h, p, s) }
            }
        }
        // ¿Hay otro giro casi igual de bueno? (un horizonte que se repite, o uno plano)
        let rivals = coarse.filter { abs($0.heading - best.heading) > 1.5 }.map(\.score)
        let second = rivals.max() ?? -truncation
        var agreeing = 0.0, weights = 0.0
        for (i, column) in prepared.enumerated() {
            let y = column.crossing(heading: best.heading, pitch: best.pitch, profile: profile, hint: hints[i])
            if column.value(at: y) - column.best > -truncation / 4 { agreeing += column.weight }
            weights += column.weight
        }
        return Search(heading: best.heading, pitch: best.pitch, score: best.score,
                      distinctness: max(0, min(1, (best.score - second) / truncation)),
                      agreement: weights > 0 ? agreeing / weights : 0)
    }

    /// Dónde cruza el horizonte calculado cada columna de la rejilla (posición de borde 0…filas; nil
    /// si la columna no sirve), para cortar ahí las franjas del ajuste fino.
    public static func crossings(grid: SkyGrid, profile: SkylineProfile, heading: Double, pitch: Double) -> [Double?] {
        guard grid.isValid, !profile.isEmpty else { return [] }
        return (0..<grid.columns).map { c in
            geometry(grid, column: c)?.crossing(heading: heading, pitch: pitch, profile: profile, hint: Double(grid.rows) / 2)
        }
    }

    // MARK: Ajuste fino

    /// El borde de cada franja (con precisión de muestra) y el giro y desfase que mejor lo explican,
    /// con su incertidumbre. `sampleAngle`: lo que mide una muestra de las franjas, en grados.
    public static func refine(strips: [SkyStrip], model: SkyModel, profile: SkylineProfile, start: Search,
                              headings: ClosedRange<Double>, pitches: ClosedRange<Double>, sampleAngle: Double) -> Measurement? {
        var points: [BoundaryPoint] = []
        for strip in strips {
            if let point = boundary(of: strip, model: model) { points.append(point) }
        }
        return fit(points, profile: profile, start: start, headings: headings, pitches: pitches, sampleAngle: sampleAngle)
    }

    /// El borde cielo-monte de una franja, o nil si no hay uno claro dentro de ella.
    static func boundary(of strip: SkyStrip, model: SkyModel) -> BoundaryPoint? {
        let n = strip.luma.count
        guard n >= 6, strip.cb.count == n, strip.cr.count == n, strip.texture.count == n else { return nil }
        let rise = strip.endElevation - strip.startElevation
        let turn = Sight.azimuthDifference(strip.startAzimuth, strip.endAzimuth)
        var odds = [Double](repeating: 0, count: n)
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            let t = (Double(i) + 0.5) / Double(n)
            odds[i] = Double(model.logOdds(luma: strip.luma[i], cb: strip.cb[i], cr: strip.cr[i], texture: strip.texture[i],
                                           elevation: strip.startElevation + rise * t))
            prefix[i + 1] = prefix[i] + odds[i]
        }
        let total = prefix[n]
        var bestY = 0, bestValue = -Double.infinity
        for y in 0...n {
            let v = 2 * prefix[y] - total
            if v > bestValue {
                bestValue = v
                bestY = y
            }
        }
        // Tiene que haber cielo encima y monte debajo de verdad, no todo cielo o todo monte
        let edges = max(2 * prefix[0] - total, 2 * prefix[n] - total)
        guard bestY > 0, bestY < n, bestValue - edges >= 6 else { return nil }
        var position = Double(bestY)
        let above = odds[bestY - 1], below = odds[bestY]
        if above > 0, below < 0 { position = Double(bestY) - 0.5 + above / (above - below) }
        let t = position / Double(n)
        return BoundaryPoint(azimuth: Sight.normalizedAzimuth(strip.startAzimuth + turn * t), elevation: strip.startElevation + rise * t)
    }

    /// Mínimos cuadrados robustos (Huber) del giro y el desfase sobre los puntos del borde.
    static func fit(_ points: [BoundaryPoint], profile: SkylineProfile, start: Search, headings: ClosedRange<Double>,
                    pitches: ClosedRange<Double>, sampleAngle: Double) -> Measurement? {
        guard points.count >= 8 else { return nil }
        var h = start.heading, p = start.pitch
        func residual(_ q: BoundaryPoint) -> Double { q.elevation - p - profile.angle(at: q.azimuth - h) }
        func sigma(_ q: BoundaryPoint) -> Double {
            let dem = profile.uncertainty(at: q.azimuth - h)
            return (sampleAngle * sampleAngle + dem * dem).squareRoot()
        }
        // Fuera lo que está lejos del encaje global (un árbol, una nube)
        let used = points.filter { abs(residual($0)) <= max(1.0, 5 * sigma($0)) }
        guard used.count >= 8 else { return nil }

        // Lo que se apartan de verdad los puntos, en unidades de su σ (el relieve suele ir mejor que su
        // σ, y entonces las copas de los árboles, que sobresalen 1-2°, se ven como lo que son)
        func robustScale() -> Double {
            let z = used.map { abs(residual($0)) / sigma($0) }.sorted()
            return max(0.25, 1.4826 * z[z.count / 2])
        }
        /// Peso de Tukey (0 fuera de 4,685 escalas) entre σ² escalada.
        func weight(_ q: BoundaryPoint, _ scale: Double) -> Double {
            let s = sigma(q) * scale, u = abs(residual(q)) / s
            guard u < 4.685 else { return 0 }
            let t = 1 - (u / 4.685) * (u / 4.685)
            return t * t / (s * s)
        }

        var scale = robustScale()
        var a = 0.0, b = 0.0, c = 0.0
        for iteration in 0..<12 {
            if iteration > 0, iteration % 3 == 0 { scale = robustScale() }
            a = 0; b = 0; c = 0
            var g0 = 0.0, g1 = 0.0
            for q in used {
                let w = weight(q, scale)
                guard w > 0 else { continue }
                let r = residual(q)
                let jh = profile.slope(at: q.azimuth - h), jp = -1.0
                a += w * jh * jh
                b += w * jh * jp
                c += w * jp * jp
                g0 += w * jh * r
                g1 += w * jp * r
            }
            let det = a * c - b * b
            guard det > 1e-12 else { break }
            let dh = -(c * g0 - b * g1) / det
            let dp = -(a * g1 - b * g0) / det
            h = min(headings.upperBound, max(headings.lowerBound, h + dh))
            p = min(pitches.upperBound, max(pitches.lowerBound, p + dp))
            if abs(dh) < 0.002 && abs(dp) < 0.002 && iteration >= 3 { break }
        }
        let det = a * c - b * b
        guard c > 0 else { return nil }
        let inliers = used.filter { weight($0, scale) > 0 }
        guard inliers.count >= 8 else { return nil }

        // Los errores del relieve van juntos a lo largo de unos cientos de metros: puntos vecinos no son
        // medidas independientes (de cerca, muchos grados). Se cuentan solo las independientes.
        let distances = inliers.map { profile.distance(at: $0.azimuth - h) }.sorted()
        let correlation = atan(300 / max(300, distances[distances.count / 2])) * 180 / .pi
        let azimuths = inliers.map { Sight.azimuthDifference(inliers[0].azimuth, $0.azimuth) }
        let span = (azimuths.max() ?? 0) - (azimuths.min() ?? 0)
        let independent = max(2, span / max(0.2, correlation))
        let inflation = max(1, Double(inliers.count) / independent).squareRoot()

        var headingSigma = det > 1e-12 ? (c / det).squareRoot() * inflation : .infinity
        var pitchSigma = (det > 1e-12 ? (a / det).squareRoot() : (1 / c).squareRoot()) * inflation
        // Si en la búsqueda global otro giro quedaba cerca, el ajuste fino puede haber caído en el que no es
        if start.distinctness < 0.05 { headingSigma = max(headingSigma, (0.05 - start.distinctness) * 20) }

        // Con poca forma (horizonte plano) o con otro giro casi igual de bueno (un horizonte que se
        // repite), el giro no se sabe: solo el desfase, con el giro de partida
        if headingSigma > 2.5 || start.distinctness < 0.02 {
            headingSigma = .infinity
            h = start.heading
            p = start.pitch
            var weights = 0.0
            for _ in 0..<10 {
                var sum = 0.0
                weights = 0
                for q in used {
                    let w = weight(q, scale)
                    sum += w * residual(q)
                    weights += w
                }
                guard weights > 0 else { break }
                let dp = sum / weights
                p = min(pitches.upperBound, max(pitches.lowerBound, p + dp))
                if abs(dp) < 0.002 { break }
            }
            pitchSigma = (1 / max(1e-9, weights)).squareRoot() * inflation
        }
        let quality = Double(inliers.count) / Double(points.count)
            * min(1, Double(inliers.count) / 30)
            * min(1, start.agreement / 0.5)
        return Measurement(heading: h, pitch: p, headingSigma: headingSigma, pitchSigma: pitchSigma,
                           quality: max(0, min(1, quality)), boundary: inliers)
    }
}
