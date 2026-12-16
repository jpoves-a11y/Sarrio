import Foundation

/// Cifras de una ruta por hacer: distancia, desniveles y tiempo estimado con el método MIDE
/// (el de las fichas de los senderos en España): 4 km/h en llano, 400 m/h subiendo y 600 m/h
/// bajando; el tiempo es el mayor entre el horizontal y el vertical más la mitad del menor.
public struct RouteEstimate: Sendable, Equatable {
    public static let flatSpeed = 4_000.0 / 3_600 // m/s
    public static let climbRate = 400.0 / 3_600 // m/s de desnivel
    public static let descentRate = 600.0 / 3_600

    public var distance: Double
    public var elevationGain: Double
    public var elevationLoss: Double
    /// Segundos, según MIDE.
    public var duration: TimeInterval

    public init(points: [TrackPoint], threshold: Double = 3) {
        let (distances, gains, losses) = Self.cumulative(points, threshold: threshold)
        distance = distances.last ?? 0
        elevationGain = gains.last ?? 0
        elevationLoss = losses.last ?? 0
        duration = Self.mide(distance: distance, gain: elevationGain, loss: elevationLoss)
    }

    /// Tiempo MIDE (segundos) para una distancia y unos desniveles.
    public static func mide(distance: Double, gain: Double, loss: Double) -> TimeInterval {
        let horizontal = distance / flatSpeed
        let vertical = gain / climbRate + loss / descentRate
        return max(horizontal, vertical) + min(horizontal, vertical) / 2
    }

    /// Segundos desde la salida hasta el punto de la ruta más cercano a `latitude, longitude`.
    public static func timeToReach(latitude: Double, longitude: Double, along points: [TrackPoint], threshold: Double = 3) -> TimeInterval? {
        guard let index = points.indices.min(by: {
            Geo.distance(points[$0].latitude, points[$0].longitude, latitude, longitude)
                < Geo.distance(points[$1].latitude, points[$1].longitude, latitude, longitude)
        }) else { return nil }
        let (distances, gains, losses) = cumulative(points, threshold: threshold)
        return mide(distance: distances[index], gain: gains[index], loss: losses[index])
    }

    /// Distancia, desnivel positivo y negativo acumulados en cada punto (con histéresis para el ruido).
    static func cumulative(_ points: [TrackPoint], threshold: Double) -> (distance: [Double], gain: [Double], loss: [Double]) {
        var distance = [Double](repeating: 0, count: points.count)
        var gain = distance, loss = distance
        var reference: Double?
        for i in points.indices {
            if i > 0 {
                distance[i] = distance[i - 1] + Geo.distance(points[i - 1], points[i])
                gain[i] = gain[i - 1]
                loss[i] = loss[i - 1]
            }
            guard let e = points[i].elevation else { continue }
            guard let ref = reference else { reference = e; continue }
            if e - ref >= threshold { gain[i] += e - ref; reference = e } else if ref - e >= threshold { loss[i] += ref - e; reference = e }
        }
        return (distance, gain, loss)
    }
}

extension TrackFile {
    /// ¿Parece una ruta para hacer (bajada de Wikiloc, Komoot…) y no una salida grabada por el
    /// usuario? Sin horas, con pocas horas o con fechas futuras. Solo sugiere: decide el usuario.
    public static func suggestsPlanned(_ track: ParsedTrack, now: Date = Date()) -> Bool {
        guard !track.points.isEmpty else { return false }
        let times = track.points.compactMap(\.time)
        if Double(times.count) < Double(track.points.count) * 0.5 { return true }
        if let start = times.first, start > now.addingTimeInterval(3_600) { return true }
        return false
    }
}

/// Lo que se sube al guardar una ruta por hacer (`POST /v1/routes`). Como `ActivityUpload`, pero sin
/// horas: la ruta simplificada `[lat, lon, ele]` y las cimas por las que pasa.
public struct PlannedRouteUpload: Codable, Sendable, Equatable {
    public var externalId: String
    public var title: String?
    public var sportType: String
    public var distanceM: Double
    public var elevGainM: Double
    public var elevLossM: Double
    public var track: [[Double?]]
    public var peakIds: [Int64]
    /// `designed` para las rutas diseñadas en Sarrio (nil: un archivo).
    public var origin: String?
    /// Diseñadas: sus puntos de paso, para volver a editarlas.
    public var waypoints: [RouteDesign.Waypoint]?
    /// Diseñadas: terreno, dificultad, avisos…
    public var stats: RouteStats?

    public init(track parsed: ParsedTrack, summits: [DetectedSummit], externalId: String, title: String?, sport: SportType? = nil) {
        let estimate = RouteEstimate(points: parsed.points)
        let keep = Set(summits.compactMap { s in parsed.points.firstIndex(of: s.closestPoint) })
        let simplified = Geo.simplify(parsed.points, tolerance: ActivityUpload.simplifyTolerance, keeping: keep)
        self.externalId = externalId
        self.title = title ?? parsed.name
        sportType = (sport ?? parsed.sport.flatMap { $0 == .other ? nil : $0 } ?? .hiking).rawValue
        distanceM = estimate.distance.rounded()
        elevGainM = estimate.elevationGain.rounded()
        elevLossM = estimate.elevationLoss.rounded()
        self.track = simplified.map { p in
            [(p.latitude * 1e6).rounded() / 1e6, (p.longitude * 1e6).rounded() / 1e6, p.elevation.map { ($0 * 10).rounded() / 10 }]
        }
        peakIds = summits.map(\.peak.id)
    }
}
