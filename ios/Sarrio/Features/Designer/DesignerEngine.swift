import Foundation
import SarrioKit

/// Lo que se dibuja de la red de senderos de la zona, por capas.
struct TrailOverlay: Sendable {
    enum Layer: String, CaseIterable, Sendable {
        case marked, path, track, lane, restricted
    }

    var lines: [Layer: [[GeoPoint]]]
    var places: [TrailPlace]
}

/// Lo que se está haciendo al cargar una zona, para la tarjeta de progreso.
enum DesignerLoading: Sendable, Equatable {
    case starting
    case trails(TrailDownloadProgress)
    case relief(done: Int, total: Int)
    case network
}

/// El resultado de calcular un diseño: la ruta, su análisis y las ideas para mejorarla.
struct DesignResult: Sendable {
    var route: DesignedRoute
    var analysis: RouteAnalysis
    var alternatives: [RouteSuggestions.Alternative]
    var nearbyPeaks: [RouteSuggestions.NearbyPeak]
}

/// Una ruta sugerida hasta el destino, con su análisis (tiempo, desnivel, dificultad y rutas señalizadas).
struct ApproachOption: Sendable, Identifiable {
    var approach: RouteSuggestions.Approach
    var analysis: RouteAnalysis
    var id: String { approach.id }
}

/// Descarga la zona (senderos y relieve), monta la red y calcula los diseños fuera del hilo
/// principal. Guarda las etapas ya trazadas: editar un punto solo recalcula lo que toca.
actor DesignerEngine {
    struct Bounds: Sendable, Equatable {
        var south: Double, west: Double, north: Double, east: Double

        func contains(_ p: GeoPoint, margin: Double) -> Bool {
            let dLat = margin / 111_195, dLon = margin / (111_195 * max(0.2, cos(p.lat * .pi / 180)))
            return p.lat >= south + dLat && p.lat <= north - dLat && p.lon >= west + dLon && p.lon <= east - dLon
        }

        func union(_ other: Bounds) -> Bounds {
            Bounds(south: min(south, other.south), west: min(west, other.west), north: max(north, other.north), east: max(east, other.east))
        }

        var span: Double { max(north - south, east - west) }
        var center: GeoPoint { GeoPoint(lat: (south + north) / 2, lon: (west + east) / 2) }

        /// La caja de unos puntos con `margin` metros alrededor.
        static func around(_ points: [GeoPoint], margin: Double) -> Bounds? {
            guard let first = points.first else { return nil }
            var b = Bounds(south: first.lat, west: first.lon, north: first.lat, east: first.lon)
            for p in points { b = b.union(Bounds(south: p.lat, west: p.lon, north: p.lat, east: p.lon)) }
            let dLat = margin / 111_195, dLon = margin / (111_195 * max(0.2, cos(first.lat * .pi / 180)))
            return Bounds(south: b.south - dLat, west: b.west - dLon, north: b.north + dLat, east: b.east + dLon)
        }
    }

    private var data = TrailData(ways: [])
    private var terrain = ElevationModel.empty
    private var designer: RouteDesigner?
    private(set) var bounds: Bounds?

    var isReady: Bool { designer != nil }

    func covers(_ points: [GeoPoint], margin: Double) -> Bool {
        guard let bounds, designer != nil else { return false }
        return points.allSatisfy { bounds.contains($0, margin: margin) }
    }

    /// Descarga y monta la zona. `phase` cuenta lo que se está haciendo (llega desde cualquier hilo).
    func load(_ area: Bounds, phase: @escaping @Sendable (DesignerLoading) -> Void) async throws -> TrailOverlay {
        let box = TrailBox(south: area.south, west: area.west, north: area.north, east: area.east)
        // Los senderos llegan por teselas enteras: la zona cargada es la de las teselas, y se sabe antes
        // de pedirla, así que el relieve se baja a la vez que los senderos
        let tiles = TrailTile.covering(box).map(\.box)
        let loaded = tiles.dropFirst().reduce(tiles.first ?? box) { $0.union($1) }
        let snapped = Bounds(south: loaded.south, west: loaded.west, north: loaded.north, east: loaded.east)
        let center = snapped.center
        let radius = Geo.distance(snapped.south, snapped.west, snapped.north, snapped.east) / 2 + 500
        // Mientras llegan los senderos se enseña su progreso; después, el del relieve (que suele estar ya)
        let relief = ReliefProgress()
        async let terrain = TerrainTileStore.model(around: center.lat, lon: center.lon, radius: radius) { done, total in
            if relief.update(done: done, total: total) { phase(.relief(done: done, total: total)) }
        }
        let data = try await TrailDataService.trails(in: box) { phase(.trails($0)) }
        let counts = relief.trailsFinished()
        phase(.relief(done: counts.done, total: counts.total))
        let model = await terrain
        phase(.network)
        let network = TrailNetwork(data: data) { model.elevation(lat: $0, lon: $1) }
        self.data = data
        self.terrain = model
        designer = RouteDesigner(network: network)
        bounds = snapped
        return Self.overlay(data)
    }

    func compute(_ design: RouteDesign, peaks: [Peak]) -> DesignResult? {
        guard var designer else { return nil }
        let route = designer.compute(design)
        let terrain = self.terrain
        let analysis = RouteAnalysis(route: route, waypoints: design.waypoints, places: data.places) {
            terrain.elevation(lat: $0, lon: $1)
        }
        let alternatives = RouteSuggestions.alternatives(for: design, route: route, designer: &designer)
        self.designer = designer
        let chosen = Set(design.waypoints.compactMap(\.peakId))
        let nearby = RouteSuggestions.nearbyPeaks(peaks, route: route, excluding: chosen)
        return DesignResult(route: route, analysis: analysis, alternatives: alternatives, nearbyPeaks: nearby)
    }

    /// Hasta tres rutas al destino desde las salidas de la zona, distintas entre sí.
    func approaches(to destination: RouteDesign.Waypoint, profile: RouteProfile) -> [ApproachOption] {
        guard var designer else { return [] }
        let found = RouteSuggestions.approaches(to: destination, places: data.places, designer: &designer, profile: profile)
        self.designer = designer
        let terrain = self.terrain
        let places = data.places
        return found.map { approach in
            let analysis = RouteAnalysis(route: approach.route, waypoints: approach.design.waypoints, places: places) {
                terrain.elevation(lat: $0, lon: $1)
            }
            return ApproachOption(approach: approach, analysis: analysis)
        }
    }

    /// Las mejores salidas hacia un punto (la primera cima).
    func starts(toward target: GeoPoint, profile: RouteProfile) -> [RouteSuggestions.Start] {
        guard let designer else { return [] }
        return RouteSuggestions.starts(toward: target, places: data.places, router: designer.router, profile: profile)
    }

    /// Las rutas señalizadas que pasan cerca.
    func markedRoutes(near point: GeoPoint) -> [RouteSuggestions.NearbyRoute] {
        RouteSuggestions.markedRoutes(near: point, data: data)
    }

    /// La red por capas para el mapa (los privados y las rutas señalizadas, aparte).
    private static func overlay(_ data: TrailData) -> TrailOverlay {
        let marked = Set(data.routes.flatMap(\.wayIds))
        var lines: [TrailOverlay.Layer: [[GeoPoint]]] = [:]
        for way in data.ways {
            let layer: TrailOverlay.Layer
            switch way.kind {
            case .track: layer = .track
            case .lane, .road: layer = .lane
            default: layer = .path
            }
            lines[layer, default: []].append(way.points)
            if way.access == .restricted { lines[.restricted, default: []].append(way.points) }
            if marked.contains(way.id) { lines[.marked, default: []].append(way.points) }
        }
        return TrailOverlay(lines: lines, places: data.places)
    }
}

/// El progreso del relieve mientras se bajan a la vez los senderos (llega desde cualquier hilo).
private final class ReliefProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var trailsDone = false
    private var done = 0
    private var total = 0

    /// Guarda la cuenta; `true` si ya se puede enseñar (los senderos han llegado).
    func update(done: Int, total: Int) -> Bool {
        lock.withLock {
            self.done = done
            self.total = total
            return trailsDone
        }
    }

    func trailsFinished() -> (done: Int, total: Int) {
        lock.withLock {
            trailsDone = true
            return (done, total)
        }
    }
}
