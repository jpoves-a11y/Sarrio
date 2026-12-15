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

    private typealias Cone = (lat: Double, lon: Double, height: Double, radius: Double)

    /// Llanura a 1000 m con un cono por monte.
    private func terrain(_ cones: [Cone], zoom: Int = 10, reach: Double = 32_000) -> ElevationModel {
        let tiles = WebMercator.tiles(around: 42, lon: 0, radius: reach, zoom: zoom).map { key -> ElevationTile in
            let size = 128
            var heights = [Float](repeating: 0, count: size * size)
            for row in 0..<size {
                for col in 0..<size {
                    let p = WebMercator.coordinate(x: Double(key.x) + (Double(col) + 0.5) / Double(size),
                                                   y: Double(key.y) + (Double(row) + 0.5) / Double(size), zoom: zoom)
                    var h = 1000.0
                    for cone in cones {
                        let d = Geo.distance(p.lat, p.lon, cone.lat, cone.lon)
                        h = max(h, 1000 + (cone.height - 1000) * max(0, 1 - d / cone.radius))
                    }
                    heights[row * size + col] = Float(h)
                }
            }
            return ElevationTile(zoom: zoom, x: key.x, y: key.y, size: size, heights: heights)
        }
        return ElevationModel(mosaics: [ElevationMosaic(tiles: tiles)!])
    }

    /// Un cono de 3 km de radio por pico.
    private func terrain() -> ElevationModel {
        terrain([a, b, c].map { (lat: $0.lat, lon: $0.lon, height: $0.ele!, radius: 3000) })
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
        // El horizonte es una línea entera de tramos rectos, del norte al norte: allí, la cima de A en punta
        let contour = panorama.skylineContour()
        XCTAssertEqual(contour.first?.azimuth, 0)
        XCTAssertEqual(contour.last?.azimuth, 360)
        XCTAssertLessThan(contour.count, 360)
        XCTAssertEqual(contour[0].distance, 10_000, accuracy: 1_500)
        XCTAssertEqual(contour[0].elevation, panorama.skyline[0], accuracy: 1e-9)
        // Delante de A y de C solo se recorta el borde de la llanura (a unos 5 km la curvatura esconde
        // el suelo y detrás asoman los montes); ninguna cresta repite el horizonte
        XCTAssertEqual(panorama.ridges.count, 2)
        for ridge in panorama.ridges {
            XCTAssertTrue(ridge.allSatisfy { abs($0.distance - 5_000) < 500 })
        }
        XCTAssertTrue(panorama.ridges.contains { Self.point(of: $0, at: 0) != nil })
        XCTAssertTrue(panorama.ridges.contains { Self.point(of: $0, at: 90) != nil })
    }

    /// Una línea de tramos rectos en un acimut (interpolada), o nil si no pasa por él.
    static func point(of line: [Panorama.RidgePoint], at azimuth: Double) -> Panorama.RidgePoint? {
        for (a, b) in zip(line, line.dropFirst()) {
            let span = Sight.azimuthDifference(a.azimuth, b.azimuth), offset = Sight.azimuthDifference(a.azimuth, azimuth)
            guard span > 0, offset >= 0, offset <= span else { continue }
            let f = offset / span
            return Panorama.RidgePoint(azimuth: azimuth, elevation: a.elevation + (b.elevation - a.elevation) * f,
                                       distance: a.distance + (b.distance - a.distance) * f)
        }
        return nil
    }

    func testTheSkylineIsOneLineWithItsCornersAndTheFrontRidgeDoesNotRepeatIt() {
        // Un monte alto y ancho a 20 km al norte y, delante, una loma más baja a 5 km
        let far: Cone = (lat: 42 + 20 * Self.km, lon: 0, height: 3000, radius: 6000)
        let near: Cone = (lat: 42 + 5 * Self.km, lon: 0, height: 1300, radius: 2000)
        let panorama = PanoramaBuilder.build(observer: observer, model: terrain([far, near]), peaks: [], options: options)

        // El horizonte: tramos rectos que no se apartan del calculado más que la tolerancia, en cada rayo
        let contour = panorama.skylineContour()
        XCTAssertLessThan(contour.count, 200)
        for j in 0..<panorama.skyline.count {
            let az = Double(j)
            guard let k = contour.firstIndex(where: { $0.azimuth >= az }) else { continue }
            let b = contour[k], a = contour[max(0, k - 1)]
            let f = b.azimuth > a.azimuth ? (az - a.azimuth) / (b.azimuth - a.azimuth) : 0
            XCTAssertEqual(a.elevation + (b.elevation - a.elevation) * f, panorama.skyline[j], accuracy: 0.06)
        }
        // Al norte, el horizonte es el monte lejano
        XCTAssertEqual(contour[0].distance, 20_000, accuracy: 2_500)

        // La loma de delante es una cresta, a su distancia, larga y por debajo del horizonte
        let front = panorama.ridges.first { Self.point(of: $0, at: 0) != nil }
        XCTAssertEqual(panorama.ridges.count, 1)
        let north = front.flatMap { Self.point(of: $0, at: 0) }
        XCTAssertEqual(north?.distance ?? 0, 5_000, accuracy: 600)
        XCTAssertGreaterThan(panorama.skylineAngle(at: 0) - (north?.elevation ?? 99), 1)
        if let front, let first = front.first, let last = front.last {
            XCTAssertGreaterThanOrEqual(Sight.azimuthDifference(first.azimuth, last.azimuth), 12)
        }
        // Ninguna cresta repite el horizonte
        for ridge in panorama.ridges {
            let gaps = ridge.map { panorama.skylineAngle(at: $0.azimuth) - $0.elevation }.sorted()
            XCTAssertGreaterThan(gaps[gaps.count / 2], 0.25)
        }
    }

    func testRidgesCrossTheNorthAndShortGapsWithoutBreaking() {
        // Una cresta de 350° a 10° (cruza el norte) a 8 km, sin silueta en 3° y 4°
        var silhouettes = [[PanoramaBuilder.Silhouette]](repeating: [], count: 360)
        for bin in Array(350..<360) + Array(0...10) where bin != 3 && bin != 4 {
            silhouettes[bin] = [.init(elevation: 2 + Double(bin % 7) * 0.05, distance: 8_000, depth: 4_000)]
        }
        // Y otra lejos de ella, en otra dirección
        for bin in 100...120 { silhouettes[bin] = [.init(elevation: 1, distance: 30_000, depth: 9_000)] }
        let chains = PanoramaBuilder.link(silhouettes, steps: 360)
        XCTAssertEqual(chains.count, 2)
        let crossing = chains.first { $0.points.first?.distance == 8_000 }
        XCTAssertEqual(crossing?.points.count, 19)
        XCTAssertEqual(crossing?.bins.first.map { $0 % 360 }, 350)
        XCTAssertEqual(crossing?.bins.last.map { $0 % 360 }, 10)
    }

    func testOrganizedRidgesAreLongSeparatedAndNotPiledUp() {
        let skyline = [Double](repeating: 5, count: 360)
        func chain(_ bins: ClosedRange<Int>, _ elevation: Double, distance: Double = 10_000) -> PanoramaBuilder.Chain {
            PanoramaBuilder.Chain(bins: Array(bins), points: bins.map { _ in .init(elevation: elevation, distance: distance, depth: 6_000) })
        }
        let ridges = PanoramaBuilder.organize([
            chain(0...40, 3),                     // larga y cercana: se queda
            chain(5...35, 3.1, distance: 20_000), // pegada a la anterior: fuera
            chain(50...90, 4.9),                  // pegada al horizonte: fuera
            chain(100...101, 2),                  // corta: fuera
            chain(10...30, 1),                    // otra capa, separada: se queda
            chain(10...30, 2),                    // y otra
            chain(10...30, 0, distance: 30_000),  // la cuarta, encima de tres: fuera
        ], skyline: skyline, steps: 360)
        XCTAssertEqual(ridges.count, 3)
        XCTAssertEqual(Set(ridges.map { $0[0].elevation.rounded() }), [3, 1, 2])
        // La que más importa, primera y entera: plana, un solo tramo recto de 0° a 40°
        XCTAssertEqual(ridges[0].map(\.azimuth), [0, 40])
        XCTAssertTrue(ridges[0].allSatisfy { abs($0.elevation - 3) < 1e-9 })

        // Pegada a otra solo un par de rayos: no se corta; tres o más, sí
        let crossing = PanoramaBuilder.Chain(bins: Array(0...20), points: (0...20).map {
            .init(elevation: [9, 10].contains($0) ? 3.05 : 2, distance: 15_000, depth: 3_000)
        })
        let long = PanoramaBuilder.Chain(bins: Array(0...20), points: (0...20).map {
            .init(elevation: (8...12).contains($0) ? 3.05 : 2.5, distance: 15_000, depth: 3_000)
        })
        let wide = chain(0...20, 3, distance: 1_000)
        XCTAssertEqual(PanoramaBuilder.organize([wide, crossing], skyline: skyline, steps: 360).count, 2)
        XCTAssertEqual(PanoramaBuilder.organize([wide, long], skyline: skyline, steps: 360).count, 3)
    }

    func testSummitsAreSharpenedToTheirOfficialHeight() {
        // Un cono a 5 km al norte que el relieve deja en 2600 m; su altitud oficial es 2680 m
        let cone: Cone = (lat: 42 + 5 * Self.km, lon: 0, height: 2600, radius: 2500)
        let model = terrain([cone], zoom: 12, reach: 9_000)
        let peak = Peak(id: 9, name: "Afilado", ele: 2680, lat: cone.lat, lon: 0)
        let plain = PanoramaBuilder.build(observer: observer, model: model, peaks: [], options: options)
        let sharp = PanoramaBuilder.build(observer: observer, model: model, peaks: [peak], options: options)
        let official = Sight.elevationAngle(height: 2680, distance: 5_000, eye: observer.elevation)
        XCTAssertLessThan(plain.skylineAngle(at: 0), official - 0.6)
        XCTAssertEqual(sharp.skylineAngle(at: 0), official, accuracy: 0.25)
        // Solo en la cima: a unos grados, igual que sin afilar
        XCTAssertEqual(sharp.skylineAngle(at: 6), plain.skylineAngle(at: 6), accuracy: 1e-9)
        // Su punto está en la línea
        let sighted = sharp.peaks.first { $0.peak.name == "Afilado" }
        XCTAssertEqual(sighted?.elevation ?? 0, sharp.skylineAngle(at: 0), accuracy: 0.25)
    }

    func testIsolationTellsAForesummitFromItsSummit() {
        let main = Peak(id: 1, name: "Pico Algas", ele: 3036, lat: 42 + 10 * Self.km, lon: 0)
        let fore = Peak(id: 2, name: "Algas N", ele: 3032, lat: 42 + 10.15 * Self.km, lon: 0)
        let panorama = PanoramaBuilder.build(observer: observer, model: .empty, peaks: [main, fore], options: options)
        let isolation = Dictionary(uniqueKeysWithValues: panorama.peaks.map { ($0.peak.name, $0.isolation) })
        XCTAssertEqual(isolation["Algas N"] ?? 0, 150, accuracy: 5)
        XCTAssertEqual(isolation["Pico Algas"] ?? 0, 30_000, accuracy: 1)
    }

    func testStandingOnASummitUsesItsOfficialHeight() {
        let summit = Peak(id: 1, name: "Cerler", ele: 2409, lat: 42, lon: 0.0001)
        let model = terrain([(lat: 42, lon: 0, height: 2360, radius: 3000)])
        let on = PanoramaBuilder.ground(lat: 42, lon: 0, model: model, peaks: [summit])
        XCTAssertEqual(on.elevation ?? 0, 2409, accuracy: 0.01)
        XCTAssertEqual(on.summit?.name, "Cerler")
        let off = PanoramaBuilder.ground(lat: 42 + 2 * Self.km, lon: 0, model: model, peaks: [summit])
        XCTAssertNil(off.summit)
        XCTAssertLessThan(off.elevation ?? 9_999, 2360)
    }

    func testSimplifyKeepsCornersAndDropsNoise() {
        // Una cima en punta con ruido de un par de centésimas de grado
        let points = (0...80).map { i -> Panorama.RidgePoint in
            let az = Double(i) * 0.25
            let peak = 3 - abs(az - 10) * 0.5
            let jitter = (i % 2 == 0 ? 0.015 : -0.015)
            return Panorama.RidgePoint(azimuth: az, elevation: peak + jitter, distance: 9_000)
        }
        let simple = PanoramaBuilder.simplify(points, tolerance: 0.04)
        XCTAssertLessThanOrEqual(simple.count, 5)
        XCTAssertTrue(simple.contains { abs($0.azimuth - 10) < 0.3 })
        XCTAssertEqual(simple.first?.azimuth, 0)
        XCTAssertEqual(simple.last?.azimuth, 20)
    }

    func testWithoutTerrainNearbyPeaksAllShow() {
        let panorama = PanoramaBuilder.build(observer: observer, model: .empty, peaks: [a, b, c], options: options)
        XCTAssertFalse(panorama.hasTerrain)
        XCTAssertEqual(Set(panorama.peaks.map(\.peak.name)), ["A", "B", "C"])
        XCTAssertTrue(panorama.ridges.isEmpty)
        XCTAssertTrue(panorama.skylineContour().isEmpty)
    }
}
