import XCTest
@testable import SarrioKit

final class GlobeFramingTests: XCTestCase {
    func testCentroidOfPyreneanSummits() throws {
        let aneto = GeoPoint(lat: 42.6311, lon: 0.6569)
        let posets = GeoPoint(lat: 42.6547, lon: 0.4344)
        let monteperdido = GeoPoint(lat: 42.6751, lon: 0.0334)
        let c = try XCTUnwrap(GlobeFraming.centroid([aneto, posets, monteperdido]))
        XCTAssertEqual(c.lat, 42.654, accuracy: 0.01)
        XCTAssertEqual(c.lon, 0.375, accuracy: 0.01)
    }

    func testCentroidAcrossTheAntimeridian() throws {
        let c = try XCTUnwrap(GlobeFraming.centroid([GeoPoint(lat: -17, lon: 179), GeoPoint(lat: -17, lon: -179)]))
        XCTAssertEqual(c.lat, -17, accuracy: 0.01)
        XCTAssertEqual(abs(c.lon), 180, accuracy: 0.01)
    }

    func testCentroidEdgeCases() {
        XCTAssertNil(GlobeFraming.centroid([]))
        // Antípodas: se anulan
        XCTAssertNil(GlobeFraming.centroid([GeoPoint(lat: 0, lon: 0), GeoPoint(lat: 0, lon: 180)]))
        let pole = GlobeFraming.centroid([GeoPoint(lat: 90, lon: 0)])
        XCTAssertEqual(pole?.lat ?? 0, 90, accuracy: 0.001)
    }

    func testSingleZone() {
        let anetoMassif = [GeoPoint(lat: 42.6311, lon: 0.6569), GeoPoint(lat: 42.6470, lon: 0.6420), GeoPoint(lat: 42.6290, lon: 0.6700)]
        XCTAssertTrue(GlobeFraming.isSingleZone(anetoMassif))
        XCTAssertTrue(GlobeFraming.isSingleZone([GeoPoint(lat: 45.8326, lon: 6.8652)]))
        XCTAssertTrue(GlobeFraming.isSingleZone([]))
        // Pirineos y Alpes: varias zonas
        XCTAssertFalse(GlobeFraming.isSingleZone(anetoMassif + [GeoPoint(lat: 45.8326, lon: 6.8652)]))
    }

    func testSpinStartsSmoothlyAndKeepsTheRate() {
        XCTAssertEqual(GlobeFraming.turned(elapsed: 0), 0)
        XCTAssertEqual(GlobeFraming.turned(elapsed: -1), 0)
        // A los 3 s ya va a 3 °/s, sin salto
        XCTAssertEqual(GlobeFraming.turned(elapsed: 3), 4.5, accuracy: 1e-9)
        XCTAssertEqual(GlobeFraming.turned(elapsed: 2.999), 3 * 2.999 * 2.999 / 6, accuracy: 1e-9)
        XCTAssertEqual(GlobeFraming.turned(elapsed: 13) - GlobeFraming.turned(elapsed: 12), 3, accuracy: 1e-9)
        // Una vuelta cada 2 minutos
        XCTAssertEqual(GlobeFraming.turned(elapsed: 121.5), 360, accuracy: 1e-9)
    }

    func testLongitudeGoesWestAndWraps() {
        XCTAssertLessThan(GlobeFraming.spinLongitude(start: 10, elapsed: 5), 10)
        // Desde -179 hacia el oeste: salta a +180 por el otro lado
        let wrapped = GlobeFraming.spinLongitude(start: -179, elapsed: 3)
        XCTAssertEqual(wrapped, 176.5, accuracy: 1e-9)
        XCTAssertEqual(GlobeFraming.normalized(180), -180)
        XCTAssertEqual(GlobeFraming.normalized(-540), -180)
        XCTAssertEqual(GlobeFraming.normalized(725), 5, accuracy: 1e-9)
    }
}
