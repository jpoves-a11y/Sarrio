import Foundation

// MARK: - Cómo es cada camino

/// Dificultad de un tramo según la escala SAC (`sac_scale` en OpenStreetMap).
public enum TrailDifficulty: Int, Comparable, Sendable, Codable, CaseIterable {
    /// Senderismo
    case t1 = 1
    /// Senderismo de montaña
    case t2
    /// Senderismo de montaña exigente
    case t3
    /// Alpinismo: se usan las manos a ratos
    case t4
    /// Alpinismo exigente
    case t5
    /// Alpinismo difícil: escalada
    case t6

    public init?(sacScale: String) {
        switch sacScale {
        case "hiking": self = .t1
        case "mountain_hiking": self = .t2
        case "demanding_mountain_hiking": self = .t3
        case "alpine_hiking": self = .t4
        case "demanding_alpine_hiking": self = .t5
        case "difficult_alpine_hiking": self = .t6
        default: return nil
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var code: String { "T\(rawValue)" }

    public var title: String {
        switch self {
        case .t1: "Senderismo"
        case .t2: "Senderismo de montaña"
        case .t3: "Montaña exigente"
        case .t4: "Alpinismo: pasos con manos"
        case .t5: "Alpinismo exigente"
        case .t6: "Alpinismo difícil, escalada"
        }
    }
}

/// Tipo de camino.
public enum WayKind: String, Codable, Sendable, CaseIterable {
    case path, track, lane, road, steps, viaFerrata, offTrail

    public init(highway: String?) {
        switch highway {
        case "path", "footway", "bridleway": self = .path
        case "track": self = .track
        case "steps": self = .steps
        case "via_ferrata": self = .viaFerrata
        case "tertiary", "secondary", "primary": self = .road
        default: self = .lane
        }
    }

    public var title: String {
        switch self {
        case .path: "Sendero"
        case .track: "Pista"
        case .lane: "Camino o calle"
        case .road: "Carretera"
        case .steps: "Escaleras"
        case .viaFerrata: "Vía ferrata"
        case .offTrail: "Campo a través"
        }
    }
}

/// Superficie del camino.
public enum Surface: String, Codable, Sendable, CaseIterable {
    case paved, gravel, dirt, grass, rock, unknown

    public var title: String {
        switch self {
        case .paved: "Asfalto o pavimento"
        case .gravel: "Grava o compactado"
        case .dirt: "Tierra"
        case .grass: "Hierba"
        case .rock: "Roca o pedrera"
        case .unknown: "Sin datos"
        }
    }

    /// De `surface`; si no está, de `tracktype` y del tipo de camino (solo cuando es seguro).
    public init(tags: [String: String], kind: WayKind, difficulty: TrailDifficulty?) {
        switch tags["surface"] {
        case "asphalt", "concrete", "concrete:plates", "concrete:lanes", "paved", "paving_stones", "sett", "cobblestone",
             "unhewn_cobblestone", "metal", "wood", "chipseal":
            self = .paved
        case "gravel", "fine_gravel", "compacted", "pebblestone", "shells":
            self = .gravel
        case "dirt", "earth", "ground", "mud", "sand", "unpaved", "woodchips":
            self = .dirt
        case "grass", "grass_paver":
            self = .grass
        case "rock", "stone", "scree", "bare_rock", "stepping_stones":
            self = .rock
        default:
            switch (kind, tags["tracktype"]) {
            case (.road, _), (.lane, _): self = .paved
            case (.track, "grade1"): self = .paved
            case (.track, "grade2"), (.track, "grade3"): self = .gravel
            case (.track, "grade4"), (.track, "grade5"): self = .dirt
            default: self = (difficulty ?? .t1) >= .t4 ? .rock : .unknown
            }
        }
    }
}

/// Si se puede pasar.
public enum WayAccess: String, Codable, Sendable, CaseIterable {
    /// Libre
    case open
    /// Privado, pero el dueño deja pasar (`permissive`)
    case permissive
    /// Privado o prohibido el paso
    case restricted

    public init(tags: [String: String]) {
        let value = tags["foot"] ?? tags["access"]
        switch value {
        case "private", "no", "customers", "delivery": self = .restricted
        case "permissive": self = .permissive
        default: self = .open
        }
    }
}

/// Un camino de OpenStreetMap (sendero, pista, escaleras…) con sus nodos.
public struct TrailWay: Sendable, Equatable {
    public var id: Int64
    public var nodeIds: [Int64]
    public var points: [GeoPoint]
    public var tags: [String: String]

    public init(id: Int64, nodeIds: [Int64], points: [GeoPoint], tags: [String: String]) {
        self.id = id
        self.nodeIds = nodeIds
        self.points = points
        self.tags = tags
    }

    public var kind: WayKind { WayKind(highway: tags["highway"]) }
    public var access: WayAccess { WayAccess(tags: tags) }
    public var surface: Surface { Surface(tags: tags, kind: kind, difficulty: difficulty) }
    public var name: String? { tags["name"] }

    public var difficulty: TrailDifficulty? {
        if let d = tags["sac_scale"].flatMap(TrailDifficulty.init(sacScale:)) { return d }
        return kind == .viaFerrata ? .t5 : nil
    }

    /// Sendero con poca o ninguna traza (`trail_visibility`).
    public var poorlyMarked: Bool {
        ["bad", "horrible", "no"].contains(tags["trail_visibility"] ?? "")
    }
}

/// Una ruta señalizada (GR, PR, SL…): una relación `route=hiking` de OpenStreetMap.
public struct MarkedRoute: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var name: String?
    public var ref: String?
    /// `iwn`, `nwn`, `rwn` o `lwn`: internacional, nacional, regional o local.
    public var network: String?
    public var wayIds: [Int64]

    public init(id: Int64, name: String?, ref: String?, network: String?, wayIds: [Int64]) {
        self.id = id
        self.name = name
        self.ref = ref
        self.network = network
        self.wayIds = wayIds
    }

    /// «GR 11», «PR-HU 12» o su nombre.
    public var label: String { ref ?? name ?? "Ruta señalizada" }

    /// La ruta entera como una línea: sus caminos en orden, cada uno girado para que empalme con el
    /// anterior (y el primero, girado si así empalma mejor con el segundo).
    public func chained(_ ways: [TrailWay]) -> [GeoPoint] {
        let byId = Dictionary(ways.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func d(_ a: GeoPoint, _ b: GeoPoint) -> Double { Geo.distance(a.lat, a.lon, b.lat, b.lon) }
        var line: [GeoPoint] = []
        var pieces = 0
        for id in wayIds {
            guard var points = byId[id]?.points, points.count >= 2 else { continue }
            if line.isEmpty {
                line = points
                pieces = 1
                continue
            }
            if pieces == 1 {
                let fromEnd = min(d(line[line.count - 1], points[0]), d(line[line.count - 1], points[points.count - 1]))
                let fromStart = min(d(line[0], points[0]), d(line[0], points[points.count - 1]))
                if fromStart < fromEnd { line.reverse() }
            }
            let end = line[line.count - 1]
            if d(end, points[points.count - 1]) < d(end, points[0]) { points.reverse() }
            if d(end, points[0]) < 1 { points.removeFirst() }
            line += points
            pieces += 1
        }
        return line
    }
}

/// Un sitio útil de la zona: de dónde salir, agua, refugios y miradores.
public struct TrailPlace: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case parking, trailhead, water, hut, wildernessHut, shelter, viewpoint

        public var title: String {
            switch self {
            case .parking: "Aparcamiento"
            case .trailhead: "Inicio de sendero"
            case .water: "Fuente"
            case .hut: "Refugio guardado"
            case .wildernessHut: "Refugio libre"
            case .shelter: "Abrigo"
            case .viewpoint: "Mirador"
            }
        }

        /// Sirve como salida.
        public var isStart: Bool { self == .parking || self == .trailhead }
    }

    public var id: String
    public var kind: Kind
    public var point: GeoPoint
    public var name: String?
    public var tags: [String: String]

    public init(id: String, kind: Kind, point: GeoPoint, name: String?, tags: [String: String]) {
        self.id = id
        self.kind = kind
        self.point = point
        self.name = name
        self.tags = tags
    }

    public init?(id: String, point: GeoPoint, tags: [String: String]) {
        let kind: Kind
        if tags["amenity"] == "parking" { kind = .parking }
        else if tags["highway"] == "trailhead" { kind = .trailhead }
        else if tags["natural"] == "spring" || tags["amenity"] == "drinking_water" { kind = .water }
        else if tags["tourism"] == "alpine_hut" { kind = .hut }
        else if tags["tourism"] == "wilderness_hut" { kind = .wildernessHut }
        else if tags["amenity"] == "shelter" { kind = .shelter }
        else if tags["tourism"] == "viewpoint" { kind = .viewpoint }
        else { return nil }
        self.init(id: id, kind: kind, point: point, name: tags["name"], tags: tags)
    }

    /// De pago (`fee=yes`).
    public var isPaid: Bool { tags["fee"] == "yes" }
    /// Solo para clientes o privado.
    public var isRestricted: Bool { ["private", "customers", "no"].contains(tags["access"] ?? "") }
    /// Plazas, si se sabe.
    public var capacity: Int? { tags["capacity"].flatMap { Int($0) } }

    /// «Aparcamiento de Agramonte» o «Fuente».
    public var title: String { name.map { kind == .parking && !$0.lowercased().contains("aparcamiento") ? "Aparcamiento \($0)" : $0 } ?? kind.title }
}

/// Lo que hay en una zona: caminos, rutas señalizadas y sitios útiles.
public struct TrailData: Sendable {
    public var ways: [TrailWay]
    public var routes: [MarkedRoute]
    public var places: [TrailPlace]

    public init(ways: [TrailWay], routes: [MarkedRoute] = [], places: [TrailPlace] = []) {
        self.ways = ways
        self.routes = routes
        self.places = places
    }
}

// MARK: - Overpass

/// La consulta y la respuesta de Overpass (la API pública de OpenStreetMap).
public enum OverpassTrails {
    /// Todo lo de una zona en una sola consulta: caminos con sus etiquetas, rutas señalizadas,
    /// aparcamientos y salidas, fuentes, refugios y miradores.
    public static func query(south: Double, west: Double, north: Double, east: Double) -> String {
        let box = String(format: "%.5f,%.5f,%.5f,%.5f", south, west, north, east)
        return """
        [out:json][timeout:90];
        way["highway"~"^(path|footway|track|bridleway|steps|pedestrian|living_street|cycleway|residential|unclassified|service|tertiary|via_ferrata)$"](\(box));
        out body geom qt;
        (
          nwr["amenity"="parking"](\(box));
          node["highway"="trailhead"](\(box));
          node["natural"="spring"](\(box));
          node["amenity"="drinking_water"](\(box));
          nwr["tourism"~"^(alpine_hut|wilderness_hut)$"](\(box));
          nwr["amenity"="shelter"](\(box));
          node["tourism"="viewpoint"](\(box));
        );
        out center qt;
        rel["route"="hiking"](\(box));
        out body qt;
        """
    }

    public enum Error: Swift.Error, Equatable {
        /// El servidor respondió con un error (saturado, consulta demasiado grande…).
        case server(String)
        case invalid
    }

    private struct Payload: Decodable {
        struct Point: Decodable { var lat: Double; var lon: Double }
        struct Member: Decodable { var type: String; var ref: Int64 }
        struct Element: Decodable {
            var type: String
            var id: Int64
            var lat: Double?
            var lon: Double?
            var center: Point?
            var nodes: [Int64]?
            var geometry: [Point?]?
            var members: [Member]?
            var tags: [String: String]?
        }

        var elements: [Element]?
        var remark: String?
    }

    public static func decode(_ data: Data) throws -> TrailData {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data), let elements = payload.elements else {
            throw Error.invalid
        }
        // Overpass avisa de los fallos (tiempo agotado, memoria) en `remark`, a veces sin elementos
        if let remark = payload.remark, remark.contains("error"), elements.isEmpty { throw Error.server(remark) }
        var ways: [TrailWay] = []
        var routes: [MarkedRoute] = []
        var places: [TrailPlace] = []
        for e in elements {
            let tags = e.tags ?? [:]
            if e.type == "way", tags["highway"] != nil, let nodes = e.nodes, let geometry = e.geometry, nodes.count == geometry.count {
                // Nodos fuera de la caja pueden venir sin coordenadas: el camino se corta ahí
                var ids: [Int64] = [], points: [GeoPoint] = []
                func flush() {
                    if ids.count >= 2 { ways.append(TrailWay(id: e.id, nodeIds: ids, points: points, tags: tags)) }
                    ids = []; points = []
                }
                for (id, p) in zip(nodes, geometry) {
                    if let p { ids.append(id); points.append(GeoPoint(lat: p.lat, lon: p.lon)) } else { flush() }
                }
                flush()
            } else if e.type == "relation", tags["route"] == "hiking" {
                let wayIds = (e.members ?? []).filter { $0.type == "way" }.map(\.ref)
                routes.append(MarkedRoute(id: e.id, name: tags["name"], ref: tags["ref"], network: tags["network"], wayIds: wayIds))
            } else {
                let point: GeoPoint?
                if let lat = e.lat, let lon = e.lon { point = GeoPoint(lat: lat, lon: lon) }
                else if let c = e.center { point = GeoPoint(lat: c.lat, lon: c.lon) }
                else { point = nil }
                if let point, let place = TrailPlace(id: "\(e.type)/\(e.id)", point: point, tags: tags) { places.append(place) }
            }
        }
        return TrailData(ways: ways, routes: routes, places: places)
    }
}
