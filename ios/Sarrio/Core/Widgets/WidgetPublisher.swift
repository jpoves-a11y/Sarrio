import SarrioKit
import UIKit
import WidgetKit

extension Notification.Name {
    /// Hay vistas 3D nuevas de tu cima más alta o de la favorita.
    static let sarrioPeakViewsRendered = Notification.Name("sarrio.peakViewsRendered")
}

/// Lo que ven los widgets. La app lo deja en el App Group (`WidgetShared`) al cargar tu biblioteca y
/// tus emblemas, pinta las vistas 3D de la cima más alta y de la favorita cuando cambian (o cada
/// semana) y avisa a WidgetKit. Sin App Group (una build sin firmar) no hace nada.
@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()
    private var rendering = false
    /// Las vistas se rehacen cada semana (el satélite y el mapa elegido pueden cambiar).
    private static let renderLifetime: TimeInterval = 7 * 86_400

    // MARK: Cimas

    func update(library: LibraryStore) {
        guard WidgetShared.directory != nil else { return }
        var snapshot = WidgetShared.load() ?? WidgetSnapshot()
        let groups = library.peakGroups
        let highest = groups.max { ($0.peak.ele ?? 0) < ($1.peak.ele ?? 0) }
        // La favorita: la que más veces has subido; a igualdad, la más reciente
        let favorite = groups.max { ($0.ascents.count, $0.lastAscent) < ($1.ascents.count, $1.lastAscent) }
        snapshot.highest = Self.entry(for: highest, keeping: snapshot.highest)
        snapshot.favorite = Self.entry(for: favorite, keeping: snapshot.favorite)
        snapshot.peaks = library.library?.summary.uniquePeaks ?? groups.count
        snapshot.ascents = library.library?.summary.ascents ?? groups.reduce(0) { $0 + $1.ascents.count }
        snapshot.gain = library.totalElevationGain
        WidgetShared.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetShared.peakKind)
        renderViews()
    }

    private static func entry(for group: PeakGroup?, keeping old: WidgetSnapshot.PeakEntry?) -> WidgetSnapshot.PeakEntry? {
        guard let group else { return nil }
        let same = old?.id == group.peak.id
        return WidgetSnapshot.PeakEntry(id: group.peak.id, name: group.peak.displayName, ele: group.peak.ele,
                                        lat: group.peak.lat, lon: group.peak.lon, ascents: group.ascents.count,
                                        images: same ? old?.images ?? [] : [], renderedAt: same ? old?.renderedAt : nil)
    }

    /// Pinta las vistas que faltan o que tienen más de una semana (una cima a la vez, con la app abierta).
    private func renderViews() {
        guard !rendering else { return }
        rendering = true
        Task {
            defer { rendering = false }
            let roles: [WritableKeyPath<WidgetSnapshot, WidgetSnapshot.PeakEntry?>] = [\.highest, \.favorite]
            for role in roles {
                guard var snapshot = WidgetShared.load(), let entry = snapshot[keyPath: role] else { continue }
                if Self.isFresh(entry) { continue }
                // La misma cima en los dos papeles: se aprovechan sus vistas
                let other = role == \WidgetSnapshot.highest ? snapshot.favorite : snapshot.highest
                if let other, other.id == entry.id, Self.isFresh(other) {
                    snapshot[keyPath: role]?.images = other.images
                    snapshot[keyPath: role]?.renderedAt = other.renderedAt
                    WidgetShared.save(snapshot)
                    continue
                }
                guard UIApplication.shared.applicationState == .active else { return }
                let images = await PeakSnapshotRenderer.render(lat: entry.lat, lon: entry.lon)
                guard !images.isEmpty else { continue }
                var names: [String] = []
                for (index, image) in images.enumerated() {
                    let name = "\(Self.viewPrefix)\(entry.id)-\(index).jpg"
                    guard let url = WidgetShared.file(name), let data = image.jpegData(compressionQuality: 0.92) else { continue }
                    try? data.write(to: url, options: .atomic)
                    names.append(name)
                }
                // Lo guardado mientras se pintaba puede haber cambiado: se vuelve a leer
                guard var latest = WidgetShared.load() else { continue }
                for path in roles where latest[keyPath: path]?.id == entry.id {
                    latest[keyPath: path]?.images = names
                    latest[keyPath: path]?.renderedAt = Date()
                }
                WidgetShared.save(latest)
                Self.removeUnused(latest)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetShared.peakKind)
                // La portada del perfil usa las mismas vistas
                NotificationCenter.default.post(name: .sarrioPeakViewsRendered, object: nil)
            }
        }
    }

    /// Una de las vistas 3D ya pintadas de una cima (la de esta hora, como el widget), si las hay.
    static func view(ofPeak id: Int64, at date: Date = .now) -> UIImage? {
        guard let snapshot = WidgetShared.load(),
              let entry = [snapshot.highest, snapshot.favorite].compactMap({ $0 }).first(where: { $0.id == id && !$0.images.isEmpty })
        else { return nil }
        let hour = Calendar.current.component(.hour, from: date)
        let names = entry.images
        for k in 0 ..< names.count {
            let name = names[(hour + k) % names.count]
            if let url = WidgetShared.file(name), let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) { return image }
        }
        return nil
    }

    /// Cambia cuando cambia cómo se pintan las vistas (v2: sin rótulos del mapa), para repintarlas.
    private static let viewPrefix = "peak-v2-"

    private static func isFresh(_ entry: WidgetSnapshot.PeakEntry) -> Bool {
        guard !entry.images.isEmpty, entry.images.allSatisfy({ $0.hasPrefix(viewPrefix) }), let rendered = entry.renderedAt, Date().timeIntervalSince(rendered) < renderLifetime else { return false }
        return entry.images.allSatisfy { name in WidgetShared.file(name).map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false }
    }

    /// Borra las vistas de cimas que ya no salen en ningún widget.
    private static func removeUnused(_ snapshot: WidgetSnapshot) {
        guard let directory = WidgetShared.directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return }
        let used = Set((snapshot.highest?.images ?? []) + (snapshot.favorite?.images ?? []))
        for file in files where file.hasPrefix("peak-") && !used.contains(file) {
            try? FileManager.default.removeItem(at: directory.appending(path: file))
        }
    }

    // MARK: Emblemas

    /// Los 4 mejores emblemas para la vitrina: Leyendas, oro, especiales, plata y bronce; los más
    /// recientes antes. Cada medalla va en PNG a 3× (66 pt).
    func update(catalog: BadgeCatalog) {
        guard WidgetShared.directory != nil else { return }
        var snapshot = WidgetShared.load() ?? WidgetSnapshot()
        let rank: [BadgeTier: Int] = [.legend: 0, .gold: 1, .special: 2, .silver: 3, .bronze: 4]
        let best = catalog.badges.filter(\.isEarned).sorted {
            (rank[$0.tier] ?? 9, -($0.earnedAt?.timeIntervalSince1970 ?? 0)) < (rank[$1.tier] ?? 9, -($1.earnedAt?.timeIntervalSince1970 ?? 0))
        }.prefix(4)
        snapshot.badges = best.compactMap { badge in
            let name = "\(badge.icon).png"
            guard let url = WidgetShared.file(name) else { return nil }
            if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                guard let image = UIImage(named: badge.icon) else { return nil }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let side: CGFloat = 198
                let resized = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
                    image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
                }
                guard let data = resized.pngData() else { return nil }
                try? data.write(to: url, options: .atomic)
            }
            return WidgetSnapshot.BadgeEntry(name: badge.name, image: name, earnedAt: badge.earnedAt)
        }
        snapshot.earnedBadges = catalog.earned
        snapshot.totalBadges = catalog.total
        WidgetShared.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetShared.shelfKind)
    }
}
