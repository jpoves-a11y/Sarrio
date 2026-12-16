import Foundation
import Observation
import SarrioKit

/// Rutas por hacer: la lista, guardarlas desde un archivo, renombrarlas y borrarlas.
@MainActor
@Observable
final class PlannedRoutesStore {
    private(set) var routes: [PlannedRoute] = []
    private(set) var isLoading = false
    private(set) var isSaving = false
    var errorMessage: String?
    /// La ruta recién guardada, para abrir su ficha.
    var justSaved: PlannedRoute?

    private let api: APIClient
    private let peakPackStore: PeakPackStore
    /// Recorridos ya descargados (la ficha los pide una vez).
    private var tracks: [String: [TrackPoint]] = [:]

    init(api: APIClient, peakPackStore: PeakPackStore) {
        self.api = api
        self.peakPackStore = peakPackStore
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do { routes = try await api.plannedRoutes() } catch {
            if routes.isEmpty { errorMessage = error.localizedDescription }
        }
    }

    /// Guarda un GPX, FIT o TCX como ruta por hacer: busca sus cimas en el iPhone y la sube.
    @discardableResult
    func save(data: Data, name: String?, fileExtension: String) async -> PlannedRoute? {
        isSaving = true
        defer { isSaving = false }
        do {
            let format = TrackFileFormat(fileExtension: fileExtension) ?? TrackFileFormat(sniffing: data)
            guard let format else { throw ActivitySync.SyncError.unsupportedFile(fileExtension) }
            let parsed = try TrackFile.parse(data: data, format: format)
            guard parsed.points.count >= 2 else { throw ActivitySync.SyncError.noTrack }
            let summits = (try? await peakPackStore.detectSummits(in: parsed.points)) ?? []
            let upload = PlannedRouteUpload(
                track: parsed,
                summits: summits,
                externalId: "file:" + TrackFile.fingerprint(data),
                title: parsed.name ?? name.flatMap { $0.isEmpty ? nil : $0 }
            )
            let saved = try await api.savePlannedRoute(upload).route
            routes.removeAll { $0.id == saved.id }
            routes.insert(saved, at: 0)
            tracks[saved.id] = parsed.points
            justSaved = saved
            return saved
        } catch TrackParseError.noPoints {
            errorMessage = ActivitySync.SyncError.noTrack.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
        return nil
    }

    /// Guarda el archivo elegido (con su permiso de acceso de Archivos).
    func save(fileAt url: URL) async {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            errorMessage = "No se ha podido leer el archivo."
            return
        }
        await save(data: data, name: url.deletingPathExtension().lastPathComponent, fileExtension: url.pathExtension)
    }

    func track(for route: PlannedRoute) async throws -> [TrackPoint] {
        if let cached = tracks[route.id] { return cached }
        let points = try await api.plannedRoute(id: route.id).points
        tracks[route.id] = points
        return points
    }

    func rename(_ route: PlannedRoute, to title: String) async {
        do {
            let updated = try await api.renamePlannedRoute(id: route.id, title: title).route
            if let i = routes.firstIndex(where: { $0.id == route.id }) { routes[i] = updated }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(_ route: PlannedRoute) async {
        do {
            try await api.deletePlannedRoute(id: route.id)
            routes.removeAll { $0.id == route.id }
            tracks[route.id] = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
