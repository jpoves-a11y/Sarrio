import Foundation

// MARK: - Senderos de OpenStreetMap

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

    /// ¿Se puede ir a pie? (`access=private/no` sin `foot=yes`, o `foot=no`, fuera)
    public var walkable: Bool {
        if let foot = tags["foot"] { return foot != "no" }
        if let access = tags["access"], access == "private" || access == "no" { return false }
        return true
    }

    public var difficulty: TrailDifficulty? { tags["sac_scale"].flatMap(TrailDifficulty.init(sacScale:)) }

    /// Cuánto más lento se va que por un sendero (preferimos senderos y pistas a las carreteras).
    public var slowness: Double {
        switch tags["highway"] {
        case "path", "footway", "bridleway": 1.0
        case "track": 1.05
        case "steps": 1.15
        case "pedestrian", "living_street", "cycleway": 1.1
        case "unclassified", "service", "residential": 1.3
        default: 1.2
        }
    }
}

/// La consulta y la respuesta de Overpass (la API pública de OpenStreetMap).
public enum OverpassTrails {
    /// Caminos por los que se puede andar en una caja, y los aparcamientos (posibles salidas).
    public static func query(south: Double, west: Double, north: Double, east: Double) -> String {
        let box = String(format: "%.5f,%.5f,%.5f,%.5f", south, west, north, east)
        return """
        [out:json][timeout:60];
        (
          way["highway"~"^(path|footway|track|bridleway|steps|pedestrian|living_street|cycleway|residential|unclassified|service)$"](\(box));
          node["amenity"="parking"](\(box));
        );
        out body geom qt;
        """
    }

    public enum Error: Swift.Error, Equatable {
        /// El servidor respondió con un error (saturado, consulta demasiado grande…).
        case server(String)
        case invalid
    }

    public struct Response: Sendable {
        public var ways: [TrailWay]
        public var parkings: [GeoPoint]
    }

    private struct Payload: Decodable {
        struct Element: Decodable {
            struct Point: Decodable { var lat: Double; var lon: Double }
            var type: String
            var id: Int64
            var lat: Double?
            var lon: Double?
            var nodes: [Int64]?
            var geometry: [Point?]?
            var tags: [String: String]?
        }

        var elements: [Element]?
        var remark: String?
    }

    public static func decode(_ data: Data) throws -> Response {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data), let elements = payload.elements else {
            throw Error.invalid
        }
        // Overpass avisa de los fallos (tiempo agotado, memoria) en `remark`, a veces sin elementos
        if let remark = payload.remark, remark.contains("error"), elements.isEmpty { throw Error.server(remark) }
        var ways: [TrailWay] = []
        var parkings: [GeoPoint] = []
        for e in elements {
            switch e.type {
            case "way":
                guard let nodes = e.nodes, let geometry = e.geometry, nodes.count == geometry.count, nodes.count >= 2 else { continue }
                // Nodos fuera de la caja pueden venir sin coordenadas: el camino se corta ahí
                var ids: [Int64] = [], points: [GeoPoint] = []
                func flush() {
                    if ids.count >= 2 { ways.append(TrailWay(id: e.id, nodeIds: ids, points: points, tags: e.tags ?? [:])) }
                    ids = []; points = []
                }
                for (id, p) in zip(nodes, geometry) {
                    if let p { ids.append(id); points.append(GeoPoint(lat: p.lat, lon: p.lon)) } else { flush() }
                }
                flush()
            case "node":
                if let lat = e.lat, let lon = e.lon { parkings.append(GeoPoint(lat: lat, lon: lon)) }
            default:
                continue
            }
        }
        return Response(ways: ways, parkings: parkings)
    }
}

// MARK: - Red de senderos

/// Los senderos como grafo: cada nodo de OSM con su altitud, y cada tramo con su longitud, lo lento que
/// es y su dificultad.
public struct TrailNetwork: Sendable {
    struct Edge: Sendable {
        var to: Int
        var length: Double
        var slowness: Double
        var difficulty: TrailDifficulty?
    }

    public private(set) var coordinates: [GeoPoint] = []
    public private(set) var elevations: [Double?] = []
    var adjacency: [[Edge]] = []

    public var nodeCount: Int { coordinates.count }
    public var isEmpty: Bool { coordinates.isEmpty }

    /// `elevation`: la altitud de un punto (del relieve); nil si no se sabe.
    public init(ways: [TrailWay], elevation: (_ lat: Double, _ lon: Double) -> Double?) {
        var index: [Int64: Int] = [:]
        func node(_ id: Int64, _ p: GeoPoint) -> Int {
            if let i = index[id] { return i }
            let i = coordinates.count
            index[id] = i
            coordinates.append(p)
            elevations.append(elevation(p.lat, p.lon))
            adjacency.append([])
            return i
        }
        for way in ways where way.walkable {
            let slowness = way.slowness, difficulty = way.difficulty
            for k in 0 ..< way.nodeIds.count - 1 {
                let a = node(way.nodeIds[k], way.points[k]), b = node(way.nodeIds[k + 1], way.points[k + 1])
                guard a != b else { continue }
                let length = Geo.distance(way.points[k].lat, way.points[k].lon, way.points[k + 1].lat, way.points[k + 1].lon)
                adjacency[a].append(Edge(to: b, length: length, slowness: slowness, difficulty: difficulty))
                adjacency[b].append(Edge(to: a, length: length, slowness: slowness, difficulty: difficulty))
            }
        }
    }

    /// Los nodos más cercanos a un punto, hasta `radius` metros (los que tienen algún tramo permitido).
    func nearest(to p: GeoPoint, radius: Double, limit: Int, maxDifficulty: TrailDifficulty) -> [(node: Int, distance: Double)] {
        var found: [(Int, Double)] = []
        for i in coordinates.indices {
            let d = Geo.distance(p.lat, p.lon, coordinates[i].lat, coordinates[i].lon)
            guard d <= radius, adjacency[i].contains(where: { ($0.difficulty ?? .t1) <= maxDifficulty }) else { continue }
            found.append((i, d))
        }
        return Array(found.sorted { $0.1 < $1.1 }.prefix(limit)).map { (node: $0.0, distance: $0.1) }
    }
}

// MARK: - Trazado

/// Traza una ruta a pie por los senderos: desde la salida, por las cimas en orden y (si se pide)
/// de vuelta a la salida, la más rápida según la fórmula de Tobler (la velocidad cae con la
/// pendiente, de subida y de bajada), prefiriendo senderos y pistas a las carreteras y sin pasar por
/// tramos más difíciles que los permitidos. Los últimos metros hasta una cima sin sendero, o desde
/// la salida hasta el primero, se hacen campo a través (y se cuentan aparte).
public struct TrailRouter: Sendable {
    public struct Options: Sendable, Equatable {
        /// Lo más difícil que se acepta (por defecto T4: alpinismo con pasos de manos).
        public var maxDifficulty: TrailDifficulty = .t4
        public var returnToStart = true
        /// Volver por otro camino si lo hay (los tramos de la ida cuentan el triple).
        public var differentReturn = false
        /// Metros como mucho campo a través desde la salida hasta un sendero.
        public var startRadius = 700.0
        /// Metros como mucho campo a través desde un sendero hasta la cima.
        public var summitRadius = 500.0

        public init(maxDifficulty: TrailDifficulty = .t4, returnToStart: Bool = true, differentReturn: Bool = false) {
            self.maxDifficulty = maxDifficulty
            self.returnToStart = returnToStart
            self.differentReturn = differentReturn
        }
    }

    public enum Failure: Error, Equatable {
        /// No hay senderos en la zona.
        case noTrails
        /// No hay ningún sendero cerca de la salida.
        case startTooFar
        /// No hay ningún sendero cerca de esa cima (índice en `targets`).
        case summitTooFar(Int)
        /// No hay camino hasta esa cima (o de vuelta, con `index == targets.count`).
        case unreachable(Int)
    }

    public struct Plan: Sendable {
        /// La ruta, con la altitud de los nodos de OSM (la app la afina después con el relieve).
        public var points: [TrackPoint]
        public var distance: Double
        /// El tramo más difícil por el que pasa (nil si ningún tramo lo indica).
        public var hardest: TrailDifficulty?
        /// Metros campo a través (sin sendero).
        public var offTrail: Double
    }

    /// Velocidad máxima de la fórmula de Tobler (6 km/h, bajando un 5 %): la cota de A*.
    static let maxSpeed = 6_000.0 / 3_600
    /// Campo a través se va despacio.
    static let offTrailSpeed = 2_000.0 / 3_600

    public let network: TrailNetwork

    public init(network: TrailNetwork) { self.network = network }

    public func plan(from start: GeoPoint, through targets: [GeoPoint], options: Options = Options()) throws -> Plan {
        guard !network.isEmpty else { throw Failure.noTrails }
        let starts = network.nearest(to: start, radius: options.startRadius, limit: 8, maxDifficulty: options.maxDifficulty)
        guard !starts.isEmpty else { throw Failure.startTooFar }

        var track = [Self.point(start)]
        var offTrail = 0.0
        var hardest: TrailDifficulty?
        var used = Set<UInt64>()
        var current = starts

        /// Campo a través hasta el primer nodo, el camino y campo a través hasta el destino.
        func absorb(_ leg: Leg, to destination: GeoPoint) {
            offTrail += leg.startConnector + leg.endConnector
            for i in leg.nodes {
                let c = network.coordinates[i]
                track.append(TrackPoint(latitude: c.lat, longitude: c.lon, elevation: network.elevations[i]))
            }
            track.append(Self.point(destination))
            for (a, b) in zip(leg.nodes, leg.nodes.dropFirst()) { used.insert(Self.key(a, b)) }
            if let h = leg.hardest { hardest = max(hardest ?? h, h) }
        }

        for (index, target) in targets.enumerated() {
            let goals = network.nearest(to: target, radius: options.summitRadius, limit: 8, maxDifficulty: options.maxDifficulty)
            guard !goals.isEmpty else { throw Failure.summitTooFar(index) }
            guard let leg = search(from: current, to: goals, target: target, options: options, penalized: []),
                  let last = leg.nodes.last else { throw Failure.unreachable(index) }
            absorb(leg, to: target)
            // La siguiente etapa sale del sendero donde se dejó: bajada de la cima campo a través
            if leg.endConnector > 0.5 {
                let c = network.coordinates[last]
                track.append(TrackPoint(latitude: c.lat, longitude: c.lon, elevation: network.elevations[last]))
                offTrail += leg.endConnector
            }
            current = [(node: last, distance: 0)]
        }

        if options.returnToStart {
            let penalized = options.differentReturn ? used : []
            guard let leg = search(from: current, to: starts, target: start, options: options, penalized: penalized) else {
                throw Failure.unreachable(targets.count)
            }
            absorb(leg, to: start)
        }

        var cleaned: [TrackPoint] = []
        for p in track where cleaned.last.map({ Geo.distance($0, p) > 0.5 }) ?? true { cleaned.append(p) }
        let distance = zip(cleaned, cleaned.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
        return Plan(points: cleaned, distance: distance, hardest: hardest, offTrail: offTrail)
    }

    private static func point(_ p: GeoPoint) -> TrackPoint { TrackPoint(latitude: p.lat, longitude: p.lon) }

    // MARK: A*

    struct Leg {
        var nodes: [Int]
        var startConnector: Double
        var endConnector: Double
        var hardest: TrailDifficulty?
    }

    /// A* desde varios nodos de salida (con su tramo campo a través) hasta cualquiera de los nodos
    /// cercanos al destino. El destino es un nodo virtual al que se llega campo a través.
    func search(from starts: [(node: Int, distance: Double)], to goals: [(node: Int, distance: Double)], target: GeoPoint,
                options: Options, penalized: Set<UInt64>) -> Leg? {
        let n = network.nodeCount
        let finish = n
        let goalDistance = Dictionary(goals.map { ($0.node, $0.distance) }, uniquingKeysWith: min)
        let reach = goals.map(\.distance).max() ?? 0
        var cost = [Double](repeating: .infinity, count: n + 1)
        var previous = [Int](repeating: -1, count: n + 1)
        var startConnector = [Double](repeating: 0, count: n)
        var arrivalDifficulty = [TrailDifficulty?](repeating: nil, count: n)
        var heap = MinHeap()

        func heuristic(_ i: Int) -> Double {
            guard i < n else { return 0 }
            let c = network.coordinates[i]
            return max(0, Geo.distance(c.lat, c.lon, target.lat, target.lon) - reach) / Self.maxSpeed
        }

        for s in starts {
            let g = s.distance / Self.offTrailSpeed
            if g < cost[s.node] {
                cost[s.node] = g
                startConnector[s.node] = s.distance
                heap.push(g + heuristic(s.node), s.node)
            }
        }

        while let (f, u) = heap.pop() {
            if u == finish { break }
            if f > cost[u] + heuristic(u) + 1e-9 { continue }
            if let d = goalDistance[u] {
                let g = cost[u] + d / Self.offTrailSpeed
                if g < cost[finish] {
                    cost[finish] = g
                    previous[finish] = u
                    heap.push(g, finish)
                }
            }
            for edge in network.adjacency[u] where (edge.difficulty ?? .t1) <= options.maxDifficulty {
                var g = cost[u] + time(from: u, edge: edge)
                if !penalized.isEmpty, penalized.contains(Self.key(u, edge.to)) { g += 2 * time(from: u, edge: edge) }
                if g < cost[edge.to] {
                    cost[edge.to] = g
                    previous[edge.to] = u
                    startConnector[edge.to] = startConnector[u]
                    arrivalDifficulty[edge.to] = edge.difficulty
                    heap.push(g + heuristic(edge.to), edge.to)
                }
            }
        }

        guard cost[finish].isFinite, previous[finish] >= 0 else { return nil }
        var nodes: [Int] = []
        var i = previous[finish]
        while i >= 0 {
            nodes.append(i)
            i = previous[i]
        }
        nodes.reverse()
        var hardest: TrailDifficulty?
        for node in nodes.dropFirst() {
            if let d = arrivalDifficulty[node] { hardest = max(hardest ?? d, d) }
        }
        return Leg(nodes: nodes, startConnector: startConnector[nodes[0]], endConnector: goalDistance[nodes.last!] ?? 0, hardest: hardest)
    }

    /// Segundos para recorrer un tramo: Tobler con la pendiente (si se sabe la altitud de los dos
    /// extremos) y lo lento que es el tipo de camino.
    func time(from u: Int, edge: TrailNetwork.Edge) -> Double {
        var slope = 0.0
        if edge.length > 1, let a = network.elevations[u], let b = network.elevations[edge.to] {
            slope = max(-1, min(1, (b - a) / edge.length))
        }
        return edge.length / Self.toblerSpeed(slope: slope) * edge.slowness
    }

    /// Fórmula de Tobler (m/s): 6 km/h bajando un 5 %, más despacio cuanto más empinado.
    public static func toblerSpeed(slope: Double) -> Double {
        6_000.0 / 3_600 * exp(-3.5 * abs(slope + 0.05))
    }

    static func key(_ a: Int, _ b: Int) -> UInt64 {
        let (lo, hi) = a < b ? (a, b) : (b, a)
        return UInt64(lo) << 32 | UInt64(hi)
    }

    /// Puntos cada `spacing` metros como mucho (para sacar el perfil del relieve con detalle).
    public static func densify(_ points: [GeoPoint], spacing: Double = 25) -> [GeoPoint] {
        guard let first = points.first else { return [] }
        var out = [first]
        for (a, b) in zip(points, points.dropFirst()) {
            let d = Geo.distance(a.lat, a.lon, b.lat, b.lon)
            let steps = Int((d / spacing - 1e-3).rounded(.up))
            if steps > 1 {
                for k in 1 ..< steps {
                    let t = Double(k) / Double(steps)
                    out.append(GeoPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t))
                }
            }
            out.append(b)
        }
        return out
    }
}

/// Montículo binario mínimo para A* (prioridad, nodo).
struct MinHeap {
    private var items: [(Double, Int)] = []

    mutating func push(_ priority: Double, _ value: Int) {
        items.append((priority, value))
        var i = items.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard items[i].0 < items[parent].0 else { break }
            items.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop() -> (Double, Int)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < items.count, items[l].0 < items[m].0 { m = l }
                if r < items.count, items[r].0 < items[m].0 { m = r }
                if m == i { break }
                items.swapAt(i, m)
                i = m
            }
        }
        return top
    }
}
