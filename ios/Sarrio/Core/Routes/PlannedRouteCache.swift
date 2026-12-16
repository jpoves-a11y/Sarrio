import Foundation
import SarrioKit

/// Copia en el iPhone de las rutas por hacer y de sus recorridos, para abrir la ficha y navegar sin
/// cobertura. Los recorridos ocupan pocos KB (van simplificados), así que se guardan todos.
enum PlannedRouteCache {
    private static var directory: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appending(path: "PlannedRoutes", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func saveList(_ routes: [PlannedRoute]) {
        guard let url = directory?.appending(path: "routes.json"), let data = try? encoder.encode(routes) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func loadList() -> [PlannedRoute] {
        guard let url = directory?.appending(path: "routes.json"), let data = try? Data(contentsOf: url) else { return [] }
        return (try? decoder.decode([PlannedRoute].self, from: data)) ?? []
    }

    static func saveTrack(_ points: [TrackPoint], for routeId: String) {
        guard let url = trackURL(routeId), let data = try? encoder.encode(points) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func loadTrack(for routeId: String) -> [TrackPoint]? {
        guard let url = trackURL(routeId), let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode([TrackPoint].self, from: data)
    }

    static func remove(_ routeId: String) {
        if let url = trackURL(routeId) { try? FileManager.default.removeItem(at: url) }
    }

    private static func trackURL(_ routeId: String) -> URL? {
        // Los ids del servidor son seguros para un nombre de archivo, pero por si acaso
        let safe = routeId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directory?.appending(path: "track-\(safe).json")
    }
}
