import CoreLocation
import Foundation
import SarrioKit

/// Una ruta por hacer (`/v1/routes`): un GPX de Wikiloc, Komoot… que el usuario quiere hacer.
/// Solo la ve su dueño.
struct PlannedRoute: Codable, Hashable, Sendable, Identifiable {
    struct Box: Codable, Hashable, Sendable {
        var minLat: Double
        var minLon: Double
        var maxLat: Double
        var maxLon: Double

        var center: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        }
    }

    var id: String
    var title: String?
    var sportType: String
    var distanceM: Double?
    var elevGainM: Double?
    var elevLossM: Double?
    var bbox: Box?
    var peaks: [PeakRef]
    var createdAt: Date
    /// `file` (un GPX importado) o `designed` (diseñada en Sarrio, editable).
    var origin: String?
    var updatedAt: Date?
    /// Diseñadas: sus puntos de paso (solo en el detalle).
    var waypoints: [RouteDesign.Waypoint]?
    /// Diseñadas: terreno, dificultad, avisos… (solo en el detalle).
    var stats: RouteStats?

    var isDesigned: Bool { origin == "designed" }

    var sport: SportType { SportType(rawValue: sportType) ?? .hiking }
    var displayTitle: String { title ?? peaks.max(by: { ($0.ele ?? 0) < ($1.ele ?? 0) })?.displayName ?? "Ruta sin nombre" }

    /// Tiempo MIDE con las cifras guardadas.
    var estimatedDuration: TimeInterval {
        RouteEstimate.mide(distance: distanceM ?? 0, gain: elevGainM ?? 0, loss: elevLossM ?? 0)
    }
}

/// `POST /v1/routes` y `PATCH /v1/routes/:id`
struct PlannedRouteResponse: Decodable, Sendable {
    var route: PlannedRoute
    var created: Bool?
}

/// `GET /v1/routes/:id`: con el recorrido `[[[lat, lon, ele?]]]`.
struct PlannedRouteDetail: Decodable, Sendable {
    var route: PlannedRoute
    var track: [[[Double?]]]

    var points: [TrackPoint] {
        (track.first ?? []).compactMap { p in
            guard p.count >= 2, let lat = p[0], let lon = p[1] else { return nil }
            return TrackPoint(latitude: lat, longitude: lon, elevation: p.count > 2 ? p[2] : nil)
        }
    }
}

extension TimeInterval {
    /// «5 h 20 min», «45 min».
    var hoursAndMinutes: String {
        let minutes = Int((self / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
