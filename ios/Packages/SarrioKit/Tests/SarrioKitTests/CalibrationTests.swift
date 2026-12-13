import XCTest
@testable import SarrioKit

final class SkylineDetectorTests: XCTestCase {
    /// Cielo claro arriba de una línea de montañas, montaña más oscura abajo, con algo de ruido.
    private func image(columns: Int, rows: Int, skyline: (Int) -> Int, sky: Int = 205, ground: Int = 70, noise: Int = 14) -> [UInt8] {
        var state: UInt32 = 12_345
        func random() -> Int {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Int(state >> 24) % (2 * noise + 1) - noise
        }
        var luma = [UInt8](repeating: 0, count: columns * rows)
        for r in 0..<rows {
            for c in 0..<columns {
                let base = r < skyline(c) ? sky : ground
                luma[r * columns + c] = UInt8(max(0, min(255, base + random())))
            }
        }
        return luma
    }

    func testFindsTheMountainLine() throws {
        let columns = 96, rows = 160
        let truth = { (c: Int) in 70 + Int(18 * sin(Double(c) / 9)) + (c > 40 && c < 52 ? -(6 - abs(c - 46)) * 3 : 0) }
        let result = try XCTUnwrap(SkylineDetector.detect(luma: image(columns: columns, rows: rows, skyline: truth), columns: columns, rows: rows))
        let good = (0..<columns).filter { abs(result.rows[$0] - Double(truth($0))) <= 2 }.count
        XCTAssertGreaterThanOrEqual(good, columns * 9 / 10)
        XCTAssertGreaterThan(result.confidence, 0.5)
    }

    func testSearchesOnlyNearTheExpectedLine() throws {
        let columns = 64, rows = 120
        // Dos cortes: uno arriba (nubes) y el de verdad abajo; el previsto dice que es el de abajo
        var luma = image(columns: columns, rows: rows, skyline: { _ in 80 })
        for r in 0..<20 { for c in 0..<columns { luma[r * columns + c] = 255 } }
        let prior: [Double?] = Array(repeating: 78, count: columns)
        let result = try XCTUnwrap(SkylineDetector.detect(luma: luma, columns: columns, rows: rows, prior: prior, band: 12))
        XCTAssertTrue(result.rows.allSatisfy { abs($0 - 80) <= 2 })
    }

    func testFogGivesLowConfidence() throws {
        let columns = 64, rows = 120
        let flat = image(columns: columns, rows: rows, skyline: { _ in 60 }, sky: 140, ground: 140, noise: 6)
        let result = try XCTUnwrap(SkylineDetector.detect(luma: flat, columns: columns, rows: rows))
        XCTAssertLessThan(result.confidence, 0.2)
        XCTAssertNil(SkylineDetector.detect(luma: [1, 2, 3], columns: 64, rows: 120))
    }
}

final class SkylineMatcherTests: XCTestCase {
    private func skyline(_ az: Double) -> Double {
        let r = az * .pi / 180
        return 2 + 1.5 * sin(r * 6) + 0.8 * sin(r * 17 + 1) + 0.4 * sin(r * 41)
    }

    func testRecoversTheCompassErrorAndPitch() throws {
        var noise: UInt32 = 7
        let observed = stride(from: 30.0, through: 70.0, by: 0.5).map { az -> (azimuth: Double, elevation: Double) in
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let jitter = (Double(noise >> 16 & 0xFF) / 255 - 0.5) * 0.2
            return (az, skyline(az - 7.3) + 0.6 + jitter)
        }
        let fit = try XCTUnwrap(SkylineMatcher.fit(observed: observed, skyline: skyline))
        XCTAssertEqual(fit.heading, 7.3, accuracy: 0.15)
        XCTAssertEqual(fit.pitch, 0.6, accuracy: 0.1)
        XCTAssertTrue(fit.confident)
    }

    func testIgnoresSomeBadPointsButNotAFlatHorizon() throws {
        var observed = stride(from: 100.0, through: 140.0, by: 0.5).map { (azimuth: $0, elevation: skyline($0 + 4)) }
        for i in stride(from: 0, to: observed.count, by: 9) { observed[i].elevation += 3 } // nubes
        let fit = try XCTUnwrap(SkylineMatcher.fit(observed: observed, skyline: skyline))
        XCTAssertEqual(fit.heading, -4, accuracy: 0.15)
        XCTAssertTrue(fit.confident)

        let flat = stride(from: 0.0, through: 40.0, by: 0.5).map { (azimuth: $0, elevation: 1.0) }
        let unclear = try XCTUnwrap(SkylineMatcher.fit(observed: flat, skyline: { _ in 1 }))
        XCTAssertFalse(unclear.confident)
        XCTAssertNil(SkylineMatcher.fit(observed: Array(flat.prefix(5)), skyline: { _ in 1 }))
    }

    func testSearchesOnlyWithinTheCompassError() throws {
        let observed = stride(from: 30.0, through: 70.0, by: 0.5).map { (azimuth: $0, elevation: skyline($0 - 12)) }
        let wide = try XCTUnwrap(SkylineMatcher.fit(observed: observed, skyline: skyline))
        XCTAssertEqual(wide.heading, 12, accuracy: 0.15)
        // Con la brújula a ±6° no se va más allá (ni al afinar), y no da el encaje por bueno
        let capped = try XCTUnwrap(SkylineMatcher.fit(observed: observed, skyline: skyline, headingRange: -6...6, pitchRange: -3...3))
        XCTAssertLessThanOrEqual(abs(capped.heading), 6)
        XCTAssertLessThanOrEqual(abs(capped.pitch), 3)
        XCTAssertFalse(capped.confident)
    }

    func testTheCapIsTheCompassAccuracy() {
        XCTAssertEqual(SkylineMatcher.headingTolerance(compassAccuracy: nil), 15)
        XCTAssertEqual(SkylineMatcher.headingTolerance(compassAccuracy: -1), 15)
        XCTAssertEqual(SkylineMatcher.headingTolerance(compassAccuracy: 2), 5)
        XCTAssertEqual(SkylineMatcher.headingTolerance(compassAccuracy: 11.5), 11.5)
        XCTAssertEqual(SkylineMatcher.headingTolerance(compassAccuracy: 45), 20)
    }
}

final class LabelLayoutTests: XCTestCase {
    func testLabelsDoNotOverlapAndTheMostImportantGoFirst() {
        let candidates = [
            LabelLayout.Candidate(id: 1, x: 200, y: 400, width: 100, height: 34, priority: 10),
            LabelLayout.Candidate(id: 2, x: 210, y: 405, width: 100, height: 34, priority: 50),
            LabelLayout.Candidate(id: 3, x: 900, y: 400, width: 100, height: 34, priority: 99), // fuera de la pantalla
        ]
        let placed = LabelLayout.place(candidates, width: 390, height: 800)
        XCTAssertEqual(placed.map(\.id), [2, 1])
        let first = placed[0], second = placed[1]
        XCTAssertEqual(first.y, 405 - 22 - 17, accuracy: 0.001)
        // La segunda sube un escalón para no pisar a la primera
        XCTAssertLessThan(second.y, first.y - 34)
        XCTAssertEqual(second.anchorX, 200)
    }

    func testKeepsTheStepItHadIfItStillFits() {
        let alone = LabelLayout.Candidate(id: 7, x: 200, y: 500, width: 100, height: 34, priority: 1, preferredStep: 2)
        let placed = LabelLayout.place([alone], width: 390, height: 800)
        XCTAssertEqual(placed.first?.step, 2)
        // 500 − 22 (separación) − 2 escalones de 40 − media etiqueta (17)
        let expected: Double = 381
        XCTAssertEqual(placed.first?.y ?? 0, expected, accuracy: 0.001)
        // Si su escalón no cabe (choca), busca otro
        let blocker = LabelLayout.Candidate(id: 8, x: 200, y: 420, width: 100, height: 34, priority: 9)
        let moved = LabelLayout.place([blocker, alone], width: 390, height: 800)
        XCTAssertNotEqual(moved.first { $0.id == 7 }?.step, 2)
    }

    func testLimitAndScreenEdges() {
        let many = (0..<30).map { LabelLayout.Candidate(id: Int64($0), x: Double($0) * 13, y: 600, width: 60, height: 30, priority: Double($0)) }
        XCTAssertLessThanOrEqual(LabelLayout.place(many, width: 390, height: 800, limit: 5).count, 5)
        // Pegada al borde: la etiqueta entra entera
        let edge = LabelLayout.place([LabelLayout.Candidate(id: 1, x: 2, y: 300, width: 100, height: 30, priority: 1)], width: 390, height: 800)
        XCTAssertEqual(edge.first?.x ?? 0, 54, accuracy: 0.001)
    }
}
