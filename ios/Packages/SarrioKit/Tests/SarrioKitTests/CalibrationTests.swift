import XCTest
@testable import SarrioKit

final class SkylineMatcherTests: XCTestCase {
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

    func testOneNamePerZoneAndZoomRevealsTheSmallOnes() {
        // Pico Algas y su antecima, casi en el mismo sitio: solo el más importante
        let main = LabelLayout.Candidate(id: 1, x: 200, y: 500, width: 90, height: 34, priority: 9)
        let fore = LabelLayout.Candidate(id: 2, x: 225, y: 505, width: 70, height: 34, priority: 5)
        let one = LabelLayout.place([fore, main], width: 390, height: 800, maxSteps: 2, separation: 56, separationHeight: 80)
        XCTAssertEqual(one.map(\.id), [1])
        // Con zoom 4× las cimas se separan: salen los dos
        let zoomed = LabelLayout.Candidate(id: 2, x: 300, y: 520, width: 70, height: 34, priority: 5)
        let both = LabelLayout.place([zoomed, main], width: 390, height: 800, maxSteps: 2, separation: 56, separationHeight: 80)
        XCTAssertEqual(Set(both.map(\.id)), [1, 2])
        // Uno muy por debajo (otra altura en la pantalla) no se tapa
        let below = LabelLayout.Candidate(id: 3, x: 210, y: 650, width: 70, height: 34, priority: 4)
        XCTAssertTrue(LabelLayout.place([main, below], width: 390, height: 800, maxSteps: 2, separation: 56, separationHeight: 80)
            .contains { $0.id == 3 })
    }
}
