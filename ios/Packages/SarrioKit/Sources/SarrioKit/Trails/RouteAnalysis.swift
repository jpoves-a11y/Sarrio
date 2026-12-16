import Foundation

/// Textos cortos para distancias y tiempos («350 m», «1,2 km», «5 h 20 min»).
public enum RouteFormat {
    public static func distance(_ meters: Double) -> String {
        if meters < 1_000 { return "\(Int((meters / 10).rounded()) * 10) m" }
        let km = meters / 1_000
        return km < 100 ? String(format: "%.1f km", km).replacingOccurrences(of: ".", with: ",") : "\(Int(km.rounded())) km"
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// Un aviso sobre la ruta, del más importante al menos.
public enum RouteWarning: Sendable, Hashable {
    /// Etapas sin camino: van en línea recta.
    case missingPath(count: Int)
    /// Tramos de alpinismo (T4 o más).
    case alpine(TrailDifficulty, meters: Double)
    /// Caminos privados o con el paso prohibido.
    case privateWay(meters: Double, names: [String])
    case offTrail(meters: Double)
    case poorlyMarked(meters: Double)
    case roads(meters: Double)
    case long(TimeInterval)
    case noWater

    public var title: String {
        switch self {
        case let .missingPath(count):
            return count == 1 ? "Un tramo no tiene camino: va en línea recta. Mueve el punto o revísalo."
                : "\(count) tramos no tienen camino: van en línea recta. Mueve los puntos o revísalos."
        case let .alpine(difficulty, meters):
            return "\(RouteFormat.distance(meters)) de \(difficulty.code) o más: \(difficulty.title.lowercased())."
        case let .privateWay(meters, names):
            let which = names.isEmpty ? "" : " (\(names.joined(separator: ", ")))"
            return "Pasa \(RouteFormat.distance(meters)) por caminos privados\(which). Puede que no se pueda pasar."
        case let .offTrail(meters):
            return "\(RouteFormat.distance(meters)) campo a través, sin sendero."
        case let .poorlyMarked(meters):
            return "\(RouteFormat.distance(meters)) de sendero poco marcado."
        case let .roads(meters):
            return "\(RouteFormat.distance(meters)) por carretera."
        case let .long(seconds):
            return "Jornada larga: unas \(RouteFormat.duration(seconds)) de marcha, sin paradas."
        case .noWater:
            return "No hay fuentes en la ruta según OpenStreetMap: lleva agua de sobra."
        }
    }

    /// Icono de SF Symbols.
    public var icon: String {
        switch self {
        case .missingPath: "exclamationmark.triangle"
        case .alpine: "figure.climbing"
        case .privateWay: "hand.raised"
        case .offTrail: "figure.hiking"
        case .poorlyMarked: "eye.slash"
        case .roads: "road.lanes"
        case .long: "clock"
        case .noWater: "drop"
        }
    }
}

/// Un sitio útil junto a la ruta, con el punto kilométrico.
public struct PlaceOnRoute: Sendable, Identifiable {
    public var place: TrailPlace
    /// Metros desde la salida.
    public var along: Double
    /// Metros desde la ruta.
    public var offset: Double
    public var id: String { place.id }
}

/// Lo que se guarda con la ruta (en el servidor) para enseñar su ficha sin volver a calcularla.
public struct RouteStats: Codable, Sendable, Hashable {
    public struct Place: Codable, Sendable, Hashable {
        public var kind: String
        public var name: String?
        public var km: Double
    }

    public var distance: Double
    public var gain: Double
    public var loss: Double
    public var minElevation: Double?
    public var maxElevation: Double?
    public var duration: Double
    /// Metros por `WayKind.rawValue`.
    public var kinds: [String: Double]
    /// Metros por `Surface.rawValue`.
    public var surfaces: [String: Double]
    /// Metros por dificultad («T1»…«T6», «none»).
    public var difficulties: [String: Double]
    /// Metros por pendiente (`flat`, `easy`, `moderate`, `hard`, `veryHard`).
    public var slopes: [String: Double]
    public var privateMeters: Double
    public var offTrailMeters: Double
    public var roadMeters: Double
    public var poorlyMarkedMeters: Double
    /// Metros por ruta señalizada («GR 11» → 3.400).
    public var markedRoutes: [String: Double]
    public var warnings: [String]
    public var places: [Place]
    /// Cómo se vuelve (`RouteDesign.Ending`) y el perfil de trazado: para reabrir el diseño tal cual.
    public var ending: String? = nil
    public var profile: RouteProfile? = nil
}

/// Todo lo que se sabe de una ruta diseñada: cifras, repartos, avisos y sitios útiles en el camino.
public struct RouteAnalysis: Sendable {
    public struct Share<Key: Hashable & Sendable>: Sendable {
        public var key: Key
        public var meters: Double
    }

    /// La ruta cada 25 m con la altitud del relieve (y la oficial en las cimas): para el perfil y para guardarla.
    public var track: [TrackPoint]
    /// Cómo es cada tramo de `track`.
    public var trackSegments: [SegmentInfo]
    public var distance: Double
    public var gain: Double
    public var loss: Double
    public var minElevation: Double?
    public var maxElevation: Double?
    /// Tiempo MIDE, sin paradas.
    public var duration: TimeInterval
    /// Tiempo y distancia desde la salida hasta cada punto de paso.
    public var waypointTimes: [TimeInterval]
    public var waypointDistances: [Double]
    public var kinds: [Share<WayKind>]
    public var surfaces: [Share<Surface>]
    /// Por dificultad (nil: el camino no lo indica).
    public var difficulties: [Share<TrailDifficulty?>]
    public var slopes: ActivityAnalysis.SlopeBuckets
    /// El tramo más empinado.
    public var steepest: ActivityAnalysis.Slope?
    public var privateMeters: Double
    public var privateNames: [String]
    public var offTrailMeters: Double
    public var missingMeters: Double
    public var roadMeters: Double
    public var poorlyMarkedMeters: Double
    /// Metros por ruta señalizada (índice en `routes`).
    public var markedRoutes: [Share<Int>]
    public var routes: [MarkedRoute]
    public var places: [PlaceOnRoute]
    public var warnings: [RouteWarning]

    public init(route: DesignedRoute, waypoints: [RouteDesign.Waypoint], places: [TrailPlace],
                elevation: (_ lat: Double, _ lon: Double) -> Double?) {
        routes = route.routes
        // 1. Cada 25 m, con lo que es cada tramo
        var dense: [GeoPoint] = route.points.first.map { [$0] } ?? []
        var info: [SegmentInfo] = []
        var index: [Int] = [0]
        for (i, segment) in route.segments.enumerated() {
            let a = route.points[i], b = route.points[i + 1]
            let d = Geo.distance(a.lat, a.lon, b.lat, b.lon)
            let steps = max(1, Int((d / 25 - 1e-3).rounded(.up)))
            for k in 1 ... steps {
                let t = Double(k) / Double(steps)
                dense.append(GeoPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t))
                info.append(segment)
            }
            index.append(dense.count - 1)
        }
        var heights = dense.map { elevation($0.lat, $0.lon) }
        // La altitud oficial en las cimas (el relieve de 30 m las rebaja)
        for (k, waypoint) in waypoints.enumerated() where k < route.waypointIndices.count {
            if let ele = waypoint.ele, route.waypointIndices[k] < index.count { heights[index[route.waypointIndices[k]]] = ele }
        }
        track = zip(dense, heights).map { TrackPoint(latitude: $0.lat, longitude: $0.lon, elevation: $1) }
        trackSegments = info

        // 2. Cifras
        let estimate = RouteEstimate(points: track)
        distance = estimate.distance
        gain = estimate.elevationGain
        loss = estimate.elevationLoss
        duration = estimate.duration
        let known = heights.compactMap { $0 }
        minElevation = known.min()
        maxElevation = known.max()
        let cumulative = RouteEstimate.cumulative(track, threshold: 3)
        var times: [TimeInterval] = [], distances: [Double] = []
        for waypointIndex in route.waypointIndices where waypointIndex < index.count {
            let i = index[waypointIndex]
            guard i < cumulative.distance.count else { continue }
            times.append(RouteEstimate.mide(distance: cumulative.distance[i], gain: cumulative.gain[i], loss: cumulative.loss[i]))
            distances.append(cumulative.distance[i])
        }
        waypointTimes = times
        waypointDistances = distances

        // 3. Repartos
        var byKind: [WayKind: Double] = [:], bySurface: [Surface: Double] = [:], byDifficulty: [TrailDifficulty?: Double] = [:]
        var byRoute: [Int: Double] = [:]
        var privateM = 0.0, offTrail = 0.0, missing = 0.0, road = 0.0, poorly = 0.0, alpine = 0.0
        var names: [String] = []
        for (k, segment) in info.enumerated() {
            let m = Geo.distance(dense[k].lat, dense[k].lon, dense[k + 1].lat, dense[k + 1].lon)
            byKind[segment.kind, default: 0] += m
            if segment.kind != .offTrail {
                bySurface[segment.surface, default: 0] += m
                byDifficulty[segment.difficulty, default: 0] += m
            }
            for r in segment.routes { byRoute[r, default: 0] += m }
            if segment.access == .restricted {
                privateM += m
                if let name = segment.name, !names.contains(name) { names.append(name) }
            }
            if segment.kind == .offTrail { if segment.missing { missing += m } else { offTrail += m } }
            if segment.kind == .road { road += m }
            if segment.poorlyMarked { poorly += m }
            if (segment.difficulty ?? .t1) >= .t4 { alpine += m }
        }
        kinds = byKind.map { Share(key: $0.key, meters: $0.value) }.sorted { $0.meters > $1.meters }
        surfaces = bySurface.map { Share(key: $0.key, meters: $0.value) }.sorted { $0.meters > $1.meters }
        difficulties = byDifficulty.map { Share(key: $0.key, meters: $0.value) }.sorted {
            ($0.key?.rawValue ?? 0) < ($1.key?.rawValue ?? 0)
        }
        markedRoutes = byRoute.map { Share(key: $0.key, meters: $0.value) }.sorted { $0.meters > $1.meters }
        privateMeters = privateM
        privateNames = Array(names.prefix(2))
        offTrailMeters = offTrail
        missingMeters = missing
        roadMeters = road
        poorlyMarkedMeters = poorly

        let slopeAnalysis = ActivityAnalysis(points: track)
        slopes = slopeAnalysis.buckets
        steepest = slopeAnalysis.hardest

        // 4. Sitios útiles a menos de 150 m (el primer paso por ellos)
        var onRoute: [PlaceOnRoute] = []
        for place in places where !place.kind.isStart {
            var best: (offset: Double, i: Int)?
            for (i, p) in dense.enumerated() {
                let d = Geo.distance(p.lat, p.lon, place.point.lat, place.point.lon)
                if d <= 150, d < (best?.offset ?? .infinity) - 10 { best = (d, i) }
            }
            if let best, best.i < cumulative.distance.count {
                onRoute.append(PlaceOnRoute(place: place, along: cumulative.distance[best.i], offset: best.offset))
            }
        }
        self.places = onRoute.sorted { $0.along < $1.along }

        // 5. Avisos
        var warnings: [RouteWarning] = []
        if !route.issues.isEmpty { warnings.append(.missingPath(count: route.issues.count)) }
        if let hardest = byDifficulty.keys.compactMap({ $0 }).max(), hardest >= .t4 { warnings.append(.alpine(hardest, meters: alpine)) }
        if privateM >= 10 { warnings.append(.privateWay(meters: privateM, names: privateNames)) }
        if offTrail > 100 { warnings.append(.offTrail(meters: offTrail)) }
        if poorly > 300 { warnings.append(.poorlyMarked(meters: poorly)) }
        if road > 500 { warnings.append(.roads(meters: road)) }
        if duration > 8 * 3_600 { warnings.append(.long(duration)) }
        if duration > 4 * 3_600, !onRoute.contains(where: { $0.place.kind == .water }) { warnings.append(.noWater) }
        self.warnings = warnings
    }

    /// El resumen que se guarda con la ruta.
    public var stats: RouteStats {
        RouteStats(
            distance: distance.rounded(),
            gain: gain.rounded(),
            loss: loss.rounded(),
            minElevation: minElevation?.rounded(),
            maxElevation: maxElevation?.rounded(),
            duration: duration.rounded(),
            kinds: Dictionary(kinds.map { ($0.key.rawValue, $0.meters.rounded()) }, uniquingKeysWith: +),
            surfaces: Dictionary(surfaces.map { ($0.key.rawValue, $0.meters.rounded()) }, uniquingKeysWith: +),
            difficulties: Dictionary(difficulties.map { ($0.key?.code ?? "none", $0.meters.rounded()) }, uniquingKeysWith: +),
            slopes: [
                "flat": slopes.flat.rounded(), "easy": slopes.easy.rounded(), "moderate": slopes.moderate.rounded(),
                "hard": slopes.hard.rounded(), "veryHard": slopes.veryHard.rounded(),
            ],
            privateMeters: privateMeters.rounded(),
            offTrailMeters: (offTrailMeters + missingMeters).rounded(),
            roadMeters: roadMeters.rounded(),
            poorlyMarkedMeters: poorlyMarkedMeters.rounded(),
            markedRoutes: Dictionary(markedRoutes.compactMap { share in
                routes.indices.contains(share.key) ? (routes[share.key].label, share.meters.rounded()) : nil
            }, uniquingKeysWith: +),
            warnings: warnings.map(\.title),
            places: places.prefix(20).map { RouteStats.Place(kind: $0.place.kind.rawValue, name: $0.place.name, km: ($0.along / 100).rounded() / 10) }
        )
    }
}
