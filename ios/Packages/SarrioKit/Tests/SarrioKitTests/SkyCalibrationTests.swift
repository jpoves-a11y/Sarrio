import XCTest
@testable import SarrioKit

/// Una escena de prueba como las del Pirineo: cielo azul con degradado, roca tan clara como el cielo
/// (con sol, el brillo no los separa), nieve más clara aún bajo las cimas y, si se pide, árboles que
/// tapan parte del horizonte, el destello del sol y una nube. La cámara ve el horizonte real en
/// horizonte(acimut − giro) + desfase, que es lo que hay que encontrar.
struct SyntheticScene {
    var columns = 72
    var rows = 120
    var centerAzimuth = 40.0
    var centerElevation = 3.0
    /// Grados por celda
    var cell = 0.4
    /// Giro de la cámara sobre su eje (grados)
    var roll = 0.0
    var heading = 3.7
    var pitch = 0.6
    /// El horizonte de verdad (acimut verdadero → elevación)
    var visible: (Double) -> Double
    var trees = false
    var flare = false
    var cloud = false
    var seed: UInt32 = 7

    enum Kind { case sky, rock, snow, tree, flare, cloud }

    /// Dirección (acimut, elevación) de un punto de la imagen en celdas (x hacia la derecha, y hacia abajo).
    func direction(x: Double, y: Double) -> (azimuth: Double, elevation: Double) {
        let u = (x - Double(columns) / 2) * cell, v = (Double(rows) / 2 - y) * cell
        let r = roll * .pi / 180
        return (Sight.normalizedAzimuth(centerAzimuth + u * cos(r) + v * sin(r)), centerElevation + v * cos(r) - u * sin(r))
    }

    func kind(azimuth: Double, elevation: Double, x: Double, y: Double) -> Kind {
        let skyline = visible(azimuth - heading) + pitch
        if trees, x > Double(columns) * 0.15, x < Double(columns) * 0.28, elevation < skyline + 2.5 { return .tree }
        if elevation > skyline {
            if flare, abs((x - Double(columns) * 0.5) - (y - Double(rows) * 0.1) * 0.9) < 0.7, elevation > skyline + 0.8 { return .flare }
            if cloud, x > Double(columns) * 0.6, x < Double(columns) * 0.72, elevation < skyline + 3, elevation > skyline + 1.2 { return .cloud }
            return .sky
        }
        return elevation > skyline - 1.5 ? .snow : .rock
    }

    static func color(_ kind: Kind, elevation: Double) -> (y: Double, cb: Double, cr: Double, texture: Double) {
        switch kind {
        case .sky: return (175 - 2.2 * max(0, elevation), 166 + 0.15 * max(0, elevation), 88 + 0.05 * max(0, elevation), 1.2)
        case .rock: return (175, 122, 134, 24)
        case .snow: return (229, 128, 127, 18)
        case .tree: return (45, 133, 122, 28)
        case .flare: return (250, 128, 128, 2)
        case .cloud: return (215, 132, 126, 4)
        }
    }

    private static func noise(_ state: inout UInt32) -> Double {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Double(state >> 8 & 0xFFFF) / 65_535 - 0.5
    }

    /// La rejilla: cada celda, la media de 4×4 puntos (las del borde mezclan cielo y monte).
    func grid() -> SkyGrid {
        var state = seed
        let n = columns * rows
        var luma = [Float](repeating: 0, count: n), cb = luma, cr = luma, texture = luma, azimuth = luma, elevation = luma
        for r in 0..<rows {
            for c in 0..<columns {
                var ys: [Double] = [], sumCb = 0.0, sumCr = 0.0, base = 0.0
                for sy in 0..<4 {
                    for sx in 0..<4 {
                        let x = Double(c) + (Double(sx) + 0.5) / 4, y = Double(r) + (Double(sy) + 0.5) / 4
                        let d = direction(x: x, y: y)
                        let k = kind(azimuth: d.azimuth, elevation: d.elevation, x: x, y: y)
                        let col = Self.color(k, elevation: d.elevation)
                        ys.append(col.y + col.texture * 1.7 * Self.noise(&state))
                        sumCb += col.cb + 3 * Self.noise(&state)
                        sumCr += col.cr + 3 * Self.noise(&state)
                        base += col.texture
                    }
                }
                let mean = ys.reduce(0, +) / 16
                let spread = (ys.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 16).squareRoot()
                let i = r * columns + c
                let d = direction(x: Double(c) + 0.5, y: Double(r) + 0.5)
                luma[i] = Float(mean)
                cb[i] = Float(sumCb / 16)
                cr[i] = Float(sumCr / 16)
                texture[i] = Float(spread)
                azimuth[i] = Float(d.azimuth)
                elevation[i] = Float(d.elevation)
            }
        }
        return SkyGrid(columns: columns, rows: rows, luma: luma, cb: cb, cr: cr, texture: texture, azimuth: azimuth, elevation: elevation)
    }

    /// Franjas finas (`step` grados por muestra) de `band` grados a cada lado de donde la búsqueda
    /// pone el horizonte, como las que corta la app a resolución completa.
    func strips(grid: SkyGrid, profile: SkylineProfile, search: SkylineAligner.Search, band: Double = 1.5, step: Double = 0.04) -> [SkyStrip] {
        var state = seed &+ 99
        let crossings = SkylineAligner.crossings(grid: grid, profile: profile, heading: search.heading, pitch: search.pitch)
        var result: [SkyStrip] = []
        for c in stride(from: 0, to: columns, by: 1) {
            guard let crossing = crossings[c] else { continue }
            let x = Double(c) + 0.5
            let span = band / cell
            let top = crossing - span, bottom = crossing + span
            let count = Int((2 * band / step).rounded())
            var luma: [Float] = [], cb: [Float] = [], cr: [Float] = [], texture: [Float] = []
            for i in 0..<count {
                let y = top + (bottom - top) * (Double(i) + 0.5) / Double(count)
                let d = direction(x: x, y: y)
                let col = Self.color(kind(azimuth: d.azimuth, elevation: d.elevation, x: x, y: y), elevation: d.elevation)
                luma.append(Float(col.y + col.texture * 0.8 * Self.noise(&state)))
                cb.append(Float(col.cb + 2 * Self.noise(&state)))
                cr.append(Float(col.cr + 2 * Self.noise(&state)))
                texture.append(Float(col.texture * (0.8 + 0.4 * (Self.noise(&state) + 0.5))))
            }
            let start = direction(x: x, y: top), end = direction(x: x, y: bottom)
            result.append(SkyStrip(luma: luma, cb: cb, cr: cr, texture: texture, startAzimuth: start.azimuth,
                                   startElevation: start.elevation, endAzimuth: end.azimuth, endElevation: end.elevation))
        }
        return result
    }
}

/// Un horizonte de montaña con forma: lomas y cimas de pendientes distintas.
func mountainSkyline(_ az: Double) -> Double {
    let r = az * .pi / 180
    return 4 + 2.2 * sin(r * 7) + 1.1 * sin(r * 19 + 1) + 0.5 * sin(r * 43 + 2)
}

func profile(_ skyline: (Double) -> Double, distance: Double, bins: Int = 1440) -> SkylineProfile {
    SkylineProfile(elevation: (0..<bins).map { skyline(Double($0) * 360 / Double(bins)) }, distance: Array(repeating: distance, count: bins))
}

/// Lo que hace la app en cada detección: aprender el cielo, buscar, cortar franjas y afinar.
func calibrate(_ scene: SyntheticScene, profile: SkylineProfile, headings: ClosedRange<Double> = -8...8,
             pitches: ClosedRange<Double> = -3...3) -> (search: SkylineAligner.Search?, measurement: SkylineAligner.Measurement?) {
    let grid = scene.grid()
    guard let model = SkyClassifier.train(grid: grid, profile: profile, headings: headings, pitches: pitches) else { return (nil, nil) }
    let odds = SkyClassifier.classify(grid, with: model)
    guard let search = SkylineAligner.search(grid: grid, logOdds: odds, profile: profile, headings: headings, pitches: pitches) else {
        return (nil, nil)
    }
    let strips = scene.strips(grid: grid, profile: profile, search: search)
    let measurement = SkylineAligner.refine(strips: strips, model: model, profile: profile, start: search, headings: headings,
                                            pitches: pitches, sampleAngle: 0.04)
    return (search, measurement)
}

final class SkyClassifierTests: XCTestCase {
    func testSkyIsToldByColorNotBrightness() throws {
        // Roca con el mismo brillo que el cielo junto a la cresta y nieve más clara: el brillo no sirve
        let scene = SyntheticScene(visible: mountainSkyline)
        let p = profile(mountainSkyline, distance: 20_000)
        let grid = scene.grid()
        let model = try XCTUnwrap(SkyClassifier.train(grid: grid, profile: p, headings: -8...8, pitches: -3...3))
        let odds = SkyClassifier.classify(grid, with: model)
        var sky: [Float] = [], ground: [Float] = []
        for i in odds.indices {
            let az = Double(grid.azimuth[i]), el = Double(grid.elevation[i])
            let skyline = mountainSkyline(az - scene.heading) + scene.pitch
            if el > skyline + 0.6 { sky.append(odds[i]) } else if el < skyline - 0.6 { ground.append(odds[i]) }
        }
        let skyRight = sky.filter { $0 > 0 }.count, groundRight = ground.filter { $0 < 0 }.count
        XCTAssertGreaterThan(Double(skyRight) / Double(sky.count), 0.97)
        XCTAssertGreaterThan(Double(groundRight) / Double(ground.count), 0.97)
    }

    func testWithoutSureSkyThereIsNoModel() {
        // Apuntando al suelo: no hay celdas seguras de cielo
        var scene = SyntheticScene(visible: mountainSkyline)
        scene.centerElevation = -30
        XCTAssertNil(SkyClassifier.train(grid: scene.grid(), profile: profile(mountainSkyline, distance: 20_000),
                                         headings: -8...8, pitches: -3...3))
    }
}

final class SkylineAlignerTests: XCTestCase {
    func testFindsTheCompassErrorPrecisely() throws {
        let scene = SyntheticScene(visible: mountainSkyline)
        let result = calibrate(scene, profile: profile(mountainSkyline, distance: 20_000))
        let search = try XCTUnwrap(result.search)
        XCTAssertEqual(search.heading, 3.7, accuracy: 0.3)
        XCTAssertEqual(search.pitch, 0.6, accuracy: 0.3)
        let m = try XCTUnwrap(result.measurement)
        XCTAssertEqual(m.heading, 3.7, accuracy: 0.08)
        XCTAssertEqual(m.pitch, 0.6, accuracy: 0.08)
        XCTAssertTrue(m.headingObservable)
        XCTAssertLessThan(m.headingSigma, 0.2)
        XCTAssertGreaterThan(m.quality, 0.5)
    }

    func testTreesFlareAndCloudsDoNotFoolIt() throws {
        var scene = SyntheticScene(visible: mountainSkyline)
        scene.trees = true
        scene.flare = true
        scene.cloud = true
        scene.heading = -5.2
        scene.pitch = -1.1
        let m = try XCTUnwrap(calibrate(scene, profile: profile(mountainSkyline, distance: 20_000)).measurement)
        XCTAssertEqual(m.heading, -5.2, accuracy: 0.12)
        XCTAssertEqual(m.pitch, -1.1, accuracy: 0.12)
    }

    func testTiltedPhone() throws {
        var scene = SyntheticScene(visible: mountainSkyline)
        scene.roll = 9
        let m = try XCTUnwrap(calibrate(scene, profile: profile(mountainSkyline, distance: 20_000)).measurement)
        XCTAssertEqual(m.heading, 3.7, accuracy: 0.15)
        XCTAssertEqual(m.pitch, 0.6, accuracy: 0.15)
    }

    func testNearPeaksSmoothedByTheReliefStillGetClose() throws {
        // La montaña real tiene cimas afiladas; el relieve de 30 m, a 1,2 km, las redondea y rebaja
        let sharp: (Double) -> Double = { az in
            let r = az * .pi / 180
            return 8 + 4 * sin(r * 5) + 2.5 * max(0, 1 - abs(Sight.azimuthDifference(az, 42)) / 2.5)
        }
        let bins = 1440
        let raw = (0..<bins).map { sharp(Double($0) / 4) }
        var smoothed = [Double](repeating: 0, count: bins)
        for i in 0..<bins {
            var sum = 0.0
            for k in -6...6 { sum += raw[(i + k + bins) % bins] }
            smoothed[i] = sum / 13 - 0.3
        }
        let dem = SkylineProfile(elevation: smoothed, distance: Array(repeating: 1_200, count: bins))
        var scene = SyntheticScene(visible: sharp)
        scene.centerElevation = 8
        let m = try XCTUnwrap(calibrate(scene, profile: dem).measurement)
        XCTAssertEqual(m.heading, 3.7, accuracy: 0.5)
        XCTAssertEqual(m.pitch, 0.6, accuracy: 0.6)
    }

    func testFlatHorizonGivesThePitchButNotTheHeading() throws {
        let flat: (Double) -> Double = { _ in 1.5 }
        var scene = SyntheticScene(visible: flat)
        scene.centerElevation = 1
        let m = try XCTUnwrap(calibrate(scene, profile: profile(flat, distance: 30_000)).measurement)
        XCTAssertFalse(m.headingObservable)
        XCTAssertEqual(m.pitch, 0.6, accuracy: 0.1)
    }

    func testCrossingsFollowTheSkyline() {
        let scene = SyntheticScene(visible: mountainSkyline)
        let grid = scene.grid()
        let crossings = SkylineAligner.crossings(grid: grid, profile: profile(mountainSkyline, distance: 20_000), heading: 3.7, pitch: 0.6)
        XCTAssertEqual(crossings.count, scene.columns)
        // En la columna del centro, la fila donde la elevación es la del horizonte
        let c = scene.columns / 2
        let y = crossings[c] ?? -1
        let d = scene.direction(x: Double(c) + 0.5, y: y)
        XCTAssertEqual(d.elevation, mountainSkyline(d.azimuth - 3.7) + 0.6, accuracy: 0.05)
    }
}

final class CalibrationFilterTests: XCTestCase {
    private func m(_ h: Double, _ p: Double, sh: Double = 0.2, sp: Double = 0.1, q: Double = 0.9) -> SkylineAligner.Measurement {
        SkylineAligner.Measurement(heading: h, pitch: p, headingSigma: sh, pitchSigma: sp, quality: q)
    }

    func testConvergesAndLocks() {
        var filter = CalibrationFilter()
        XCTAssertEqual(filter.state(at: 0), .searching)
        let readings = [4.1, 3.6, 3.9, 3.7, 3.8, 3.5, 3.75, 3.65]
        for (i, h) in readings.enumerated() { filter.update(with: m(h, 0.5), at: Double(i) * 0.25) }
        XCTAssertEqual(filter.heading, 3.75, accuracy: 0.1)
        XCTAssertEqual(filter.pitch, 0.5, accuracy: 0.05)
        XCTAssertLessThan(filter.headingSigma, 0.12)
        XCTAssertEqual(filter.state(at: 2), .locked)
    }

    func testIgnoresAStrayMeasurementButFollowsARealChange() {
        var filter = CalibrationFilter()
        for i in 0..<6 { filter.update(with: m(2, 0), at: Double(i) * 0.25) }
        // Una suelta muy lejos: no
        XCTAssertFalse(filter.update(with: m(9, 0), at: 1.6))
        XCTAssertEqual(filter.heading, 2, accuracy: 0.05)
        // Tres seguidas que coinciden: algo ha cambiado
        filter.update(with: m(7, 0.2), at: 1.8)
        filter.update(with: m(7.1, 0.2), at: 2.0)
        XCTAssertTrue(filter.update(with: m(6.9, 0.2), at: 2.2))
        XCTAssertEqual(filter.heading, 7, accuracy: 0.2)
    }

    func testFlatHorizonOnlyMovesThePitch() {
        var filter = CalibrationFilter()
        for i in 0..<4 { filter.update(with: m(2, 0), at: Double(i) * 0.25) }
        for i in 4..<10 { filter.update(with: m(0, 1, sh: .infinity, sp: 0.1), at: Double(i) * 0.25) }
        XCTAssertEqual(filter.heading, 2, accuracy: 0.01)
        XCTAssertEqual(filter.pitch, 1, accuracy: 0.15)
    }

    func testBadMeasurementsAreUnclearButTheLockIsNotForgotten() {
        var filter = CalibrationFilter()
        XCTAssertFalse(filter.update(with: m(2, 0, q: 0.05), at: 0))
        filter.advance(to: 6)
        XCTAssertEqual(filter.state(at: 6), .unclear)
        filter.update(with: m(2, 0, sh: 0.1), at: 6.1)
        XCTAssertEqual(filter.state(at: 6.1), .locked)
        // Sin medidas sigue encajado un rato (ARKit sigue al móvil) y luego se desdibuja
        filter.advance(to: 16)
        XCTAssertEqual(filter.state(at: 16), .locked)
        filter.advance(to: 80)
        XCTAssertNotEqual(filter.state(at: 80), .locked)
        XCTAssertEqual(filter.heading, 2)
    }

    func testSearchesNearWhatItKnows() {
        var filter = CalibrationFilter()
        XCTAssertEqual(filter.searchRanges(limit: 12, pitchLimit: 3, wide: false).headings, -12...12)
        for i in 0..<6 { filter.update(with: m(4, 0.5, sh: 0.1), at: Double(i) * 0.25) }
        let near = filter.searchRanges(limit: 12, pitchLimit: 3, wide: false)
        XCTAssertEqual(near.headings.lowerBound, 3, accuracy: 0.01)
        XCTAssertEqual(near.headings.upperBound, 5, accuracy: 0.01)
        XCTAssertEqual(filter.searchRanges(limit: 12, pitchLimit: 3, wide: true).headings, -12...12)
    }
}

final class PeakImportanceTests: XCTestCase {
    private func sighted(_ name: String, ele: Double, distance: Double, isolation: Double, relief: Double = 0.5,
                         onSkyline: Bool = true) -> Panorama.SightedPeak {
        Panorama.SightedPeak(peak: Peak(id: Int64(name.hashValue), name: name, ele: ele, lat: 0, lon: 0), azimuth: 10, elevation: 2,
                             distance: distance, onSkyline: onSkyline, isolation: isolation, relief: relief)
    }

    func testMainSummitBeforeItsForesummit() {
        let algas = sighted("Pico Algas", ele: 3036, distance: 9_600, isolation: 2_500)
        let north = sighted("Algas N", ele: 3032, distance: 9_700, isolation: 150)
        XCTAssertGreaterThan(PeakImportance.score(algas), PeakImportance.score(north))
    }

    func testANearPeakThatDominatesTheViewBeatsAFarHigherOne() {
        let near = sighted("Peña O Campanal", ele: 2392, distance: 1_200, isolation: 900, relief: 7)
        let far = sighted("Lejano", ele: 2900, distance: 22_000, isolation: 4_000, relief: 0.6)
        XCTAssertGreaterThan(PeakImportance.score(near), PeakImportance.score(far))
        // Y los tuyos suben
        XCTAssertGreaterThan(PeakImportance.score(far, climbed: true), PeakImportance.score(far))
    }

    func testAltitudeReading() {
        XCTAssertEqual(AltitudeReading.best(summit: 2409, gps: 2380, gpsVerticalAccuracy: 5, terrain: 2370), 2409)
        XCTAssertEqual(AltitudeReading.best(summit: nil, gps: 1552, gpsVerticalAccuracy: 8, terrain: 1540), 1552)
        XCTAssertEqual(AltitudeReading.best(summit: nil, gps: 1580, gpsVerticalAccuracy: 40, terrain: 1540), 1540)
        XCTAssertEqual(AltitudeReading.best(summit: nil, gps: 1580, gpsVerticalAccuracy: 40, terrain: nil), 1580)
        XCTAssertNil(AltitudeReading.best(summit: nil, gps: 1580, gpsVerticalAccuracy: -1, terrain: nil))
    }
}
