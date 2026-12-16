import Foundation

/// Una caja en grados: sur, oeste, norte y este.
public struct TrailBox: Sendable, Hashable, Codable {
    public var south: Double
    public var west: Double
    public var north: Double
    public var east: Double

    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south; self.west = west; self.north = north; self.east = east
    }

    /// «41.74000,-1.90000,41.84000,-1.77000», como la pide Overpass.
    public var overpass: String { String(format: "%.5f,%.5f,%.5f,%.5f", south, west, north, east) }

    /// El lado más largo, en grados.
    public var span: Double { max(north - south, east - west) }

    public func union(_ other: TrailBox) -> TrailBox {
        TrailBox(south: min(south, other.south), west: min(west, other.west),
                 north: max(north, other.north), east: max(east, other.east))
    }
}

/// La rejilla con la que se guardan los senderos en el iPhone: teselas de 0,05° (unos 5,5 × 4 km en el
/// Pirineo). Lo ya guardado no se vuelve a pedir y lo que falta va en una sola consulta: cada consulta
/// espera su turno en Overpass (con los servidores llenos, cerca de un minuto), así que mejor una que
/// muchas.
public struct TrailTile: Sendable, Hashable, Codable, Comparable {
    public static let size = 0.05

    /// Columna (longitud) y fila (latitud) en la rejilla.
    public var x: Int
    public var y: Int

    public init(x: Int, y: Int) { self.x = x; self.y = y }

    public init(lat: Double, lon: Double) {
        x = Int((lon / Self.size).rounded(.down))
        y = Int((lat / Self.size).rounded(.down))
    }

    public var box: TrailBox {
        TrailBox(south: Double(y) * Self.size, west: Double(x) * Self.size,
                 north: Double(y + 1) * Self.size, east: Double(x + 1) * Self.size)
    }

    /// Para nombrarla en la copia del iPhone.
    public var key: String { "\(x)_\(y)" }

    public static func < (a: Self, b: Self) -> Bool { (a.y, a.x) < (b.y, b.x) }

    /// Las teselas que tocan una caja.
    public static func covering(_ box: TrailBox) -> [TrailTile] {
        // Un borde justo en la línea de la rejilla no añade la tesela de al lado (ni por redondeo)
        let low = TrailTile(lat: min(box.north, box.south + 1e-9), lon: min(box.east, box.west + 1e-9))
        let high = TrailTile(lat: max(box.south, box.north - 1e-9), lon: max(box.west, box.east - 1e-9))
        var tiles: [TrailTile] = []
        for y in low.y ... max(low.y, high.y) {
            for x in low.x ... max(low.x, high.x) { tiles.append(TrailTile(x: x, y: y)) }
        }
        return tiles
    }

    /// Junta teselas en pocos rectángulos (tramos seguidos de cada fila, y filas seguidas con los mismos
    /// extremos), para pedirlas en una consulta corta.
    public static func rectangles(_ tiles: Set<TrailTile>) -> [TrailBox] {
        var rects: [(x0: Int, x1: Int, y0: Int, y1: Int)] = []
        let rows = Dictionary(grouping: tiles, by: \.y)
        for y in rows.keys.sorted() {
            let xs = (rows[y] ?? []).map(\.x).sorted()
            guard var start = xs.first else { continue }
            var end = start
            var runs: [(x0: Int, x1: Int)] = []
            for x in xs.dropFirst() {
                if x == end + 1 { end = x } else { runs.append((start, end)); start = x; end = x }
            }
            runs.append((start, end))
            for run in runs {
                // Si la fila de debajo tenía el mismo tramo, se alarga ese rectángulo
                if let i = rects.firstIndex(where: { $0.x0 == run.x0 && $0.x1 == run.x1 && $0.y1 == y - 1 }) {
                    rects[i].y1 = y
                } else {
                    rects.append((run.x0, run.x1, y, y))
                }
            }
        }
        return rects.map { r in
            TrailBox(south: Double(r.y0) * size, west: Double(r.x0) * size,
                     north: Double(r.y1 + 1) * size, east: Double(r.x1 + 1) * size)
        }
    }
}

extension TrailData {
    /// Junta los senderos de varias descargas sin repetir caminos, rutas señalizadas ni sitios.
    public static func merged(_ parts: [TrailData]) -> TrailData {
        guard parts.count > 1 else { return parts.first ?? TrailData(ways: []) }
        struct WayKey: Hashable { var id: Int64; var first: Int64; var last: Int64; var count: Int }
        var seenWays = Set<WayKey>(), seenRoutes = Set<Int64>(), seenPlaces = Set<String>()
        var ways: [TrailWay] = [], routes: [MarkedRoute] = [], places: [TrailPlace] = []
        for part in parts {
            for way in part.ways {
                let key = WayKey(id: way.id, first: way.nodeIds.first ?? 0, last: way.nodeIds.last ?? 0, count: way.nodeIds.count)
                if seenWays.insert(key).inserted { ways.append(way) }
            }
            for route in part.routes where seenRoutes.insert(route.id).inserted { routes.append(route) }
            for place in part.places where seenPlaces.insert(place.id).inserted { places.append(place) }
        }
        return TrailData(ways: ways, routes: routes, places: places)
    }
}
