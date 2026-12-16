import Foundation
import Observation
import SarrioKit
import SwiftUI

/// Las siluetas de los estantes de «Tus picos».
/// - **Perfiles reales** de las cordilleras (agrupado por cordillera): se calculan con el relieve de las
///   Terrain Tiles de AWS, las mismas teselas y el mismo caché que Picos a la vista (`TerrainTileStore`),
///   y se guardan en el iPhone.
/// - **Cordilleras estándar** para el resto, y para una cordillera mientras su perfil no está, sin red
///   o si está muy repartida (`ShelfSilhouette.standard`).
@MainActor
@Observable
final class RangeProfileStore {
    static let shared = RangeProfileStore()

    /// Los perfiles calculados en esta sesión: al llegar, la vista cambia la estándar por el real.
    private(set) var drawings: [String: ShelfSilhouette.Drawing] = [:]
    /// Los ya guardados en el iPhone, leídos al pedirlos: salen a la primera, sin pasar por la estándar.
    @ObservationIgnored private var saved: [String: ShelfSilhouette.Drawing] = [:]
    @ObservationIgnored private var notSaved: Set<String> = []
    /// Las cordilleras estándar ya hechas (siempre las mismas para cada estante).
    @ObservationIgnored private var standards: [String: ShelfSilhouette.Drawing] = [:]
    @ObservationIgnored private var working: Set<String> = []
    /// Cuándo no salió (sin red o sin todo el relieve): se reintenta al volver a mostrarse, pasado un minuto.
    @ObservationIgnored private var failedAt: [String: Date] = [:]

    private static let version = 1
    private static let retryAfter: TimeInterval = 60
    private static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appending(path: "sarrio-range-profiles", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// La clave del perfil de un estante: sus picos (si cambian, es otro perfil).
    static func key(for items: [PeakShelves.Item]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in items.map(\.id).sorted().map(String.init).joined(separator: ",").utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return "v\(version)-\(String(hash, radix: 16))"
    }

    private static func file(_ key: String) -> URL {
        directory.appending(path: "\(key).json")
    }

    /// El perfil real, si ya está (calculado en esta sesión o guardado en el iPhone).
    func drawing(for key: String) -> ShelfSilhouette.Drawing? {
        if let drawing = drawings[key] ?? saved[key] { return drawing }
        guard !notSaved.contains(key) else { return nil }
        if let data = try? Data(contentsOf: Self.file(key)),
           let drawing = try? JSONDecoder().decode(ShelfSilhouette.Drawing.self, from: data) {
            saved[key] = drawing
            return drawing
        }
        notSaved.insert(key)
        return nil
    }

    /// La cordillera estándar de un estante, con el carácter de su altitud.
    func standard(id: String, highest: Double?) -> ShelfSilhouette.Drawing {
        let key = "\(id)|\(highest ?? -1)"
        if let drawing = standards[key] { return drawing }
        let drawing = ShelfSilhouette.standard(id: id, highest: highest)
        standards[key] = drawing
        return drawing
    }

    /// Prepara el perfil real del estante: descarga el relieve que falte y lo calcula fuera del hilo
    /// principal. Nada si ya está, se está haciendo, falló hace menos de un minuto o los picos están
    /// demasiado repartidos.
    func request(key: String, peaks: [RangeProfile.Peak]) {
        guard drawing(for: key) == nil, !working.contains(key),
              failedAt[key].map({ Date.now.timeIntervalSince($0) > Self.retryAfter }) ?? true,
              let region = RangeProfile.region(for: peaks) else { return }
        working.insert(key)
        Task {
            defer { working.remove(key) }
            let (zoom, keys) = RangeProfile.tiles(for: region)
            let tiles = await Self.download(zoom: zoom, keys: keys)
            // Solo con todo el relieve: con huecos saldría plano a trozos (se reintenta más tarde)
            var drawing: ShelfSilhouette.Drawing?
            if tiles.count == keys.count {
                drawing = await Task.detached(priority: .utility) { () -> ShelfSilhouette.Drawing? in
                    let model = ElevationModel(mosaics: [ElevationMosaic(tiles: tiles)].compactMap { $0 })
                    return RangeProfile.drawing(peaks: peaks, model: model)
                }.value
            }
            guard let drawing else {
                failedAt[key] = .now
                return
            }
            failedAt[key] = nil
            withAnimation(.easeInOut(duration: 0.45)) { drawings[key] = drawing }
            await Self.save(drawing, to: Self.file(key))
        }
    }

    /// Las teselas (del iPhone o de la red), 6 a la vez.
    private static func download(zoom: Int, keys: [(x: Int, y: Int)]) async -> [ElevationTile] {
        await withTaskGroup(of: ElevationTile?.self) { group in
            var result: [ElevationTile] = []
            var index = 0
            while index < min(6, keys.count) {
                let key = keys[index]
                index += 1
                group.addTask { await TerrainTileStore.tile(zoom: zoom, x: key.x, y: key.y) }
            }
            while let tile = await group.next() {
                if let tile { result.append(tile) }
                if index < keys.count {
                    let key = keys[index]
                    index += 1
                    group.addTask { await TerrainTileStore.tile(zoom: zoom, x: key.x, y: key.y) }
                }
            }
            return result
        }
    }

    private static func save(_ drawing: ShelfSilhouette.Drawing, to file: URL) async {
        await Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(drawing) else { return }
            try? data.write(to: file, options: .atomic)
        }.value
    }
}
