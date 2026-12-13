import XCTest
@testable import SarrioKit

final class ElevationModelTests: XCTestCase {
    func testWebMercatorRoundTrip() {
        let p = WebMercator.tilePosition(lat: 42.6311, lon: 0.6569, zoom: 12)
        XCTAssertEqual(Int(p.x), 2055)
        let back = WebMercator.coordinate(x: p.x, y: p.y, zoom: 12)
        XCTAssertEqual(back.lat, 42.6311, accuracy: 1e-9)
        XCTAssertEqual(back.lon, 0.6569, accuracy: 1e-9)
        let tiles = WebMercator.tiles(around: 42.6311, lon: 0.6569, radius: 12_000, zoom: 12)
        XCTAssertTrue(tiles.contains { $0.x == Int(p.x) && $0.y == Int(p.y) })
        XCTAssertGreaterThanOrEqual(tiles.count, 9)
    }

    func testTerrariumDecoding() throws {
        let tile = try XCTUnwrap(ElevationTile.terrarium(zoom: 0, x: 0, y: 0, size: 2, rgb: [141, 76, 0, 128, 0, 0, 127, 255, 128, 0, 0, 0]))
        XCTAssertEqual(tile.heights[0], 3404)
        XCTAssertEqual(tile.heights[1], 0)
        XCTAssertEqual(tile.heights[2], -0.5)
        XCTAssertEqual(tile.heights[3], -32768)
        XCTAssertNil(ElevationTile.terrarium(zoom: 0, x: 0, y: 0, size: 2, rgb: [1, 2, 3]))
    }

    func testMosaicReadsAcrossTilesAndKnowsItsLimits() throws {
        // Dos teselas de zoom 1 una al lado de otra (oeste a 100 m, este a 300 m), y nada al sur
        let west = ElevationTile(zoom: 1, x: 0, y: 0, size: 4, heights: Array(repeating: 100, count: 16))
        let east = ElevationTile(zoom: 1, x: 1, y: 0, size: 4, heights: Array(repeating: 300, count: 16))
        let mosaic = try XCTUnwrap(ElevationMosaic(tiles: [west, east]))
        XCTAssertEqual(mosaic.elevation(lat: 40, lon: -90) ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(mosaic.elevation(lat: 40, lon: 90) ?? 0, 300, accuracy: 0.001)
        // Justo en la costura, la media de las dos
        XCTAssertEqual(mosaic.elevation(lat: 40, lon: 0) ?? 0, 200, accuracy: 0.001)
        XCTAssertNil(mosaic.elevation(lat: -40, lon: 10))
        let model = ElevationModel(mosaics: [mosaic])
        XCTAssertEqual(model.elevation(lat: 40, lon: 90) ?? 0, 300, accuracy: 0.001)
        XCTAssertNil(ElevationModel.empty.elevation(lat: 40, lon: 90))
    }
}

final class SightTests: XCTestCase {
    func testCurvatureAndRefractionLowerDistantThings() {
        XCTAssertEqual(Sight.elevationAngle(height: 1000, distance: 50_000, eye: 1000), -0.1957, accuracy: 0.001)
        XCTAssertEqual(Sight.elevationAngle(height: 2000, distance: 1000, eye: 1000), 45, accuracy: 0.01)
    }

    func testBearingsAndCardinals() {
        XCTAssertEqual(Sight.bearing(fromLat: 42, fromLon: 0, toLat: 42.1, toLon: 0), 0, accuracy: 0.001)
        XCTAssertEqual(Sight.bearing(fromLat: 42, fromLon: 0, toLat: 42, toLon: 0.1), 90, accuracy: 0.05)
        XCTAssertEqual(Sight.bearing(fromLat: 42, fromLon: 0, toLat: 41.9, toLon: 0), 180, accuracy: 0.001)
        XCTAssertEqual(Sight.cardinal(44), "NE")
        XCTAssertEqual(Sight.cardinal(350), "N")
        XCTAssertEqual(Sight.cardinal(260), "O")
        XCTAssertEqual(Sight.normalizedAzimuth(-0.0000001), 359.9999999, accuracy: 1e-6)
        XCTAssertEqual(Sight.normalizedAzimuth(720), 0)
        XCTAssertEqual(Sight.azimuthDifference(350, 10), 20, accuracy: 1e-9)
        XCTAssertEqual(Sight.azimuthDifference(10, 350), -20, accuracy: 1e-9)
    }
}

final class PanoramaBuilderTests: XCTestCase {
    private let observer = Panorama.Observer(lat: 42.0, lon: 0.0, elevation: 1001.7)
    private static let km = 1 / 111.195
    // A a 10 km al norte (3000 m), B detrás de A a 20 km (2500 m), C a 10 km al este (2200 m)
    private let a = Peak(id: 1, name: "A", ele: 3000, lat: 42 + 10 * km, lon: 0)
    private let b = Peak(id: 2, name: "B", ele: 2500, lat: 42 + 20 * km, lon: 0)
    private let c = Peak(id: 3, name: "C", ele: 2200, lat: 42, lon: 10 / (111.195 * cos(42 * Double.pi / 180)))

    /// Llanura a 1000 m con un cono por pico (3 km de radio).
    private func terrain() -> ElevationModel {
        let cones = [a, b, c]
        let tiles = WebMercator.tiles(around: 42, lon: 0, radius: 32_000, zoom: 10).map { key -> ElevationTile in
            let size = 128
            var heights = [Float](repeating: 0, count: size * size)
            for row in 0..<size {
                for col in 0..<size {
                    let p = WebMercator.coordinate(x: Double(key.x) + (Double(col) + 0.5) / Double(size),
                                                   y: Double(key.y) + (Double(row) + 0.5) / Double(size), zoom: 10)
                    var h = 1000.0
                    for cone in cones {
                        let d = Geo.distance(p.lat, p.lon, cone.lat, cone.lon)
                        h = max(h, 1000 + (cone.ele! - 1000) * max(0, 1 - d / 3000))
                    }
                    heights[row * size + col] = Float(h)
                }
            }
            return ElevationTile(zoom: 10, x: key.x, y: key.y, size: size, heights: heights)
        }
        return ElevationModel(mosaics: [ElevationMosaic(tiles: tiles)!])
    }

    private var options: PanoramaBuilder.Options {
        var o = PanoramaBuilder.Options()
        o.radius = 30_000
        o.azimuthSteps = 360
        return o
    }

    func testHiddenPeaksAreLeftOutAndTheSkylineFollowsTheMountains() {
        let panorama = PanoramaBuilder.build(observer: observer, model: terrain(), peaks: [a, b, c], options: options)
        XCTAssertTrue(panorama.hasTerrain)
        let names = Set(panorama.peaks.map(\.peak.name))
        XCTAssertEqual(names, ["A", "C"])
        let sightedA = panorama.peaks.first { $0.peak.name == "A" }!
        XCTAssertEqual(sightedA.azimuth, 0, accuracy: 0.01)
        XCTAssertEqual(sightedA.elevation, 11.26, accuracy: 0.05)
        XCTAssertEqual(sightedA.distance, 10_000, accuracy: 20)
        // El horizonte al norte es la ladera de A (algo más baja: el relieve suaviza la cima)
        XCTAssertEqual(panorama.skylineAngle(at: 0), 10.7, accuracy: 1.0)
        XCTAssertEqual(panorama.skylineDistance[0], 10_000, accuracy: 1_500)
        // Al oeste no hay nada: el horizonte cae un poco por la curvatura
        XCTAssertLessThan(panorama.skylineAngle(at: 270), 0)
        // La silueta de A es una cresta
        XCTAssertTrue(panorama.ridges.contains { ridge in
            ridge.contains { abs(Sight.azimuthDifference($0.azimuth, 0)) < 1 && abs($0.distance - 10_000) < 2_000 }
        })
    }

    func testWithoutTerrainNearbyPeaksAllShow() {
        let panorama = PanoramaBuilder.build(observer: observer, model: .empty, peaks: [a, b, c], options: options)
        XCTAssertFalse(panorama.hasTerrain)
        XCTAssertEqual(Set(panorama.peaks.map(\.peak.name)), ["A", "B", "C"])
        XCTAssertTrue(panorama.ridges.isEmpty)
    }
}
