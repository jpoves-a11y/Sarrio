import Foundation

/// Encuentra la línea de las montañas contra el cielo en una imagen pequeña de la cámara (brillo de
/// 0 a 255, fila 0 arriba): para cada columna, la fila donde arriba es claro y liso (cielo) y abajo
/// más oscuro (montaña), siguiendo una línea continua (programación dinámica: la línea no salta de
/// golpe). Con `prior` solo se busca cerca de donde se espera (el horizonte calculado).
public enum SkylineDetector {
    public struct Result: Sendable {
        /// Fila del horizonte en cada columna.
        public var rows: [Double]
        /// 0…1: lo claro que es el corte cielo-montaña (con niebla o nubes bajas, poco).
        public var confidence: Double
    }

    public static func detect(luma: [UInt8], columns: Int, rows: Int, prior: [Double?]? = nil, band: Int = 40) -> Result? {
        guard columns >= 8, rows >= 16, luma.count >= columns * rows else { return nil }
        let k = max(2, rows / 50) // filas a cada lado para comparar
        // Sumas acumuladas por columna: medias de cualquier tramo al instante
        var prefix = [Int](repeating: 0, count: columns * (rows + 1))
        for c in 0..<columns {
            var sum = 0
            for r in 0..<rows {
                sum += Int(luma[r * columns + c])
                prefix[c * (rows + 1) + r + 1] = sum
            }
        }
        func mean(_ c: Int, _ from: Int, _ to: Int) -> Double { // filas [from, to)
            Double(prefix[c * (rows + 1) + to] - prefix[c * (rows + 1) + from]) / Double(to - from)
        }
        let first = k, last = rows - k - 1
        guard last > first else { return nil }

        // Contraste en cada punto: claro arriba y oscuro abajo puntúa; al revés, poco
        var edge = [Double](repeating: 0, count: columns * rows)
        var magnitudes: [Double] = []
        magnitudes.reserveCapacity(columns * (last - first + 1))
        for c in 0..<columns {
            for r in first...last {
                let diff = mean(c, r - k, r) - mean(c, r + 1, r + 1 + k)
                edge[c * rows + r] = max(0, diff) + 0.25 * max(0, -diff)
                magnitudes.append(abs(diff))
            }
        }
        magnitudes.sort()
        let scale = magnitudes[magnitudes.count / 2] + 4 // el contraste típico de la imagen
        for i in edge.indices { edge[i] /= scale }

        // Filas posibles en cada columna (cerca del horizonte esperado, si se sabe)
        func range(_ c: Int) -> ClosedRange<Int> {
            guard let prior, c < prior.count, let p = prior[c], p.isFinite else { return first...last }
            let lo = max(first, Int(p) - band), hi = min(last, Int(p) + band)
            return lo <= hi ? lo...hi : first...last
        }

        // Programación dinámica: la mejor línea con saltos de como mucho 3 filas por columna
        let maxJump = 3, penalty = 0.15
        var score = [Double](repeating: -.infinity, count: columns * rows)
        var from = [Int](repeating: -1, count: columns * rows)
        for r in range(0) { score[r] = edge[r] }
        for c in 1..<columns {
            for r in range(c) {
                var best = -Double.infinity, arg = -1
                for p in max(first, r - maxJump)...min(last, r + maxJump) {
                    let s = score[(c - 1) * rows + p]
                    guard s > -.infinity else { continue }
                    let v = s - penalty * Double(abs(r - p))
                    if v > best { best = v; arg = p }
                }
                if arg >= 0 {
                    score[c * rows + r] = best + edge[c * rows + r]
                    from[c * rows + r] = arg
                }
            }
        }
        var end = -1, endScore = -Double.infinity
        for r in first...last where score[(columns - 1) * rows + r] > endScore {
            endScore = score[(columns - 1) * rows + r]
            end = r
        }
        guard end >= 0 else { return nil }
        var path = [Double](repeating: 0, count: columns)
        var r = end
        for c in stride(from: columns - 1, through: 0, by: -1) {
            path[c] = Double(r)
            if c > 0 { r = from[c * rows + r] }
            if r < 0 { return nil }
        }
        // Confianza: el contraste medio de la línea frente al típico de la imagen
        let mean = path.indices.reduce(0.0) { $0 + edge[$1 * rows + Int(path[$1])] } / Double(columns)
        return Result(rows: path, confidence: min(1, max(0, (mean - 1.5) / 4)))
    }
}

/// Encaja el horizonte que ve la cámara con el calculado: la brújula del iPhone se desvía unos grados,
/// y eso pondría los nombres en el pico de al lado. Busca el giro (`heading`) y el desfase vertical
/// (`pitch`) con los que horizonte(acimut − heading) + pitch ≈ lo que se ve.
public enum SkylineMatcher {
    public struct Fit: Sendable, Equatable {
        public var heading: Double
        public var pitch: Double
        /// Error típico que queda, en grados.
        public var residual: Double
        /// Hay un único encaje claro (en un horizonte plano, o con poca línea, no).
        public var confident: Bool
    }

    /// `observed`: puntos del horizonte detectado (acimut y elevación tal como los da la cámara).
    public static func fit(observed: [(azimuth: Double, elevation: Double)], skyline: (Double) -> Double,
                           headingRange: ClosedRange<Double> = -25...25, pitchRange: ClosedRange<Double> = -4...4) -> Fit? {
        guard observed.count >= 12 else { return nil }
        func evaluate(_ heading: Double) -> (pitch: Double, cost: Double) {
            var residuals = observed.map { $0.elevation - skyline($0.azimuth - heading) }
            residuals.sort()
            let pitch = min(pitchRange.upperBound, max(pitchRange.lowerBound, residuals[residuals.count / 2]))
            // Error truncado: unos cuantos puntos mal detectados no deben mandar
            let cost = residuals.reduce(0.0) { $0 + min(abs($1 - pitch), 2) } / Double(residuals.count)
            return (pitch, cost)
        }
        var costs: [(heading: Double, pitch: Double, cost: Double)] = []
        var h = headingRange.lowerBound
        while h <= headingRange.upperBound + 1e-9 {
            let e = evaluate(h)
            costs.append((h, e.pitch, e.cost))
            h += 0.25
        }
        guard var best = costs.min(by: { $0.cost < $1.cost }) else { return nil }
        // Afinar alrededor del mejor, sin salirse del margen
        var fine = max(headingRange.lowerBound, best.heading - 0.25)
        let fineEnd = min(headingRange.upperBound, best.heading + 0.25)
        while fine <= fineEnd + 1e-9 {
            let e = evaluate(fine)
            if e.cost < best.cost { best = (fine, e.pitch, e.cost) }
            fine += 0.05
        }
        // Claro si el mejor destaca sobre los giros lejanos (no solo sobre sus vecinos)
        let far = costs.filter { abs($0.heading - best.heading) > 3 }.map { $0.cost }.sorted()
        let typical = far.isEmpty ? best.cost : far[far.count / 2]
        let azimuths = observed.map { $0.azimuth }
        let span = (azimuths.max() ?? 0) - (azimuths.min() ?? 0)
        let confident = best.cost < 0.35 && typical - best.cost > 0.25 && span >= 6
        return Fit(heading: best.heading, pitch: best.pitch, residual: best.cost, confident: confident)
    }

    /// Hasta dónde se deja corregir el giro, a mano o solo: la desviación natural de la brújula del
    /// iPhone en ese momento (su `headingAccuracy`, en grados), entre 5° y 20°; 15° si iOS no la da.
    public static func headingTolerance(compassAccuracy: Double?) -> Double {
        guard let accuracy = compassAccuracy, accuracy.isFinite, accuracy > 0 else { return 15 }
        return min(20, max(5, accuracy))
    }

    /// Y el desfase vertical, unos pocos grados: la gravedad apenas se desvía.
    public static let pitchTolerance: Double = 3
}

/// Reparte los nombres de los picos por la pantalla sin que se pisen: cada uno encima de su cima y,
/// si choca con otro más importante, unos escalones más arriba (con su línea hasta la cima). Los
/// que no caben se quedan sin nombre.
public enum LabelLayout {
    public struct Candidate: Sendable {
        public var id: Int64
        /// La cima en la pantalla.
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var priority: Double
        /// El escalón en el que estaba (se prueba primero: así no salta de un fotograma a otro).
        public var preferredStep: Int

        public init(id: Int64, x: Double, y: Double, width: Double, height: Double, priority: Double, preferredStep: Int = 0) {
            self.id = id
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.priority = priority
            self.preferredStep = preferredStep
        }
    }

    public struct Placement: Sendable, Equatable {
        public var id: Int64
        /// Centro de la etiqueta.
        public var x: Double
        public var y: Double
        /// La cima a la que apunta.
        public var anchorX: Double
        public var anchorY: Double
        /// Cuántos escalones ha subido para no pisar a otra.
        public var step: Int
    }

    public static func place(_ candidates: [Candidate], width: Double, height: Double, gap: Double = 6, lift: Double = 22,
                             maxSteps: Int = 4, limit: Int = 14, top: Double = 0) -> [Placement] {
        var placed: [(placement: Placement, minX: Double, minY: Double, maxX: Double, maxY: Double)] = []
        for c in candidates.sorted(by: { $0.priority > $1.priority }) {
            guard placed.count < limit else { break }
            guard c.x >= 0, c.x <= width, c.y >= top, c.y <= height else { continue }
            let x = min(width - c.width / 2 - 4, max(c.width / 2 + 4, c.x))
            let preferred = min(maxSteps, max(0, c.preferredStep))
            for step in [preferred] + (0...maxSteps).filter({ $0 != preferred }) {
                let bottom = c.y - lift - Double(step) * (c.height + gap)
                let rect = (minX: x - c.width / 2, minY: bottom - c.height, maxX: x + c.width / 2, maxY: bottom)
                guard rect.minY >= top else { continue }
                let clash = placed.contains {
                    rect.minX < $0.maxX + gap && rect.maxX > $0.minX - gap && rect.minY < $0.maxY + gap && rect.maxY > $0.minY - gap
                }
                if !clash {
                    placed.append((Placement(id: c.id, x: x, y: bottom - c.height / 2, anchorX: c.x, anchorY: c.y, step: step),
                                   rect.minX, rect.minY, rect.maxX, rect.maxY))
                    break
                }
            }
        }
        return placed.map { $0.placement }
    }
}
