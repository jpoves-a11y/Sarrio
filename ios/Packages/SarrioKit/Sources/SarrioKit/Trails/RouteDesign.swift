import Foundation

/// Una ruta diseñada en Sarrio, tal como se guarda para poder editarla después: sus puntos de paso
/// en orden (el primero es la salida), cómo se vuelve y el perfil de trazado.
public struct RouteDesign: Codable, Sendable, Equatable {
    public enum Ending: String, Codable, Sendable, CaseIterable {
        /// Ida y vuelta por el mismo camino.
        case sameWay
        /// Vuelta a la salida por otro camino si lo hay.
        case otherWay
        /// Sin volver: termina en el último punto.
        case none

        public var title: String {
            switch self {
            case .sameWay: "Ida y vuelta"
            case .otherWay: "Circular"
            case .none: "Solo ida"
            }
        }
    }

    /// Cómo se llega a un punto desde el anterior.
    public enum LegMode: String, Codable, Sendable {
        case trails, straight
    }

    public struct Waypoint: Codable, Sendable, Hashable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case start, summit, via, parking
        }

        public var id: UUID
        public var lat: Double
        public var lon: Double
        public var kind: Kind
        public var name: String?
        public var peakId: Int64?
        /// Altitud oficial (las cimas).
        public var ele: Double?
        /// Cómo se llega aquí desde el punto anterior (el primero no lo usa).
        public var mode: LegMode

        public init(id: UUID = UUID(), point: GeoPoint, kind: Kind, name: String? = nil, peakId: Int64? = nil,
                    ele: Double? = nil, mode: LegMode = .trails) {
            self.id = id
            lat = point.lat
            lon = point.lon
            self.kind = kind
            self.name = name
            self.peakId = peakId
            self.ele = ele
            self.mode = mode
        }

        public var point: GeoPoint {
            get { GeoPoint(lat: lat, lon: lon) }
            set { lat = newValue.lat; lon = newValue.lon }
        }

        private enum CodingKeys: String, CodingKey { case id, lat, lon, kind, name, peakId, ele, mode }

        /// Tolerante con lo que guarda el servidor (sin id o sin modo).
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
            lat = try c.decode(Double.self, forKey: .lat)
            lon = try c.decode(Double.self, forKey: .lon)
            kind = try c.decode(Kind.self, forKey: .kind)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            peakId = try c.decodeIfPresent(Int64.self, forKey: .peakId)
            ele = try c.decodeIfPresent(Double.self, forKey: .ele)
            mode = (try? c.decode(LegMode.self, forKey: .mode)) ?? .trails
        }
    }

    public var waypoints: [Waypoint]
    public var ending: Ending
    public var profile: RouteProfile

    public init(waypoints: [Waypoint] = [], ending: Ending = .otherWay, profile: RouteProfile = RouteProfile()) {
        self.waypoints = waypoints
        self.ending = ending
        self.profile = profile
    }

    /// Las cimas de la ruta, en orden.
    public var summits: [Waypoint] { waypoints.filter { $0.kind == .summit } }
}

/// La ruta calculada: sus puntos, cómo es cada tramo y dónde se llega a cada punto de paso.
public struct DesignedRoute: Sendable {
    public struct Issue: Sendable, Equatable {
        /// La etapa que llega al punto de paso `leg` (`waypoints.count`: la vuelta).
        public var leg: Int
        public var failure: TrailRouter.LegFailure
    }

    public var points: [GeoPoint] = []
    /// Un tramo por cada par de puntos seguidos.
    public var segments: [SegmentInfo] = []
    /// Altitud de los nodos de la red (nil en los tramos campo a través).
    public var elevations: [Double?] = []
    /// Índice en `points` donde se llega a cada punto de paso (el primero, 0).
    public var waypointIndices: [Int] = []
    /// Índice donde empieza la vuelta (nil sin vuelta).
    public var returnStart: Int?
    /// Etapas sin camino (van en línea recta).
    public var issues: [Issue] = []
    public var routes: [MarkedRoute] = []

    public var isEmpty: Bool { points.count < 2 }

    public var distance: Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
    }

    /// Metros por tramos que cumplen algo.
    public func meters(where condition: (SegmentInfo) -> Bool) -> Double {
        var total = 0.0
        for (i, info) in segments.enumerated() where condition(info) {
            total += Geo.distance(points[i].lat, points[i].lon, points[i + 1].lat, points[i + 1].lon)
        }
        return total
    }

    mutating func append(_ leg: TrailRouter.Leg) {
        if points.isEmpty {
            points = leg.points
            elevations = leg.elevations
            segments = leg.segments
            return
        }
        // La etapa empieza donde acabó la anterior
        points += leg.points.dropFirst()
        elevations += leg.elevations.dropFirst()
        segments += leg.segments
    }
}

/// Calcula rutas diseñadas sobre una red de senderos. Guarda las etapas ya trazadas: al mover un
/// punto solo se recalculan las dos etapas que tocan con él.
public struct RouteDesigner: Sendable {
    public let router: TrailRouter
    private var cache: [LegKey: Result<TrailRouter.Leg, TrailRouter.LegFailure>] = [:]

    struct LegKey: Hashable {
        var from: GeoPoint
        var to: GeoPoint
        var mode: RouteDesign.LegMode
        var profile: RouteProfile
        var fromRadius: Double
    }

    public init(network: TrailNetwork) { router = TrailRouter(network: network) }

    public var network: TrailNetwork { router.network }

    /// Cuántas etapas hay guardadas (para comprobar que se reutilizan).
    public var cachedLegs: Int { cache.count }

    public mutating func compute(_ design: RouteDesign) -> DesignedRoute {
        var route = DesignedRoute()
        route.routes = network.routes
        let waypoints = design.waypoints
        guard let first = waypoints.first else { return route }
        route.points = [first.point]
        route.elevations = [nil]
        route.waypointIndices = [0]
        if cache.count > 400 { cache.removeAll() }

        var used: [UInt64] = []
        for i in 1 ..< max(1, waypoints.count) {
            let from = waypoints[i - 1], to = waypoints[i]
            let leg: TrailRouter.Leg
            switch cachedLeg(from: from.point, to: to.point, mode: to.mode, profile: design.profile, fromRadius: i == 1 ? 700 : 500) {
            case let .success(found):
                leg = found
            case let .failure(failure):
                route.issues.append(.init(leg: i, failure: failure))
                leg = TrailRouter.straight(from: from.point, to: to.point, missing: true)
            }
            used += leg.edges
            route.append(leg)
            route.waypointIndices.append(route.points.count - 1)
        }

        guard waypoints.count >= 2 else { return route }
        switch design.ending {
        case .none:
            break
        case .sameWay:
            // Exactamente el mismo camino, al revés
            route.returnStart = route.points.count - 1
            let outbound = route
            route.points += outbound.points.reversed().dropFirst()
            route.elevations += outbound.elevations.reversed().dropFirst()
            route.segments += outbound.segments.reversed()
        case .otherWay:
            route.returnStart = route.points.count - 1
            let last = waypoints[waypoints.count - 1], start = waypoints[0]
            switch router.leg(from: last.point, to: start.point, profile: design.profile, fromRadius: 500, toRadius: 700,
                              penalized: Set(used)) {
            case let .success(leg):
                route.append(leg)
            case let .failure(failure):
                route.issues.append(.init(leg: waypoints.count, failure: failure))
                route.append(TrailRouter.straight(from: last.point, to: start.point, missing: true))
            }
        }
        return route
    }

    private mutating func cachedLeg(from: GeoPoint, to: GeoPoint, mode: RouteDesign.LegMode, profile: RouteProfile,
                                    fromRadius: Double) -> Result<TrailRouter.Leg, TrailRouter.LegFailure> {
        let key = LegKey(from: from, to: to, mode: mode, profile: profile, fromRadius: fromRadius)
        if let cached = cache[key] { return cached }
        let result: Result<TrailRouter.Leg, TrailRouter.LegFailure> = mode == .straight
            ? .success(TrailRouter.straight(from: from, to: to))
            : router.leg(from: from, to: to, profile: profile, fromRadius: fromRadius)
        cache[key] = result
        return result
    }
}
