import XCTest
@testable import SarrioKit

/// Mismos casos y valores que `web/test/orbit.test.ts`.
final class PivotOrbitTests: XCTestCase {
    private let cases: [(PivotOrbit.Camera, Double, Double)] = [
        (.init(offset: SIMD3(0, -1000, 1000), bearing: 0, pitch: 45), 30, 10),
        (.init(offset: SIMD3(350, -820, 640), bearing: 12, pitch: 52), -75, -20),
        (.init(offset: SIMD3(-1200, 300, 2500), bearing: 260, pitch: 30), 140, 25),
        (.init(offset: SIMD3(80, 40, 900), bearing: 95, pitch: 5), 10, 40),
        (.init(offset: SIMD3(-60, -2400, 410), bearing: 333, pitch: 78), -200, -60),
    ]

    private func length(_ v: SIMD3<Double>) -> Double { (v * v).sum().squareRoot() }

    func testThePivotStaysPutAndTheDistanceIsKept() {
        for (camera, db, dp) in cases {
            let before = PivotOrbit.pivotInView(camera)
            let after = PivotOrbit.orbit(camera, deltaBearing: db, deltaPitch: dp)
            let seen = PivotOrbit.pivotInView(after)
            for i in 0 ..< 3 { XCTAssertEqual(seen[i], before[i], accuracy: 1e-6) }
            XCTAssertEqual(length(after.offset), length(camera.offset), accuracy: 1e-6)
        }
    }

    func testExactCases() {
        let start = PivotOrbit.Camera(offset: SIMD3(0, -1000, 1000), bearing: 0, pitch: 45)
        // +90° de rumbo: 1 km al oeste, mirando al este
        let turned = PivotOrbit.orbit(start, deltaBearing: 90, deltaPitch: 0)
        XCTAssertEqual(turned.offset.x, -1000, accuracy: 1e-6)
        XCTAssertEqual(turned.offset.y, 0, accuracy: 1e-6)
        XCTAssertEqual(turned.offset.z, 1000, accuracy: 1e-6)
        XCTAssertEqual(turned.bearing, 90, accuracy: 1e-9)
        // +15° de inclinación: 1.224,7 m en horizontal y 707,1 m de altura
        let tilted = PivotOrbit.orbit(start, deltaBearing: 0, deltaPitch: 15)
        XCTAssertEqual(tilted.offset.x, 0, accuracy: 1e-6)
        XCTAssertEqual(tilted.offset.y, -1224.7449, accuracy: 1e-3)
        XCTAssertEqual(tilted.offset.z, 707.1068, accuracy: 1e-3)
        XCTAssertEqual(tilted.pitch, 60, accuracy: 1e-9)
        // Una vuelta entera la deja igual
        let round = PivotOrbit.orbit(start, deltaBearing: 360, deltaPitch: 0)
        for i in 0 ..< 3 { XCTAssertEqual(round.offset[i], start.offset[i], accuracy: 1e-6) }
        XCTAssertEqual(round.bearing, 0, accuracy: 1e-9)
    }

    func testPitchStaysBetweenZeroAnd85() {
        let start = PivotOrbit.Camera(offset: SIMD3(0, -1000, 1000), bearing: 0, pitch: 45)
        let top = PivotOrbit.orbit(start, deltaBearing: 0, deltaPitch: 70)
        XCTAssertEqual(top.pitch, 85, accuracy: 1e-9)
        let seen = PivotOrbit.pivotInView(top), before = PivotOrbit.pivotInView(start)
        for i in 0 ..< 3 { XCTAssertEqual(seen[i], before[i], accuracy: 1e-6) }
        XCTAssertEqual(PivotOrbit.orbit(start, deltaBearing: 0, deltaPitch: -90).pitch, 0, accuracy: 1e-9)
    }

    func testLocalOffsetsRoundTrip() {
        let pivot = GeoPoint(lat: 42.6311, lon: 0.6569)
        let camera = GeoPoint(lat: 42.62, lon: 0.64)
        let offset = PivotOrbit.offset(camera: camera, cameraAltitude: 5200, pivot: pivot, pivotAltitude: 3404)
        let back = PivotOrbit.location(offset: offset, pivot: pivot, pivotAltitude: 3404)
        XCTAssertEqual(back.point.lat, camera.lat, accuracy: 1e-9)
        XCTAssertEqual(back.point.lon, camera.lon, accuracy: 1e-9)
        XCTAssertEqual(back.altitude, 5200, accuracy: 1e-9)
        XCTAssertLessThan(offset.x, 0) // al oeste
        XCTAssertLessThan(offset.y, 0) // al sur
    }
}
