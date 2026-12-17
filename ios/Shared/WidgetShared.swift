import Foundation

/// Lo que la app deja a los widgets en el App Group (carpeta `Widgets`): la cima más alta y la
/// favorita con sus vistas 3D ya pintadas, las cifras y los mejores emblemas, en imagen.
struct WidgetSnapshot: Codable, Sendable {
    struct PeakEntry: Codable, Equatable, Sendable {
        var id: Int64
        var name: String
        var ele: Double?
        var lat: Double
        var lon: Double
        var ascents: Int
        /// Las vistas 3D alrededor de la cima, una por rumbo (nombres de archivo en la carpeta).
        var images: [String]
        /// Cuándo se pintaron (se rehacen cada semana).
        var renderedAt: Date?
    }

    struct BadgeEntry: Codable, Equatable, Sendable {
        var name: String
        /// La medalla en PNG (nombre de archivo en la carpeta).
        var image: String
        var earnedAt: Date?
    }

    var highest: PeakEntry?
    /// La que más veces has subido.
    var favorite: PeakEntry?
    var peaks = 0
    var ascents = 0
    var gain = 0.0
    /// Los mejores emblemas (hasta 4): Leyendas, oro, especiales, plata y bronce; los más recientes antes.
    var badges: [BadgeEntry] = []
    var earnedBadges = 0
    var totalBadges = 0
}

enum WidgetShared {
    static let peakKind = "SarrioPeakFlight"
    static let shelfKind = "SarrioBadgeShelf"

    /// `group.<bundle id>` (en el Info.plist de la app y de la extensión de los widgets).
    static var directory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SarrioAppGroup") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let dir = container.appending(path: "Widgets", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func load() -> WidgetSnapshot? {
        guard let url = directory?.appending(path: "widgets.json"), let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    static func save(_ snapshot: WidgetSnapshot) {
        guard let url = directory?.appending(path: "widgets.json") else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) { try? data.write(to: url, options: .atomic) }
    }

    static func file(_ name: String) -> URL? { directory?.appending(path: name) }
}
