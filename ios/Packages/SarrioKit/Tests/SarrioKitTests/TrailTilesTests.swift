import Foundation
import Testing
@testable import SarrioKit

@Suite struct TrailTilesTests {
    @Test func coversABoxWithTheGridTiles() {
        // El Moncayo: 41,74-41,84 N y 1,90-1,77 O
        let tiles = TrailTile.covering(TrailBox(south: 41.74, west: -1.90, north: 41.84, east: -1.77))
        #expect(Set(tiles.map(\.y)) == Set(834 ... 836))
        #expect(Set(tiles.map(\.x)) == Set(-38 ... -36))
        #expect(tiles.count == 9)
        // Una caja justo en las líneas de la rejilla no toca las de al lado
        #expect(TrailTile.covering(TrailTile(x: 10, y: 20).box) == [TrailTile(x: 10, y: 20)])
        #expect(TrailTile(lat: 41.7891, lon: -1.8391) == TrailTile(x: -37, y: 835))
    }

    @Test func joinsTilesInFewRectangles() {
        // Un bloque de 2 × 2: un rectángulo
        let block: Set<TrailTile> = [TrailTile(x: 0, y: 0), TrailTile(x: 1, y: 0), TrailTile(x: 0, y: 1), TrailTile(x: 1, y: 1)]
        #expect(TrailTile.rectangles(block) == [TrailBox(south: 0, west: 0, north: 0.1, east: 0.1)])
        // Una L: dos
        let ell: Set<TrailTile> = [TrailTile(x: 0, y: 0), TrailTile(x: 1, y: 0), TrailTile(x: 0, y: 1)]
        #expect(TrailTile.rectangles(ell).count == 2)
        // Un hueco en la fila: dos
        #expect(TrailTile.rectangles([TrailTile(x: 0, y: 0), TrailTile(x: 2, y: 0)]).count == 2)
        // Una forma cualquiera: cada tesela en un solo rectángulo, sin pedir de más
        var shape = Set<TrailTile>()
        for y in -3 ... 3 { for x in -4 ... 4 where (x * 7 + y * 3) % 5 != 0 { shape.insert(TrailTile(x: x, y: y)) } }
        let rects = TrailTile.rectangles(shape)
        var covered: [TrailTile] = []
        for r in rects { covered += TrailTile.covering(r) }
        #expect(covered.count == shape.count)
        #expect(Set(covered) == shape)
        #expect(rects.count < shape.count)
    }

    @Test func asksForEveryBoxWithTheCountsFirst() {
        let boxes = [
            TrailBox(south: 41.70, west: -1.90, north: 41.75, east: -1.80),
            TrailBox(south: 41.75, west: -1.90, north: 41.80, east: -1.85),
        ]
        let query = OverpassTrails.query(boxes: boxes)
        #expect(query.contains("41.70000,-1.90000,41.75000,-1.80000"))
        #expect(query.contains("41.75000,-1.90000,41.80000,-1.85000"))
        func occurrences(_ text: String) -> Int { query.components(separatedBy: text).count - 1 }
        #expect(occurrences(#"way["highway"~"#) == 2)
        #expect(occurrences(#"rel["route"="hiking"]"#) == 2)
        #expect(occurrences(#"nwr["amenity"="parking"]"#) == 2)
        #expect(occurrences(#"node["natural"="spring"]"#) == 2)
        // Sin aceras ni accesos a garajes
        #expect(query.contains(#"["footway"!~"^(sidewalk|crossing|traffic_island)$"]"#))
        #expect(query.contains(#"["service"!~"^(parking_aisle|driveway|drive-through|emergency_access)$"]"#))
        // Los recuentos, antes que los caminos
        let counts = query.range(of: ".w out count;"), ways = query.range(of: ".w out body geom qt;")
        #expect(counts != nil && ways != nil)
        if let counts, let ways { #expect(counts.lowerBound < ways.lowerBound) }
        // Consulta ligera: se admite antes con los servidores llenos
        #expect(query.hasPrefix("[out:json][timeout:60][maxsize:134217728];"))
        // La de una caja, igual
        #expect(OverpassTrails.query(south: 41.7, west: -1.9, north: 41.8, east: -1.8) == OverpassTrails.query(boxes: [
            TrailBox(south: 41.7, west: -1.9, north: 41.8, east: -1.8),
        ]))
    }

    /// El principio de una respuesta real de Overpass (el Moncayo, 16-12-2026: 1.242.239 bytes).
    private let moncayoHead = """
    {
      "version": 0.6,
      "generator": "Overpass API 0.7.62.11 87bfad18",
      "osm3s": {
        "timestamp_osm_base": "2026-12-16T21:51:55Z",
        "copyright": "The data included in this document is from www.openstreetmap.org. The data is made available under ODbL."
      },
      "elements": [

    {
      "type": "count",
      "id": 0,
      "tags": {
        "nodes": "0",
        "ways": "624",
        "relations": "0",
        "total": "624"
      }
    },
    {
      "type": "count",
      "id": 0,
      "tags": {
        "nodes": "14778",
        "ways": "0",
        "relations": "0",
        "total": "14778"
      }
    },
    {
      "type": "count",
      "id": 0,
      "tags": {
        "nodes": "0",
        "ways": "0",
        "relations": "10",
        "total": "10"
      }
    },
    {
      "type": "way",
      "id": 736775771,
    """

    @Test func knowsTheSizeFromTheFirstBytes() throws {
        let size = try #require(OverpassTrails.expectedSize(prefix: Data(moncayoHead.utf8)))
        // Algo por encima, nunca por debajo
        #expect(Double(size) / 1_242_239 > 1)
        #expect(Double(size) / 1_242_239 < 1.08)
        // Con solo dos recuentos aún no se sabe
        let cut = try #require(moncayoHead.range(of: #""relations": "10""#))
        #expect(OverpassTrails.expectedSize(prefix: Data(moncayoHead[..<cut.lowerBound].utf8)) == nil)
        #expect(OverpassTrails.expectedSize(prefix: Data()) == nil)
        #expect(OverpassTrails.expectedSize(prefix: Data("<html>".utf8)) == nil)
    }

    @Test func theCountsAreNotPlaces() throws {
        let json = """
        {"elements":[
          {"type":"count","id":0,"tags":{"nodes":"0","ways":"1","relations":"0","total":"1"}},
          {"type":"count","id":0,"tags":{"nodes":"2","ways":"0","relations":"0","total":"2"}},
          {"type":"way","id":7,"nodes":[1,2],"geometry":[{"lat":42.0,"lon":0.5},{"lat":42.001,"lon":0.5}],"tags":{"highway":"path"}}
        ]}
        """
        let data = try OverpassTrails.decode(Data(json.utf8))
        #expect(data.ways.count == 1)
        #expect(data.places.isEmpty)
        // A medias (se agotó el tiempo): no vale
        let partial = json.replacingOccurrences(of: "]}", with: #"],"remark":"runtime error: Query timed out in \"query\" at line 3 after 91 seconds."}"#)
        #expect(throws: OverpassTrails.Error.self) { try OverpassTrails.decode(Data(partial.utf8)) }
    }

    @Test func mergesDownloadsWithoutRepeating() {
        func way(_ id: Int64, _ nodes: [Int64]) -> TrailWay {
            TrailWay(id: id, nodeIds: nodes, points: nodes.map { GeoPoint(lat: 42 + Double($0) / 1_000, lon: 0.5) }, tags: ["highway": "path"])
        }
        func place(_ id: String) -> TrailPlace { TrailPlace(id: id, kind: .water, point: GeoPoint(lat: 42, lon: 0.5), name: nil, tags: [:]) }
        func route(_ id: Int64) -> MarkedRoute { MarkedRoute(id: id, name: nil, ref: "PR \(id)", network: nil, wayIds: [1]) }
        let a = TrailData(ways: [way(1, [1, 2]), way(2, [2, 3])], routes: [route(5)], places: [place("node/9")])
        let b = TrailData(ways: [way(2, [2, 3]), way(3, [3, 4])], routes: [route(5), route(6)], places: [place("node/9"), place("node/10")])
        let merged = TrailData.merged([a, b])
        #expect(merged.ways.map(\.id) == [1, 2, 3])
        #expect(merged.routes.map(\.id) == [5, 6])
        #expect(merged.places.map(\.id) == ["node/9", "node/10"])
        #expect(TrailData.merged([a]).ways.count == 2)
        #expect(TrailData.merged([]).ways.isEmpty)
    }
}
