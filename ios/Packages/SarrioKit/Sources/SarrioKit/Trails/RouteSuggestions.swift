import Foundation

/// Ideas para mejorar una ruta: desde dónde salir, cimas que quedan cerca, otra vuelta y cómo
/// evitar los caminos privados.
public enum RouteSuggestions {
    // MARK: Salidas

    public struct Start: Sendable, Identifiable {
        public var place: TrailPlace
        /// Tiempo MIDE andando hasta el destino.
        public var duration: TimeInterval
        public var distance: Double
        public var gain: Double
        public var id: String { place.id }
    }

    /// Los mejores sitios para salir hacia `target` (aparcamientos e inicios de sendero de la zona),
    /// ordenados por el tiempo andando hasta allí: un solo cálculo hacia atrás desde el destino por
    /// toda la red, y la etapa de verdad solo para los mejores.
    public static func starts(toward target: GeoPoint, places: [TrailPlace], router: TrailRouter, profile: RouteProfile,
                              limit: Int = 3) -> [Start] {
        let times = router.timesToward(target, profile: profile)
        guard !times.isEmpty else { return [] }
        var candidates: [(place: TrailPlace, time: Double)] = []
        for place in places where place.kind.isStart {
            let near = router.network.nearest(to: place.point, radius: 300, limit: 4, profile: profile)
            let best = near.compactMap { n in times[n.node].map { $0 + n.distance / TrailRouter.offTrailSpeed } }.min()
            if let best { candidates.append((place, best)) }
        }
        candidates.sort { $0.time < $1.time }
        // Un aparcamiento puede venir dos veces (como punto y como área): uno por sitio
        var picked: [TrailPlace] = []
        for c in candidates where !picked.contains(where: { Geo.distance($0.point.lat, $0.point.lon, c.place.point.lat, c.place.point.lon) < 150 }) {
            picked.append(c.place)
            if picked.count == limit { break }
        }
        return picked.map { place in
            guard case let .success(leg) = router.leg(from: place.point, to: target, profile: profile, fromRadius: 300) else {
                let d = Geo.distance(place.point.lat, place.point.lon, target.lat, target.lon)
                return Start(place: place, duration: d / TrailRouter.offTrailSpeed, distance: d, gain: 0)
            }
            let track = zip(leg.points, leg.elevations).map { TrackPoint(latitude: $0.lat, longitude: $0.lon, elevation: $1) }
            let estimate = RouteEstimate(points: track)
            return Start(place: place, duration: estimate.duration, distance: estimate.distance, gain: estimate.elevationGain)
        }
    }

    // MARK: Cimas cerca

    public struct NearbyPeak: Sendable, Identifiable {
        public var peak: Peak
        /// Metros desde la ruta.
        public var distance: Double
        /// Dónde meterla en `RouteDesign.waypoints` para pasar por ella en orden.
        public var insertAt: Int
        public var id: Int64 { peak.id }
    }

    /// Picos a menos de `within` metros de la ruta que no están en ella (los que la ruta ya pisa no).
    public static func nearbyPeaks(_ peaks: [Peak], route: DesignedRoute, excluding: Set<Int64>, within: Double = 400,
                                   limit: Int = 3) -> [NearbyPeak] {
        guard route.points.count >= 2 else { return [] }
        let outboundEnd = route.returnStart ?? route.points.count - 1
        var result: [NearbyPeak] = []
        for peak in peaks where !excluding.contains(peak.id) {
            var best = (distance: Double.infinity, segment: 0)
            for i in 0 ..< route.points.count - 1 {
                let d = distanceToSegment(GeoPoint(lat: peak.lat, lon: peak.lon), route.points[i], route.points[i + 1])
                if d < best.distance { best = (d, i) }
            }
            guard best.distance <= within, best.distance > 40 else { continue }
            let insertAt: Int
            if best.segment >= outboundEnd {
                insertAt = route.waypointIndices.count
            } else {
                insertAt = route.waypointIndices.firstIndex { $0 > best.segment } ?? route.waypointIndices.count
            }
            result.append(NearbyPeak(peak: peak, distance: best.distance, insertAt: max(1, insertAt)))
        }
        return Array(result.sorted { ($0.peak.ele ?? 0) > ($1.peak.ele ?? 0) }.prefix(limit))
    }

    // MARK: Alternativas

    public enum Alternative: Sendable, Equatable {
        /// Volver por otro camino (metros de más, o de menos si es negativo).
        case otherWayBack(extra: Double)
        /// Sin pasar por caminos privados (metros de más).
        case avoidPrivate(extra: Double)
    }

    /// Variantes de la ruta que merece la pena proponer.
    public static func alternatives(for design: RouteDesign, route: DesignedRoute,
                                    designer: inout RouteDesigner) -> [Alternative] {
        guard design.waypoints.count >= 2, route.issues.isEmpty else { return [] }
        var found: [Alternative] = []

        if design.ending == .sameWay, let returnStart = route.returnStart {
            var variant = design
            variant.ending = .otherWay
            let other = designer.compute(variant)
            if other.issues.isEmpty, let otherStart = other.returnStart {
                let outbound = Array(route.points[...returnStart])
                let back = Array(other.points[otherStart...])
                let shared = back.filter { p in outbound.contains { Geo.distance($0.lat, $0.lon, p.lat, p.lon) < 15 } }.count
                if Double(shared) < 0.6 * Double(back.count) {
                    found.append(.otherWayBack(extra: other.distance - route.distance))
                }
            }
        }

        let privateNow = route.meters { $0.access == .restricted }
        if !design.profile.avoidPrivate, privateNow >= 10 {
            var variant = design
            variant.profile.avoidPrivate = true
            let other = designer.compute(variant)
            let privateThen = other.meters { $0.access == .restricted }
            if other.issues.isEmpty, privateThen < privateNow - 10 {
                found.append(.avoidPrivate(extra: other.distance - route.distance))
            }
        }
        return found
    }

    // MARK: Rutas señalizadas

    public struct NearbyRoute: Sendable, Identifiable {
        public var route: MarkedRoute
        public var line: [GeoPoint]
        public var length: Double
        /// Metros desde el punto de interés hasta la ruta.
        public var distance: Double
        public var id: Int64 { route.id }
    }

    /// Las rutas señalizadas que pasan cerca de un punto (la salida o la primera cima).
    public static func markedRoutes(near point: GeoPoint, data: TrailData, within: Double = 2_000, limit: Int = 4) -> [NearbyRoute] {
        var result: [NearbyRoute] = []
        for route in data.routes {
            let line = route.chained(data.ways)
            guard line.count >= 2 else { continue }
            let distance = line.map { Geo.distance($0.lat, $0.lon, point.lat, point.lon) }.min() ?? .infinity
            guard distance <= within else { continue }
            let length = zip(line, line.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
            result.append(NearbyRoute(route: route, line: line, length: length, distance: distance))
        }
        return Array(result.sorted { $0.distance < $1.distance }.prefix(limit))
    }

    /// Distancia de un punto a un tramo (en un plano local, sobra para unos cientos de metros).
    static func distanceToSegment(_ p: GeoPoint, _ a: GeoPoint, _ b: GeoPoint) -> Double {
        let k = cos(p.lat * .pi / 180)
        let ax = (a.lon - p.lon) * k * 111_195, ay = (a.lat - p.lat) * 111_195
        let bx = (b.lon - p.lon) * k * 111_195, by = (b.lat - p.lat) * 111_195
        let dx = bx - ax, dy = by - ay
        let length2 = dx * dx + dy * dy
        let t = length2 > 0 ? min(1, max(0, -(ax * dx + ay * dy) / length2)) : 0
        let x = ax + t * dx, y = ay + t * dy
        return (x * x + y * y).squareRoot()
    }
}

extension RouteDesign {
    /// Un diseño que sigue una ruta señalizada: sale de su principio, pasa por un punto cada
    /// `spacing` metros (para que el trazado no se salga de ella) y acaba en su final.
    public static func following(_ line: [GeoPoint], name: String?, spacing: Double = 1_500, profile: RouteProfile = RouteProfile()) -> RouteDesign {
        guard let first = line.first else { return RouteDesign(profile: profile) }
        var waypoints = [Waypoint(point: first, kind: .start, name: name)]
        var sinceLast = 0.0
        for (a, b) in zip(line, line.dropFirst()) {
            let d = Geo.distance(a.lat, a.lon, b.lat, b.lon)
            sinceLast += d
            if sinceLast >= spacing {
                waypoints.append(Waypoint(point: b, kind: .via))
                sinceLast = 0
            }
        }
        if let last = line.last, sinceLast > 50 { waypoints.append(Waypoint(point: last, kind: .via)) }
        // Si acaba donde empieza, es circular de por sí
        return RouteDesign(waypoints: waypoints, ending: .none, profile: profile)
    }
}
