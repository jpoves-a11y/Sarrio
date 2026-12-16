#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// Live Activity mientras sigues una ruta: lo que queda, la hora de llegada y la siguiente cima, en
/// la pantalla de bloqueo y la isla dinámica. Se compila en la app (que la inicia y la actualiza) y en
/// la extensión SarrioLive (que la dibuja).
struct RouteNavigationAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Metros que quedan.
        var remaining: Double
        /// Desnivel positivo que queda (m).
        var gainRemaining: Double
        /// Hora estimada de llegada (MIDE).
        var arrival: Date
        var nextSummit: String?
        /// Metros hasta la siguiente cima.
        var nextSummitDistance: Double?
        var offRoute: Bool
        var paused: Bool
        var arrived: Bool
        /// 0…1 de la ruta.
        var fraction: Double
    }

    /// «Aneto por La Besurta».
    var title: String
}

extension RouteNavigationAttributes.ContentState {
    var remainingText: String { Self.distance(remaining) }

    var statusText: String {
        if arrived { return "Has llegado" }
        if offRoute { return "Te has salido de la ruta" }
        if paused { return "En pausa" }
        if let nextSummit, let nextSummitDistance { return "\(nextSummit) a \(Self.distance(nextSummitDistance))" }
        return "Llegada hacia las \(arrival.formatted(date: .omitted, time: .shortened))"
    }

    static func distance(_ meters: Double) -> String {
        meters < 1_000
            ? "\(Int((meters / 10).rounded()) * 10) m"
            : "\((meters / 1_000).formatted(.number.precision(.fractionLength(1)))) km"
    }
}
#endif
