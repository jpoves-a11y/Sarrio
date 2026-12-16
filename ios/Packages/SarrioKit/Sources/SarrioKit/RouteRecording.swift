import Foundation

/// La salida que se graba mientras sigues una ruta. Se guarda en disco cada poco (`Codable`) para no
/// perderla si iOS cierra la app, y al terminar se sube como una actividad más.
public struct RouteRecording: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// La ruta por hacer que se seguía, si había.
    public var routeId: String?
    public var title: String?
    public var sport: SportType
    public var startedAt: Date
    public private(set) var points: [TrackPoint] = []
    /// Tiempo en pausa (no cuenta en la duración).
    public var pausedDuration: TimeInterval = 0

    /// Lecturas con más error (m) se descartan.
    public static let maxAccuracy = 30.0
    /// Más rápido que esto (m/s, 54 km/h) es un salto del GPS, no una persona en el monte.
    public static let maxSpeed = 15.0
    /// Moverse menos que esto entre dos lecturas es el ruido de estar parado.
    public static let minStep = 3.0

    public init(id: UUID = UUID(), routeId: String? = nil, title: String? = nil, sport: SportType = .hiking, startedAt: Date = Date()) {
        self.id = id
        self.routeId = routeId
        self.title = title
        self.sport = sport
        self.startedAt = startedAt
    }

    /// Añade una lectura del GPS si es buena. Devuelve si se ha guardado.
    @discardableResult
    public mutating func add(latitude: Double, longitude: Double, elevation: Double?, accuracy: Double, time: Date) -> Bool {
        guard accuracy >= 0, accuracy <= Self.maxAccuracy, abs(latitude) <= 90, abs(longitude) <= 180 else { return false }
        let point = TrackPoint(latitude: latitude, longitude: longitude, elevation: elevation, time: time)
        if let last = points.last, let lastTime = last.time {
            let dt = time.timeIntervalSince(lastTime)
            guard dt > 0 else { return false }
            let step = Geo.distance(last, point)
            if step < Self.minStep { return false }
            if step / dt > Self.maxSpeed { return false }
        }
        points.append(point)
        return true
    }

    public var distance: Double { zip(points, points.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) } }

    /// Tiempo en movimiento desde el primer punto hasta el último, sin las pausas.
    public var duration: TimeInterval {
        guard let first = points.first?.time, let last = points.last?.time else { return 0 }
        return max(0, last.timeIntervalSince(first) - pausedDuration)
    }

    public var track: ParsedTrack { ParsedTrack(name: title, points: points, sport: sport) }
}
