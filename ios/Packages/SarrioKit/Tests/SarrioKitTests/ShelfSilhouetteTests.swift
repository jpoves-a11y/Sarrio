import Foundation
import Testing
@testable import SarrioKit

private typealias Point = ShelfSilhouette.Point

/// Que una línea vaya de izquierda a derecha, de 0 a 1, sin salirse del recuadro.
private func isWellFormed(_ line: [Point]) -> Bool {
    guard let first = line.first, let last = line.last else { return false }
    return first.x == 0 && last.x == 1
        && zip(line, line.dropFirst()).allSatisfy { $0.x <= $1.x }
        && line.allSatisfy { $0.y >= 0 && $0.y <= 1 }
}

@Suite struct StandardSilhouetteTests {
    @Test func isAlwaysTheSameForEachShelf() {
        let a = ShelfSilhouette.standard(id: "altitude:3000", highest: 3_404)
        #expect(a == ShelfSilhouette.standard(id: "altitude:3000", highest: 3_404))
        #expect(a != ShelfSilhouette.standard(id: "year:2026", highest: 3_404))
        #expect(isWellFormed(a.line))
        #expect(a.back.isEmpty && a.dots.isEmpty)
    }

    @Test func takesTheCharacterOfItsAltitude() {
        let high = ShelfSilhouette.standard(id: "altitude:3000", highest: 3_404)
        let middle = ShelfSilhouette.standard(id: "altitude:2000", highest: 2_649)
        let low = ShelfSilhouette.standard(id: "altitude:0", highest: 1_769)
        // La cima principal: a 1 en los tresmiles, más baja en los dosmiles y menos aún por debajo
        #expect(abs((high.line.map(\.y).max() ?? 0) - 1) < 0.01)
        #expect((middle.line.map(\.y).max() ?? 1) <= 0.85)
        #expect((low.line.map(\.y).max() ?? 1) <= 0.63)
        // Nieve solo en los tresmiles
        #expect(!high.snow.isEmpty)
        #expect(middle.snow.isEmpty && low.snow.isEmpty)
        // Sin altitud conocida, como un dosmil
        #expect(ShelfSilhouette.standard(id: "x", highest: nil).snow.isEmpty)
    }

    @Test func snowStaysOnItsSummits() {
        for id in ["altitude:3000", "year:2026", "year:2025", "range:"] {
            let drawing = ShelfSilhouette.standard(id: id, highest: 3_300)
            for cap in drawing.snow {
                #expect(cap.count >= 4)
                #expect(cap.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
                // Lo más alto de la nieve es una cima de la línea
                let top = cap.map(\.y).max() ?? 0
                #expect(drawing.line.contains { abs($0.y - top) < 1e-9 })
            }
        }
    }

    @Test func simplifyKeepsCornersAndForcedPoints() {
        let zigzag = (0...20).map { Point(x: Double($0) / 20, y: $0 % 2 == 0 ? 0.2 : 0.21) }
        let flat = ShelfSilhouette.simplify(zigzag, tolerance: 0.05)
        #expect(flat.count == 2)
        let kept = ShelfSilhouette.simplify(zigzag, tolerance: 0.05, keep: [7])
        #expect(kept.contains(zigzag[7]))
        let peak = [Point(x: 0, y: 0), Point(x: 0.5, y: 1), Point(x: 1, y: 0)]
        #expect(ShelfSilhouette.simplify(peak, tolerance: 0.05) == peak)
    }
}

/// Un relieve de prueba en teselas de zoom 10: un monte en cono (de `base` a `top` metros) en cada
/// punto de `cones`, de `radius` grados.
private func model(cones: [(lat: Double, lon: Double, top: Double)], base: Double = 900, radius: Double = 0.12) -> ElevationModel {
    let zoom = 10, size = 32
    let a = WebMercator.tilePosition(lat: 43.4, lon: 0.0, zoom: zoom)
    let b = WebMercator.tilePosition(lat: 42.2, lon: 1.1, zoom: zoom)
    var tiles: [ElevationTile] = []
    for ty in Int(a.y)...Int(b.y) {
        for tx in Int(a.x)...Int(b.x) {
            var heights = [Float](repeating: 0, count: size * size)
            for row in 0..<size {
                for col in 0..<size {
                    let c = WebMercator.coordinate(x: Double(tx) + (Double(col) + 0.5) / Double(size),
                                                   y: Double(ty) + (Double(row) + 0.5) / Double(size), zoom: zoom)
                    var h = base
                    for cone in cones {
                        let d = hypot(c.lat - cone.lat, (c.lon - cone.lon) * cos(cone.lat * .pi / 180))
                        h = max(h, base + (cone.top - base) * max(0, 1 - d / radius))
                    }
                    heights[row * size + col] = Float(h)
                }
            }
            tiles.append(ElevationTile(zoom: zoom, x: tx, y: ty, size: size, heights: heights))
        }
    }
    return ElevationModel(mosaics: [ElevationMosaic(tiles: tiles)].compactMap { $0 })
}

@Suite struct RangeProfileTests {
    private let aneto = RangeProfile.Peak(lat: 42.63, lon: 0.65, ele: 3_300)
    private let posets = RangeProfile.Peak(lat: 42.66, lon: 0.43, ele: 2_800)

    @Test func needsACompactRange() {
        #expect(RangeProfile.region(for: []) == nil)
        // Pirineo y Picos de Europa juntos: demasiado repartidos
        #expect(RangeProfile.region(for: [aneto, RangeProfile.Peak(lat: 43.2, lon: -4.85, ele: 2_649)]) == nil)
        let region = RangeProfile.region(for: [aneto, posets])
        #expect(region != nil)
        if let region {
            #expect(region.west < 0.43 && region.east > 0.65)
            #expect(region.south < 42.63 && region.north > 42.66)
        }
    }

    @Test func tilesStayWithinTheBudget() {
        // Medio Pirineo: menos detalle para no pasar de 20 teselas
        let wide = RangeProfile.Region(west: -0.2, east: 1.5, south: 42.45, north: 42.9)
        let (wideZoom, wideTiles) = RangeProfile.tiles(for: wide)
        #expect(wideTiles.count <= 20)
        #expect(wideZoom <= 10)
        // Un macizo: el máximo detalle
        let small = RangeProfile.Region(west: 0.6, east: 0.7, south: 42.6, north: 42.66)
        let (smallZoom, smallTiles) = RangeProfile.tiles(for: small)
        #expect(smallZoom == 11)
        #expect(!smallTiles.isEmpty && smallTiles.count <= 20)
    }

    @Test func findsTheSummitAndMarksIt() throws {
        let terrain = model(cones: [(aneto.lat, aneto.lon, 3_300), (posets.lat, posets.lon, 2_800)])
        let drawing = try #require(RangeProfile.drawing(peaks: [aneto, posets], model: terrain))
        #expect(isWellFormed(drawing.line))
        // Lo más alto de la línea, en la longitud del monte grande
        let region = try #require(RangeProfile.region(for: [aneto, posets]))
        let anetoX = (aneto.lon - region.west) / (region.east - region.west)
        let highest = try #require(drawing.line.max { $0.y < $1.y })
        #expect(abs(highest.x - anetoX) < 0.03)
        // (el relieve muestreado queda algo por debajo de la altitud oficial, que marca el 1)
        #expect(highest.y > 0.94)
        // Las dos cimas, marcadas sobre la línea
        #expect(drawing.dots.count == 2)
        #expect(drawing.dots.contains { abs($0.x - anetoX) < 1e-9 && $0.y > 0.95 })
        // Nieve en el de más de 3.000 m, y la sierra de detrás
        #expect(!drawing.snow.isEmpty)
        #expect(!drawing.back.isEmpty)
    }

    @Test func noSnowBelowThreeThousand() throws {
        let low = RangeProfile.Peak(lat: 42.63, lon: 0.65, ele: 2_600)
        let terrain = model(cones: [(low.lat, low.lon, 2_600)])
        let drawing = try #require(RangeProfile.drawing(peaks: [low], model: terrain))
        #expect(drawing.snow.isEmpty)
        #expect(drawing.dots.count == 1)
    }

    @Test func withoutTerrainThereIsNoProfile() {
        #expect(RangeProfile.drawing(peaks: [aneto], model: .empty) == nil)
    }
}
