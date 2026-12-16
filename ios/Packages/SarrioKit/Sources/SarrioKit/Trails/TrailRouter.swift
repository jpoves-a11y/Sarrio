import Foundation

// MARK: - Red de senderos

/// Cómo es un tramo de la ruta: el tipo de camino, su superficie, si es privado, su dificultad, si
/// está poco marcado y las rutas señalizadas por las que va.
public struct SegmentInfo: Sendable, Hashable, Codable {
    public var kind: WayKind
    public var surface: Surface
    public var access: WayAccess
    public var difficulty: TrailDifficulty?
    public var poorlyMarked: Bool
    /// Índices en `TrailNetwork.routes`.
    public var routes: [Int]
    public var name: String?
    /// Etapa sin camino: va en línea recta.
    public var missing: Bool

    public init(kind: WayKind, surface: Surface = .unknown, access: WayAccess = .open, difficulty: TrailDifficulty? = nil,
                poorlyMarked: Bool = false, routes: [Int] = [], name: String? = nil, missing: Bool = false) {
        self.kind = kind
        self.surface = surface
        self.access = access
        self.difficulty = difficulty
        self.poorlyMarked = poorlyMarked
        self.routes = routes
        self.name = name
        self.missing = missing
    }

    public static let offTrail = SegmentInfo(kind: .offTrail)
    public static let missingPath = SegmentInfo(kind: .offTrail, missing: true)
}

/// Los senderos como grafo: cada nodo de OSM con su altitud, y cada tramo con su longitud y sus atributos.
public struct TrailNetwork: Sendable {
    struct Edge: Sendable {
        var to: Int
        var length: Double
        /// Índice en `attributes`.
        var info: Int
    }

    public private(set) var coordinates: [GeoPoint] = []
    public private(set) var elevations: [Double?] = []
    /// Los atributos de cada camino (los tramos de un mismo camino los comparten).
    public private(set) var attributes: [SegmentInfo] = []
    public let routes: [MarkedRoute]
    var adjacency: [[Edge]] = []

    public var nodeCount: Int { coordinates.count }
    public var isEmpty: Bool { coordinates.isEmpty }

    /// `elevation`: la altitud de un punto (del relieve); nil si no se sabe.
    public init(data: TrailData, elevation: (_ lat: Double, _ lon: Double) -> Double?) {
        routes = data.routes
        var routesOfWay: [Int64: [Int]] = [:]
        for (index, route) in data.routes.enumerated() {
            for way in route.wayIds where !(routesOfWay[way]?.contains(index) ?? false) { routesOfWay[way, default: []].append(index) }
        }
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
        for way in data.ways {
            let info = attributes.count
            attributes.append(SegmentInfo(
                kind: way.kind, surface: way.surface, access: way.access, difficulty: way.difficulty,
                poorlyMarked: way.poorlyMarked, routes: routesOfWay[way.id] ?? [], name: way.name
            ))
            for k in 0 ..< way.nodeIds.count - 1 {
                let a = node(way.nodeIds[k], way.points[k]), b = node(way.nodeIds[k + 1], way.points[k + 1])
                guard a != b else { continue }
                let length = Geo.distance(way.points[k].lat, way.points[k].lon, way.points[k + 1].lat, way.points[k + 1].lon)
                adjacency[a].append(Edge(to: b, length: length, info: info))
                adjacency[b].append(Edge(to: a, length: length, info: info))
            }
        }
    }

    public init(ways: [TrailWay], elevation: (_ lat: Double, _ lon: Double) -> Double?) {
        self.init(data: TrailData(ways: ways), elevation: elevation)
    }

    /// Los nodos más cercanos a un punto, hasta `radius` metros, con algún tramo que el perfil permite.
    func nearest(to p: GeoPoint, radius: Double, limit: Int, profile: RouteProfile) -> [(node: Int, distance: Double)] {
        var found: [(Int, Double)] = []
        let latSpan = radius / 111_195
        for i in coordinates.indices {
            let c = coordinates[i]
            guard abs(c.lat - p.lat) <= latSpan else { continue }
            let d = Geo.distance(p.lat, p.lon, c.lat, c.lon)
            guard d <= radius, adjacency[i].contains(where: { profile.allows(attributes[$0.info]) }) else { continue }
            found.append((i, d))
        }
        return Array(found.sorted { $0.1 < $1.1 }.prefix(limit)).map { (node: $0.0, distance: $0.1) }
    }
}

// MARK: - Perfil

/// Cómo se quiere trazar: hasta qué dificultad, y qué evitar o preferir.
public struct RouteProfile: Codable, Sendable, Hashable {
    /// Lo más difícil que se acepta (por defecto T4: alpinismo con pasos de manos).
    public var maxDifficulty: TrailDifficulty
    /// Las carreteras cuentan como 1,6 veces más largas.
    public var avoidRoads: Bool
    /// Las rutas señalizadas (GR, PR, SL) cuentan como un 15 % más cortas.
    public var preferMarked: Bool
    /// Los caminos privados cuentan como 10 veces más largos (por defecto se pasa por ellos y se avisa).
    public var avoidPrivate: Bool

    public init(maxDifficulty: TrailDifficulty = .t4, avoidRoads: Bool = true, preferMarked: Bool = true, avoidPrivate: Bool = false) {
        self.maxDifficulty = maxDifficulty
        self.avoidRoads = avoidRoads
        self.preferMarked = preferMarked
        self.avoidPrivate = avoidPrivate
    }

    func allows(_ info: SegmentInfo) -> Bool {
        (info.difficulty ?? .t1) <= maxDifficulty
    }

    /// Cuánto más lento (o más «caro») es un tramo que un sendero normal.
    func factor(_ info: SegmentInfo) -> Double {
        var f: Double
        switch info.kind {
        case .path, .offTrail: f = 1.0
        case .track: f = 1.05
        case .steps: f = 1.15
        case .lane: f = 1.25
        case .road: f = avoidRoads ? 2.1 : 1.3
        case .viaFerrata: f = 1.4
        }
        if preferMarked, !info.routes.isEmpty { f *= 0.85 }
        if info.poorlyMarked { f *= 1.1 }
        if avoidPrivate, info.access == .restricted { f *= 10 }
        return f
    }

    /// El factor más bajo posible (para que la cota de A* no se pase).
    var minimumFactor: Double { preferMarked ? 0.85 : 1.0 }
}

// MARK: - Trazado

/// Traza etapas a pie por los senderos: la más rápida según la fórmula de Tobler (la velocidad cae
/// con la pendiente, de subida y de bajada), con el perfil elegido. Los primeros y últimos metros
/// hasta el sendero más cercano se hacen campo a través.
public struct TrailRouter: Sendable {
    public enum LegFailure: Error, Equatable, Sendable {
        /// No hay ningún sendero cerca del punto de salida de la etapa.
        case fromTooFar
        /// No hay ningún sendero cerca del destino.
        case toTooFar
        /// Hay senderos, pero no se unen.
        case unreachable
    }

    /// Una etapa: sus puntos, cómo es cada tramo, la altitud de los nodos y los tramos de la red que usa.
    public struct Leg: Sendable {
        public var points: [GeoPoint]
        public var segments: [SegmentInfo]
        public var elevations: [Double?]
        /// Tramos de la red (para no repetirlos al volver por otro camino).
        var edges: [UInt64]
    }

    /// Velocidad máxima de la fórmula de Tobler (6 km/h, bajando un 5 %).
    static let maxSpeed = 6_000.0 / 3_600
    /// Campo a través se va despacio.
    static let offTrailSpeed = 2_000.0 / 3_600

    public let network: TrailNetwork

    public init(network: TrailNetwork) { self.network = network }

    /// Una etapa de `from` a `to` por los senderos. `penalized`: tramos que cuentan el triple.
    public func leg(from: GeoPoint, to: GeoPoint, profile: RouteProfile, fromRadius: Double = 700, toRadius: Double = 500,
                    penalized: Set<UInt64> = []) -> Result<Leg, LegFailure> {
        let starts = network.nearest(to: from, radius: fromRadius, limit: 8, profile: profile)
        guard !starts.isEmpty else { return .failure(.fromTooFar) }
        let goals = network.nearest(to: to, radius: toRadius, limit: 8, profile: profile)
        guard !goals.isEmpty else { return .failure(.toTooFar) }
        guard let path = search(from: starts, to: goals, target: to, profile: profile, penalized: penalized) else {
            return .failure(.unreachable)
        }

        var points = [from], segments: [SegmentInfo] = [], elevations: [Double?] = [nil], edges: [UInt64] = []
        func add(_ p: GeoPoint, _ info: SegmentInfo, _ elevation: Double?) {
            if Geo.distance(points[points.count - 1].lat, points[points.count - 1].lon, p.lat, p.lon) < 0.5 { return }
            points.append(p)
            segments.append(info)
            elevations.append(elevation)
        }
        let first = path.nodes[0]
        add(network.coordinates[first], .offTrail, network.elevations[first])
        for (k, node) in path.nodes.enumerated().dropFirst() {
            add(network.coordinates[node], network.attributes[path.infos[k]], network.elevations[node])
            edges.append(Self.key(path.nodes[k - 1], node))
        }
        add(to, .offTrail, nil)
        return .success(Leg(points: points, segments: segments, elevations: elevations, edges: edges))
    }

    /// Una etapa en línea recta (campo a través, o sin camino).
    public static func straight(from: GeoPoint, to: GeoPoint, missing: Bool = false) -> Leg {
        Leg(points: [from, to], segments: [missing ? .missingPath : .offTrail], elevations: [nil, nil], edges: [])
    }

    // MARK: A*

    struct Path {
        var nodes: [Int]
        /// El atributo del tramo por el que se llega a cada nodo (el primero, sin usar).
        var infos: [Int]
    }

    /// A* desde varios nodos de salida (con su tramo campo a través) hasta cualquiera de los nodos
    /// cercanos al destino. El destino es un nodo virtual al que se llega campo a través.
    func search(from starts: [(node: Int, distance: Double)], to goals: [(node: Int, distance: Double)], target: GeoPoint,
                profile: RouteProfile, penalized: Set<UInt64>) -> Path? {
        let n = network.nodeCount
        let finish = n
        let goalDistance = Dictionary(goals.map { ($0.node, $0.distance) }, uniquingKeysWith: min)
        let reach = goals.map(\.distance).max() ?? 0
        let fastest = Self.maxSpeed / profile.minimumFactor
        var cost = [Double](repeating: .infinity, count: n + 1)
        var previous = [Int](repeating: -1, count: n + 1)
        var arrival = [Int](repeating: -1, count: n)
        var heap = MinHeap()

        func heuristic(_ i: Int) -> Double {
            guard i < n else { return 0 }
            let c = network.coordinates[i]
            return max(0, Geo.distance(c.lat, c.lon, target.lat, target.lon) - reach) / fastest
        }

        for s in starts {
            let g = s.distance / Self.offTrailSpeed
            if g < cost[s.node] {
                cost[s.node] = g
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
            for edge in network.adjacency[u] {
                let info = network.attributes[edge.info]
                guard profile.allows(info) else { continue }
                var t = time(from: u, to: edge.to, length: edge.length) * profile.factor(info)
                if !penalized.isEmpty, penalized.contains(Self.key(u, edge.to)) { t *= 3 }
                let g = cost[u] + t
                if g < cost[edge.to] {
                    cost[edge.to] = g
                    previous[edge.to] = u
                    arrival[edge.to] = edge.info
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
        return Path(nodes: nodes, infos: nodes.map { arrival[$0] })
    }

    // MARK: Tiempos hacia un punto (para ordenar las salidas)

    /// Segundos andando desde cada nodo hasta `target` (Dijkstra hacia atrás desde los nodos cercanos
    /// al destino), hasta `limit` segundos.
    func timesToward(_ target: GeoPoint, profile: RouteProfile, radius: Double = 500, limit: Double = 6 * 3_600) -> [Int: Double] {
        let goals = network.nearest(to: target, radius: radius, limit: 8, profile: profile)
        var cost: [Int: Double] = [:]
        var heap = MinHeap()
        for g in goals {
            let c = g.distance / Self.offTrailSpeed
            if c < cost[g.node] ?? .infinity {
                cost[g.node] = c
                heap.push(c, g.node)
            }
        }
        while let (c, u) = heap.pop() {
            if c > cost[u] ?? .infinity { continue }
            if c > limit { break }
            for edge in network.adjacency[u] {
                let info = network.attributes[edge.info]
                guard profile.allows(info) else { continue }
                // Se anda de `edge.to` hacia `u` (hacia el destino)
                let t = time(from: edge.to, to: u, length: edge.length) * profile.factor(info)
                let g = c + t
                if g < cost[edge.to] ?? .infinity {
                    cost[edge.to] = g
                    heap.push(g, edge.to)
                }
            }
        }
        return cost
    }

    // MARK: Tiempos

    /// Segundos para recorrer un tramo: Tobler con la pendiente (si se sabe la altitud de los dos extremos).
    func time(from a: Int, to b: Int, length: Double) -> Double {
        var slope = 0.0
        if length > 1, let ea = network.elevations[a], let eb = network.elevations[b] {
            slope = max(-1, min(1, (eb - ea) / length))
        }
        return length / Self.toblerSpeed(slope: slope)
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

/// Montículo binario mínimo (prioridad, nodo).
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
