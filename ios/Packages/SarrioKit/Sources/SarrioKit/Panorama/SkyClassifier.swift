import Foundation

/// La imagen de la cámara reducida a una rejilla (fila 0 arriba, columnas de izquierda a derecha): el
/// color y la textura de cada celda y hacia dónde mira su centro, con la orientación de ARKit.
public struct SkyGrid: Sendable {
    public let columns: Int
    public let rows: Int
    /// Brillo (Y), Cb y Cr de cada celda (0…255), fila a fila.
    public var luma: [Float]
    public var cb: [Float]
    public var cr: [Float]
    /// Cuánto varía el brillo dentro de la celda (desviación típica): el cielo es liso.
    public var texture: [Float]
    /// Hacia dónde mira el centro de cada celda: acimut (0…360) y elevación, en grados.
    public var azimuth: [Float]
    public var elevation: [Float]

    public init(columns: Int, rows: Int, luma: [Float], cb: [Float], cr: [Float], texture: [Float],
                azimuth: [Float], elevation: [Float]) {
        self.columns = columns
        self.rows = rows
        self.luma = luma
        self.cb = cb
        self.cr = cr
        self.texture = texture
        self.azimuth = azimuth
        self.elevation = elevation
    }

    var isValid: Bool {
        let n = columns * rows
        return columns >= 4 && rows >= 8 && [luma.count, cb.count, cr.count, texture.count, azimuth.count, elevation.count].allSatisfy { $0 == n }
    }
}

/// Una franja fina de la imagen a resolución completa, de arriba abajo, cruzando el horizonte: para
/// encontrar el borde con precisión de píxel. Recta: la dirección de cada muestra se interpola entre
/// la de la primera y la de la última.
public struct SkyStrip: Sendable {
    public var luma: [Float]
    public var cb: [Float]
    public var cr: [Float]
    public var texture: [Float]
    public var startAzimuth: Double
    public var startElevation: Double
    public var endAzimuth: Double
    public var endElevation: Double

    public init(luma: [Float], cb: [Float], cr: [Float], texture: [Float], startAzimuth: Double, startElevation: Double,
                endAzimuth: Double, endElevation: Double) {
        self.luma = luma
        self.cb = cb
        self.cr = cr
        self.texture = texture
        self.startAzimuth = startAzimuth
        self.startElevation = startElevation
        self.endAzimuth = endAzimuth
        self.endElevation = endElevation
    }
}

/// Qué es cielo en esta imagen, aprendido de ella misma: el color del cielo (que cambia con la altura,
/// el degradado) y el del monte, con su dispersión; y la textura (el cielo es liso). Da, para cada
/// punto, el logaritmo de lo más probable que es cielo que monte (positivo: cielo).
public struct SkyModel: Sendable {
    /// Cielo: color en la elevación `reference` y cuánto cambia por grado (Y, Cb, Cr, textura).
    let skyBase: [Double]
    let skySlope: [Double]
    let reference: Double
    /// Hasta dónde se fía del degradado (no se extrapola más allá)
    let lowest: Double
    let highest: Double
    let skyInverse: [Double]
    let skyLogDet: Double
    let groundMean: [Double]
    let groundInverse: [Double]
    let groundLogDet: Double

    /// Lo que vale de más un punto por ser «raro» para los dos (el monte es más variado que el cielo).
    static let maxLogDetGap = 6.0
    static let limit: Float = 8

    static func features(luma: Float, cb: Float, cr: Float, texture: Float) -> (Double, Double, Double, Double) {
        (Double(luma), Double(cb), Double(cr), 20 * log(1 + Double(max(0, texture))))
    }

    public func logOdds(luma: Float, cb: Float, cr: Float, texture: Float, elevation: Double) -> Float {
        let f = Self.features(luma: luma, cb: cb, cr: cr, texture: texture)
        let e = min(highest, max(lowest, elevation)) - reference
        let ds = Self.mahalanobis(f.0 - (skyBase[0] + skySlope[0] * e), f.1 - (skyBase[1] + skySlope[1] * e),
                                  f.2 - (skyBase[2] + skySlope[2] * e), f.3 - (skyBase[3] + skySlope[3] * e), skyInverse)
        let dg = Self.mahalanobis(f.0 - groundMean[0], f.1 - groundMean[1], f.2 - groundMean[2], f.3 - groundMean[3], groundInverse)
        let gap = min(Self.maxLogDetGap, groundLogDet - skyLogDet)
        let value = 0.5 * (dg - ds) + 0.5 * gap
        return Float(min(Double(Self.limit), max(-Double(Self.limit), value)))
    }

    static func mahalanobis(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ m: [Double]) -> Double {
        let v = [a, b, c, d]
        var sum = 0.0
        for i in 0..<4 {
            var row = 0.0
            for j in 0..<4 { row += m[i * 4 + j] * v[j] }
            sum += v[i] * row
        }
        return sum
    }
}

/// Aprende en cada imagen qué es cielo y qué es monte, sin depender del brillo (con sol, la roca y la
/// nieve pueden brillar tanto o más que el cielo): color (lo azul del cielo), brillo y textura.
///
/// Se entrena con las celdas seguras: por encima de lo más alto que puede estar el horizonte con el
/// margen de la brújula (y del desfase vertical) es cielo; por debajo de lo más bajo, monte.
public enum SkyClassifier {
    /// Dispersión mínima de cada rasgo (Y, Cb, Cr, textura): sin ella, un cielo muy liso haría monte
    /// cualquier matiz.
    static let skyFloor: [Double] = [12, 3.5, 3.5, 6]
    static let groundFloor: [Double] = [22, 8, 8, 10]

    public static func train(grid: SkyGrid, profile: SkylineProfile, headings: ClosedRange<Double>,
                             pitches: ClosedRange<Double>, margin: Double = 0.8, minimumSky: Int = 30) -> SkyModel? {
        guard grid.isValid, !profile.isEmpty else { return nil }
        let envelope = profile.envelope(headings: headings)
        var sky: [Int] = []
        var ground: [Int] = []
        for i in 0..<(grid.columns * grid.rows) {
            let az = Double(grid.azimuth[i]), el = Double(grid.elevation[i])
            let bounds = profile.envelope(envelope, at: az)
            if el > bounds.upper + pitches.upperBound + margin {
                sky.append(i)
            } else if el < bounds.lower + pitches.lowerBound - margin {
                ground.append(i)
            }
        }
        guard sky.count >= minimumSky else { return nil }

        func feature(_ i: Int) -> [Double] {
            let f = SkyModel.features(luma: grid.luma[i], cb: grid.cb[i], cr: grid.cr[i], texture: grid.texture[i])
            return [f.0, f.1, f.2, f.3]
        }

        // Cielo: cada rasgo, una recta con la elevación (el degradado), ajustada dos veces sin los
        // puntos raros (nubes, pájaros, el sol)
        let skyFeatures = sky.map(feature)
        let skyElevation = sky.map { Double(grid.elevation[$0]) }
        var inliers = Array(skyFeatures.indices)
        var base = [Double](repeating: 0, count: 4), slope = [Double](repeating: 0, count: 4)
        var reference = 0.0
        for pass in 0..<3 {
            reference = inliers.reduce(0) { $0 + skyElevation[$1] } / Double(inliers.count)
            var sxx = 0.0
            for i in inliers { sxx += (skyElevation[i] - reference) * (skyElevation[i] - reference) }
            for k in 0..<4 {
                let mean = inliers.reduce(0) { $0 + skyFeatures[$1][k] } / Double(inliers.count)
                var sxy = 0.0
                for i in inliers { sxy += (skyElevation[i] - reference) * (skyFeatures[i][k] - mean) }
                base[k] = mean
                slope[k] = sxx > 1e-9 ? sxy / sxx : 0
            }
            guard pass < 2 else { break }
            // Fuera lo que se aparta mucho en algún rasgo (más que 4 veces su dispersión típica)
            var spreads = [Double](repeating: 0, count: 4)
            for k in 0..<4 {
                let deviations = inliers.map { abs(skyFeatures[$0][k] - (base[k] + slope[k] * (skyElevation[$0] - reference))) }.sorted()
                spreads[k] = max(skyFloor[k] * 0.5, 1.4826 * deviations[deviations.count / 2])
            }
            let kept = inliers.filter { i in
                (0..<4).allSatisfy { k in abs(skyFeatures[i][k] - (base[k] + slope[k] * (skyElevation[i] - reference))) <= 4 * spreads[k] }
            }
            guard kept.count >= max(10, minimumSky / 2) else { break }
            inliers = kept
        }
        var skyCovariance = [Double](repeating: 0, count: 16)
        for i in inliers {
            let e = skyElevation[i] - reference
            let r = (0..<4).map { skyFeatures[i][$0] - (base[$0] + slope[$0] * e) }
            for a in 0..<4 { for b in 0..<4 { skyCovariance[a * 4 + b] += r[a] * r[b] } }
        }
        for k in 0..<16 { skyCovariance[k] /= Double(inliers.count) }
        for k in 0..<4 { skyCovariance[k * 4 + k] += skyFloor[k] * skyFloor[k] }

        // Monte: una nube ancha (nieve, roca, bosque, todo junto)
        var groundMean: [Double] = [110, 128, 128, 60]
        var groundCovariance = [Double](repeating: 0, count: 16)
        if ground.count >= 30 {
            let features = ground.map(feature)
            for k in 0..<4 { groundMean[k] = features.reduce(0) { $0 + $1[k] } / Double(features.count) }
            for f in features {
                for a in 0..<4 { for b in 0..<4 { groundCovariance[a * 4 + b] += (f[a] - groundMean[a]) * (f[b] - groundMean[b]) } }
            }
            for k in 0..<16 { groundCovariance[k] /= Double(features.count) }
        } else {
            let defaults: [Double] = [60, 25, 25, 25]
            for k in 0..<4 { groundCovariance[k * 4 + k] = defaults[k] * defaults[k] }
        }
        for k in 0..<4 { groundCovariance[k * 4 + k] += groundFloor[k] * groundFloor[k] }

        guard let skyInverse = invert(skyCovariance), let groundInverse = invert(groundCovariance) else { return nil }
        let elevations = inliers.map { skyElevation[$0] }
        return SkyModel(skyBase: base, skySlope: slope, reference: reference,
                        lowest: (elevations.min() ?? reference) - 4, highest: elevations.max() ?? reference,
                        skyInverse: skyInverse.inverse, skyLogDet: skyInverse.logDet,
                        groundMean: groundMean, groundInverse: groundInverse.inverse, groundLogDet: groundInverse.logDet)
    }

    /// Cielo o monte en cada celda de la rejilla (positivo: cielo).
    public static func classify(_ grid: SkyGrid, with model: SkyModel) -> [Float] {
        (0..<(grid.columns * grid.rows)).map { i in
            model.logOdds(luma: grid.luma[i], cb: grid.cb[i], cr: grid.cr[i], texture: grid.texture[i], elevation: Double(grid.elevation[i]))
        }
    }

    /// Inversa y logaritmo del determinante de una matriz simétrica definida positiva de 4×4 (Cholesky).
    static func invert(_ m: [Double]) -> (inverse: [Double], logDet: Double)? {
        let n = 4
        var l = [Double](repeating: 0, count: 16)
        for i in 0..<n {
            for j in 0...i {
                var sum = m[i * n + j]
                for k in 0..<j { sum -= l[i * n + k] * l[j * n + k] }
                if i == j {
                    guard sum > 1e-12 else { return nil }
                    l[i * n + i] = sum.squareRoot()
                } else {
                    l[i * n + j] = sum / l[j * n + j]
                }
            }
        }
        var logDet = 0.0
        for i in 0..<n { logDet += 2 * log(l[i * n + i]) }
        // L⁻¹ y luego (L⁻¹)ᵀ L⁻¹
        var li = [Double](repeating: 0, count: 16)
        for i in 0..<n {
            li[i * n + i] = 1 / l[i * n + i]
            for j in 0..<i {
                var sum = 0.0
                for k in j..<i { sum -= l[i * n + k] * li[k * n + j] }
                li[i * n + j] = sum / l[i * n + i]
            }
        }
        var inverse = [Double](repeating: 0, count: 16)
        for i in 0..<n {
            for j in 0..<n {
                var sum = 0.0
                for k in max(i, j)..<n { sum += li[k * n + i] * li[k * n + j] }
                inverse[i * n + j] = sum
            }
        }
        return (inverse, logDet)
    }
}
