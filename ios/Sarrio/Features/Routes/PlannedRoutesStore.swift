import CoreLocation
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
        // Sin red, la última lista conocida
        routes = PlannedRouteCache.loadList()
        for id in UserDefaults.standard.stringArray(forKey: Self.offlineKey) ?? [] { offline[id] = .ready(nil) }
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            // La lista no trae estadísticas ni puntos: se conservan los ya cargados si la ruta no ha cambiado
            let known = Dictionary(routes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            routes = try await api.plannedRoutes().map { route in
                guard let old = known[route.id], old.updatedAt == route.updatedAt else { return route }
                var merged = route
                merged.stats = route.stats ?? old.stats
                merged.waypoints = route.waypoints ?? old.waypoints
                return merged
            }
            PlannedRouteCache.saveList(routes)
            await cacheMissingTracks()
        } catch {
            // Sin cobertura se queda la copia; solo se avisa si no hay nada que enseñar
            if routes.isEmpty, !(error is URLError) { errorMessage = error.localizedDescription }
        }
    }

    /// Guarda en el iPhone los recorridos que aún no estén (pocos KB cada uno): así cualquier ruta se
    /// puede abrir e iniciar sin cobertura, aunque no se haya abierto antes su ficha.
    private func cacheMissingTracks() async {
        for route in routes where tracks[route.id] == nil && PlannedRouteCache.loadTrack(for: route.id) == nil {
            guard let points = try? await api.plannedRoute(id: route.id).points else { return }
            tracks[route.id] = points
            PlannedRouteCache.saveTrack(points, for: route.id)
        }
    }

    // MARK: Sin conexión

    enum OfflineState: Equatable {
        case downloading(Double)
        /// Con los bytes que ocupa, cuando ya se han medido.
        case ready(UInt64?)
    }

    /// Rutas con su mapa guardado (o descargándose).
    private(set) var offline: [String: OfflineState] = [:]
    private static let offlineKey = "planned.offline"

    /// Descarga el mapa (satélite y Outdoors, con relieve) a lo largo de la ruta.
    func downloadOffline(_ route: PlannedRoute) async {
        guard offline[route.id] == nil else { return }
        offline[route.id] = .downloading(0)
        do {
            let points = try await track(for: route)
            let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let complete = await MapPrefetcher.shared.downloadPlannedRoute(id: route.id, points: coordinates) { [weak self] fraction in
                if case .downloading? = self?.offline[route.id] { self?.offline[route.id] = .downloading(fraction) }
            }
            guard complete else {
                offline[route.id] = nil
                errorMessage = "No se ha podido descargar todo el mapa. Vuelve a intentarlo con buena conexión."
                return
            }
            offline[route.id] = .ready(await MapPrefetcher.shared.plannedRouteSize(id: route.id))
            saveOfflineIds()
        } catch {
            offline[route.id] = nil
            errorMessage = error.localizedDescription
        }
    }

    /// Mide lo que ocupa una ruta descargada (para la ficha).
    func refreshOfflineSize(_ route: PlannedRoute) async {
        guard case .ready(nil)? = offline[route.id] else { return }
        if let size = await MapPrefetcher.shared.plannedRouteSize(id: route.id) {
            offline[route.id] = .ready(size)
        } else {
            // iOS o el usuario han borrado las teselas: ya no está descargada
            offline[route.id] = nil
            saveOfflineIds()
        }
    }

    func removeOffline(_ route: PlannedRoute) {
        MapPrefetcher.shared.removePlannedRoute(id: route.id)
        offline[route.id] = nil
        saveOfflineIds()
    }

    private func saveOfflineIds() {
        let ids = offline.compactMap { id, state in if case .ready = state { id } else { nil } }
        UserDefaults.standard.set(ids, forKey: Self.offlineKey)
    }

    /// Guarda un GPX, FIT o TCX como ruta por hacer: busca sus cimas en el iPhone y la sube.
    @discardableResult
    func save(data: Data, name: String?, fileExtension: String) async -> PlannedRoute? {
        let parsed: ParsedTrack
        do {
            let format = TrackFileFormat(fileExtension: fileExtension) ?? TrackFileFormat(sniffing: data)
            guard let format else { throw ActivitySync.SyncError.unsupportedFile(fileExtension) }
            parsed = try TrackFile.parse(data: data, format: format)
        } catch TrackParseError.noPoints {
            errorMessage = ActivitySync.SyncError.noTrack.localizedDescription
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
        return await save(parsed: parsed, externalId: "file:" + TrackFile.fingerprint(data),
                          title: parsed.name ?? name.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Pedir que se abra el diseñador (desde Cumbres, el perfil, la ficha de un pico o «Añadir rutas»).
    struct PlannerRequest: Identifiable {
        let id = UUID()
        /// La cima con la que empieza (si se abre desde su ficha).
        var peak: PeakRef?
        /// La ruta diseñada que se edita.
        var route: PlannedRoute?
    }

    /// Guarda una ruta diseñada (nueva, o los cambios de `editing`) con sus puntos y estadísticas.
    func saveDesigned(points: [TrackPoint], title: String, sport: SportType, peakIds: [Int64],
                      waypoints: [RouteDesign.Waypoint], stats: RouteStats, editing: PlannedRoute?) async -> PlannedRoute? {
        isSaving = true
        defer { isSaving = false }
        do {
            let parsed = ParsedTrack(name: title, points: points, sport: sport)
            let summits = (try? await peakPackStore.detectSummits(in: points)) ?? []
            var upload = PlannedRouteUpload(track: parsed, summits: summits, externalId: "design:" + UUID().uuidString,
                                            title: title, sport: sport)
            upload.peakIds += peakIds.filter { !upload.peakIds.contains($0) }
            upload.origin = "designed"
            upload.waypoints = waypoints
            upload.stats = stats
            let saved: PlannedRoute
            if let editing {
                saved = try await api.updatePlannedRoute(id: editing.id, upload).route
                // El mapa guardado sin conexión ya no sirve para la ruta nueva
                if offline[editing.id] != nil { removeOffline(editing) }
            } else {
                saved = try await api.savePlannedRoute(upload).route
            }
            routes.removeAll { $0.id == saved.id }
            routes.insert(saved, at: 0)
            PlannedRouteCache.saveList(routes)
            let stored = (try? await api.plannedRoute(id: saved.id).points) ?? points
            tracks[saved.id] = stored
            PlannedRouteCache.saveTrack(stored, for: saved.id)
            if editing == nil { justSaved = saved }
            return saved
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Las estadísticas y los puntos de una ruta diseñada (la lista no los trae).
    func loadDetails(_ route: PlannedRoute) async {
        guard route.isDesigned, route.stats == nil || route.waypoints == nil,
              let detail = try? await api.plannedRoute(id: route.id) else { return }
        if let i = routes.firstIndex(where: { $0.id == route.id }) { routes[i] = detail.route }
        if tracks[route.id] == nil {
            tracks[route.id] = detail.points
            PlannedRouteCache.saveTrack(detail.points, for: route.id)
        }
        PlannedRouteCache.saveList(routes)
    }

    var plannerRequest: PlannerRequest?

    /// `peakIds`: cimas que la ruta pisa seguro, además de las detectadas.
    private func save(parsed: ParsedTrack, externalId: String, title: String?, peakIds: [Int64] = []) async -> PlannedRoute? {
        isSaving = true
        defer { isSaving = false }
        do {
            guard parsed.points.count >= 2 else { throw ActivitySync.SyncError.noTrack }
            let summits = (try? await peakPackStore.detectSummits(in: parsed.points)) ?? []
            var upload = PlannedRouteUpload(track: parsed, summits: summits, externalId: externalId, title: title)
            upload.peakIds += peakIds.filter { !upload.peakIds.contains($0) }
            let saved = try await api.savePlannedRoute(upload).route
            routes.removeAll { $0.id == saved.id }
            routes.insert(saved, at: 0)
            PlannedRouteCache.saveList(routes)
            // La copia simplificada del servidor (la misma que verá la navegación)
            let stored = (try? await api.plannedRoute(id: saved.id).points) ?? parsed.points
            tracks[saved.id] = stored
            PlannedRouteCache.saveTrack(stored, for: saved.id)
            justSaved = saved
            return saved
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

    /// El recorrido: de memoria, de la copia del iPhone o del servidor (y se guarda la copia).
    func track(for route: PlannedRoute) async throws -> [TrackPoint] {
        if let cached = tracks[route.id] { return cached }
        if let stored = PlannedRouteCache.loadTrack(for: route.id) {
            tracks[route.id] = stored
            return stored
        }
        let points = try await api.plannedRoute(id: route.id).points
        tracks[route.id] = points
        PlannedRouteCache.saveTrack(points, for: route.id)
        return points
    }

    func rename(_ route: PlannedRoute, to title: String) async {
        do {
            let updated = try await api.renamePlannedRoute(id: route.id, title: title).route
            if let i = routes.firstIndex(where: { $0.id == route.id }) { routes[i] = updated }
            PlannedRouteCache.saveList(routes)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(_ route: PlannedRoute) async {
        do {
            try await api.deletePlannedRoute(id: route.id)
            routes.removeAll { $0.id == route.id }
            tracks[route.id] = nil
            PlannedRouteCache.saveList(routes)
            PlannedRouteCache.remove(route.id)
            removeOffline(route)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
