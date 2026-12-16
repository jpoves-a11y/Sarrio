import XCTest
@testable import SarrioKit

final class SlopeGradientTests: XCTestCase {
    func testClassThresholds() {
        XCTAssertEqual(SlopeClass(grade: 0), .flat)
        XCTAssertEqual(SlopeClass(grade: 4.99), .flat)
        XCTAssertEqual(SlopeClass(grade: 5), .easy)
        XCTAssertEqual(SlopeClass(grade: 9.99), .easy)
        XCTAssertEqual(SlopeClass(grade: 10), .moderate)
        XCTAssertEqual(SlopeClass(grade: -12), .moderate)
        XCTAssertEqual(SlopeClass(grade: 20), .hard)
        XCTAssertEqual(SlopeClass(grade: 30), .veryHard)
        XCTAssertEqual(SlopeClass(grade: -45), .veryHard)
        XCTAssertTrue(SlopeClass.flat < SlopeClass.veryHard)
    }

    func testFlatRouteIsFlatEverywhere() {
        let distances = stride(from: 0.0, through: 1000, by: 100).map { $0 }
        let stops = SlopeGradient.stops(distances: distances, elevations: distances.map { _ in 1000 }, samples: 20)
        XCTAssertEqual(stops.count, 21)
        XCTAssertEqual(stops.first?.progress, 0)
        XCTAssertEqual(stops.last?.progress, 1)
        XCTAssertTrue(zip(stops, stops.dropFirst()).allSatisfy { $0.progress < $1.progress })
        XCTAssertTrue(stops.allSatisfy { $0.grade == 0 && $0.slopeClass == .flat })
    }

    func testSteadyClimbAndDescent() {
        let distances = stride(from: 0.0, through: 1000, by: 10).map { $0 }
        let up = SlopeGradient.stops(distances: distances, elevations: distances.map { 2000 + $0 * 0.25 }, samples: 10)
        XCTAssertTrue(up.allSatisfy { abs($0.grade - 25) < 0.001 && $0.slopeClass == .hard })
        let down = SlopeGradient.stops(distances: distances, elevations: distances.map { 2000 - $0 * 0.12 }, samples: 10)
        XCTAssertTrue(down.allSatisfy { abs($0.grade + 12) < 0.001 && $0.slopeClass == .moderate })
    }

    func testClimbThenFlatChangesColourAlongTheLine() {
        // 500 m al 35 % y 500 m llanos
        let distances = stride(from: 0.0, through: 1000, by: 10).map { $0 }
        let elevations: [Double?] = distances.map { $0 <= 500 ? $0 * 0.35 : 175 }
        let stops = SlopeGradient.stops(distances: distances, elevations: elevations, samples: 20)
        XCTAssertEqual(stops[2].slopeClass, .veryHard)
        XCTAssertEqual(stops[18].slopeClass, .flat)
    }

    func testMissingElevationsAreInterpolatedOrEmpty() {
        XCTAssertEqual(SlopeGradient.stops(distances: [0, 100, 200], elevations: [nil, nil, nil]), [])
        XCTAssertEqual(SlopeGradient.stops(distances: [0, 100, 200], elevations: [nil, 1500, nil]), [])
        let gaps = SlopeGradient.stops(distances: [0, 100, 200, 300], elevations: [1000, nil, nil, 1030], samples: 3)
        XCTAssertTrue(gaps.allSatisfy { abs($0.grade - 10) < 0.001 })
    }

    func testTrackAndPlanShortcuts() throws {
        // 2 km hacia el norte subiendo un 15 %
        let track = (0...200).map { i in
            TrackPoint(latitude: 42.60 + Double(i) * 10 / 111_195, longitude: 0.65, elevation: 1500 + Double(i) * 10 * 0.15)
        }
        let fromTrack = SlopeGradient.stops(track: track, samples: 20)
        XCTAssertEqual(fromTrack.count, 21)
        XCTAssertTrue(fromTrack.allSatisfy { $0.slopeClass == .moderate })

        let plan = try XCTUnwrap(ReplayPlan(track: track))
        let fromPlan = plan.slopeStops(samples: 20)
        XCTAssertEqual(fromPlan.count, 21)
        XCTAssertEqual(fromPlan[10].slopeClass, .moderate)
    }
}

final class SurroundingPeaksTests: XCTestCase {
    /// Ruta de norte a sur junto al Aneto.
    private let route = (0...60).map { GeoPoint(lat: 42.60 + Double($0) * 0.001, lon: 0.6569) }
    private let aneto = GeoPoint(lat: 42.6311, lon: 0.6569)

    private func peak(_ id: Int64, _ name: String, _ ele: Double?, _ lat: Double, _ lon: Double) -> Peak {
        Peak(id: id, name: name, ele: ele, lat: lat, lon: lon)
    }

    func testPicksVisiblePeaksWithoutRepeatingOrCrowding() {
        let candidates = [
            peak(1, "Aneto", 3404, 42.6311, 0.6569),             // cumbre de la salida
            peak(2, "Pico Coronas", 3293, 42.6320, 0.6570),      // a 100 m de la cumbre
            peak(3, "Maladeta", 3308, 42.6460, 0.6400),          // a ~1,4 km
            peak(4, "Pico Maldito", 3350, 42.6470, 0.6420),      // a ~200 m de la Maladeta y más alto
            peak(5, "Tempestades", 3290, 42.6290, 0.6700),       // a ~1 km al este
            peak(6, "Sin altitud", nil, 42.6200, 0.6600),
            peak(7, "Lejano", 3000, 42.7000, 0.7500),            // a más de 10 km
            peak(8, "  ", 3100, 42.6100, 0.6600),                // sin nombre
        ]
        let chosen = SurroundingPeaks.select(from: candidates, near: route, excluding: [aneto])
        XCTAssertEqual(chosen.map(\.name), ["Pico Maldito", "Tempestades"])
    }

    func testCloserLowerPeakBeatsHigherOneOnTheHorizon() {
        let candidates = [
            peak(1, "Lejos", 2600, 42.63, 0.6569 + 2000 / (111_320 * cos(42.63 * .pi / 180))), // a 2 km
            peak(2, "Cerca", 2500, 42.63, 0.6569 + 100 / (111_320 * cos(42.63 * .pi / 180))),  // a 100 m
        ]
        XCTAssertEqual(SurroundingPeaks.select(from: candidates, near: route, limit: 1).map(\.name), ["Cerca"])
    }

    func testRespectsLimitAndSortsByAltitude() {
        let east = 500 / (111_320 * cos(42.63 * .pi / 180))
        let candidates = (0..<30).map { i in
            peak(Int64(i), "Pico \(i)", 2000 + Double(i) * 10, 42.60 + Double(i) * 0.009, 0.6569 + east)
        }
        let chosen = SurroundingPeaks.select(from: candidates, near: route, limit: 5)
        XCTAssertEqual(chosen.count, 5)
        XCTAssertEqual(chosen.compactMap(\.ele), chosen.compactMap(\.ele).sorted(by: >))
    }

    func testAroundASinglePeak() {
        let candidates = [peak(1, "Aneto", 3404, 42.6311, 0.6569), peak(2, "Tempestades", 3290, 42.6290, 0.6700)]
        let chosen = SurroundingPeaks.select(from: candidates, near: [aneto], excluding: [aneto])
        XCTAssertEqual(chosen.map(\.name), ["Tempestades"])
        XCTAssertEqual(SurroundingPeaks.select(from: candidates, near: []), [])
    }
}
