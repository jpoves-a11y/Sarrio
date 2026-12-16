import Foundation
import SarrioKit

/// Los senderos de OpenStreetMap de una zona (con sus rutas señalizadas, aparcamientos, fuentes,
/// refugios y miradores), de la API pública Overpass (gratis, sin clave). Se guardan en el iPhone
/// unos días: rediseñar en la misma zona no vuelve a pedirlos, y sirve sin cobertura. Si un servidor
/// está saturado se prueba el siguiente.
enum TrailDataService {
    enum Failure: LocalizedError {
        case unavailable
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .unavailable: "No se han podido descargar los senderos de OpenStreetMap. Comprueba la conexión e inténtalo en un momento."
            case .tooLarge: "La ruta abarca demasiada zona. Elige una salida más cerca de las cimas."
            }
        }
    }

    private static let servers = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
    ]
    /// Lado máximo de la zona (grados): unos 40 km.
    private static let maxSpan = 0.36
    private static let cacheLifetime: TimeInterval = 14 * 86_400

    private static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // v2: con rutas señalizadas y sitios útiles (las copias de antes no los tienen)
        let dir = caches.appending(path: "trails-v2", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Los caminos de la caja (redondeada hacia fuera a centésimas de grado, para aprovechar la copia).
    static func trails(south: Double, west: Double, north: Double, east: Double) async throws -> TrailData {
        let s = (south * 100).rounded(.down) / 100, w = (west * 100).rounded(.down) / 100
        let n = (north * 100).rounded(.up) / 100, e = (east * 100).rounded(.up) / 100
        guard n - s <= maxSpan, e - w <= maxSpan else { throw Failure.tooLarge }

        let file = directory.appending(path: String(format: "%.2f_%.2f_%.2f_%.2f.json", s, w, n, e))
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path()),
           let date = attributes[.modificationDate] as? Date, Date().timeIntervalSince(date) < cacheLifetime,
           let data = try? Data(contentsOf: file), let cached = try? OverpassTrails.decode(data) {
            return cached
        }

        let query = OverpassTrails.query(south: s, west: w, north: n, east: e)
        // Formulario: todo lo que no sea letra o número, codificado (la consulta lleva = ; [ ] " …)
        let body = "data=" + (query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        for server in servers {
            guard let url = URL(string: server) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            // Overpass pide que las apps se identifiquen
            request.setValue("Sarrio (iOS; diseñador de rutas)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 100
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let decoded = try? OverpassTrails.decode(data) else { continue }
            try? data.write(to: file, options: .atomic)
            return decoded
        }
        // Sin red: mejor una copia vieja que nada
        if let data = try? Data(contentsOf: file), let stale = try? OverpassTrails.decode(data) { return stale }
        throw Failure.unavailable
    }
}
