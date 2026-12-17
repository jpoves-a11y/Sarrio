import Foundation
import Observation
import SarrioKit
import SwiftUI
import UIKit

/// Un pico de la biblioteca con todas sus ascensiones (la más reciente primero).
struct PeakGroup: Identifiable, Hashable {
    var peak: PeakRef
    var ascents: [Ascent]
    var id: Int64 { peak.id }
    var lastAscent: Date { ascents.first?.summitedAt ?? .distantPast }
}

/// Una fila de un estante de «Tus picos»: lo que se ve (por año, solo las ascensiones de ese año) y
/// el pico con todas sus ascensiones (para su ficha).
struct PeakShelfRow: Identifiable {
    var shown: PeakGroup
    var full: PeakGroup
    var id: Int64 { full.id }
}

/// Estado de la pestaña Cumbres: biblioteca, actividades recientes e importación.
@MainActor
@Observable
final class LibraryStore {

    private(set) var library: Library?
    private(set) var activities: [Activity] = []
    private(set) var isLoading = false
    private(set) var isImporting = false
    private(set) var isSyncingHealth = false
    var errorMessage: String?
    /// Resultado de la última importación manual, para enseñarlo en una hoja.
    var lastImport: ActivitySync.Outcome?
    /// Cómo se agrupan y se ordenan los estantes de «Tus picos» (se guarda).
    var grouping = PeakShelves.Grouping(rawValue: UserDefaults.standard.string(forKey: "library.grouping") ?? "") ?? .range {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "library.grouping") }
    }
    var shelfOrder = PeakShelves.Order(rawValue: UserDefaults.standard.string(forKey: "library.order") ?? "") ?? .altitude {
        didSet { UserDefaults.standard.set(shelfOrder.rawValue, forKey: "library.order") }
    }

    private let api: APIClient
    let sync: ActivitySync
    let plannedRoutes: PlannedRoutesStore
    private var changes: Task<Void, Never>?

    init(api: APIClient, sync: ActivitySync, plannedRoutes: PlannedRoutesStore) {
        self.api = api
        self.sync = sync
        self.plannedRoutes = plannedRoutes
        self.healthConnected = sync.healthKit.isConnected
        // Las subidas en segundo plano (Apple Health, Share Extension) avisan para recargar.
        changes = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .sarrioLibraryChanged) {
                await self?.load()
            }
        }
    }

    private(set) var healthConnected: Bool

    /// Cada pico subido con sus ascensiones, el más reciente primero.
    var peakGroups: [PeakGroup] {
        let grouped = Dictionary(grouping: library?.ascents ?? [], by: \.peak.id)
        let groups = grouped.values.compactMap { list -> PeakGroup? in
            let sorted = list.sorted { $0.summitedAt > $1.summitedAt }
            return sorted.first.map { PeakGroup(peak: $0.peak, ascents: sorted) }
        }
        return groups.sorted { $0.lastAscent > $1.lastAscent }
    }

    /// Los estantes de «Tus picos» (por cordillera, altitud o año: `SarrioKit.PeakShelves`).
    var peakShelves: [(shelf: PeakShelves.Shelf, rows: [PeakShelfRow])] {
        let groups = peakGroups
        let byId = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items = groups.map { group in
            PeakShelves.Item(id: group.id, name: group.peak.displayName, ele: group.peak.ele, range: group.peak.range,
                             lat: group.peak.lat, lon: group.peak.lon, ascents: group.ascents.map(\.summitedAt))
        }
        return PeakShelves.shelves(items, by: grouping, order: shelfOrder).map { shelf in
            let rows = shelf.items.compactMap { item -> PeakShelfRow? in
                guard let full = byId[item.id] else { return nil }
                let dates = Set(item.ascents)
                var shown = full
                shown.ascents = full.ascents.filter { dates.contains($0.summitedAt) }
                return PeakShelfRow(shown: shown, full: full)
            }
            return (shelf: shelf, rows: rows)
        }
    }

    var totalElevationGain: Double { activities.compactMap(\.elevGainM).reduce(0, +) }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let lib = api.library()
            async let page = api.activities(limit: 100)
            library = try await lib
            activities = try await page.activities
            await refreshProviders()
            // Satélite y relieve de tus cumbres guardados en el iPhone (con wifi, una vez al día)
            MapPrefetcher.shared.prefetch(peaks: peakGroups.sorted { $0.lastAscent > $1.lastAscent }.map(\.peak))
            // Los widgets: tu cima más alta y la favorita
            WidgetPublisher.shared.update(library: self)
        } catch {
            if library == nil { errorMessage = error.localizedDescription }
        }
    }

    // MARK: Un archivo: ¿hecha o por hacer?

    /// Un archivo suelto esperando a que el usuario confirme dónde va (o lo diga, si no está claro).
    struct PendingImport: Identifiable {
        let id = UUID()
        var data: Data
        var name: String
        var fileExtension: String
        /// Lo que dice el archivo: salida hecha, ruta para hacer o no está claro (`TrackOrigin`).
        var reading: TrackOrigin.Reading
        /// Dónde lo quería guardar el usuario al elegirlo en el + (nil: llegó de otra app).
        var requested: TrackOrigin.Verdict?
        var distance: Double
        var elevationGain: Double

        /// La opción que va destacada.
        var suggestsPlanned: Bool {
            switch reading.verdict {
            case .planned: true
            case .done: false
            case .unsure: reading.duration == nil
            }
        }
    }

    var pendingImport: PendingImport?

    /// Un archivo elegido, abierto con Sarrio o compartido. `requested`: lo que eligió el usuario en el +
    /// (para hacer o ya hecha); nil si llegó de otra app.
    func importFile(at url: URL, as requested: TrackOrigin.Verdict? = nil) async {
        if url.pathExtension.lowercased() == "zip" {
            await importStravaExport(at: url)
            return
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            errorMessage = "No se ha podido leer el archivo."
            return
        }
        await place(data: data, name: url.deletingPathExtension().lastPathComponent, fileExtension: url.pathExtension, requested: requested)
    }

    /// Lo guarda donde toca: directo si coincide con lo que eligió el usuario; si no, o si llega de
    /// otra app, la tarjeta con lo que dice el archivo (o la pregunta, si no está claro).
    private func place(data: Data, name: String, fileExtension: String, requested: TrackOrigin.Verdict?) async {
        let format = TrackFileFormat(fileExtension: fileExtension) ?? TrackFileFormat(sniffing: data)
        guard let format else {
            errorMessage = ActivitySync.SyncError.unsupportedFile(fileExtension).localizedDescription
            return
        }
        guard let parsed = try? TrackFile.parse(data: data, format: format), parsed.points.count >= 2 else {
            errorMessage = ActivitySync.SyncError.noTrack.localizedDescription
            return
        }
        let estimate = RouteEstimate(points: parsed.points)
        let reading = TrackOrigin.read(parsed)
        let pending = PendingImport(
            data: data,
            name: parsed.name ?? name,
            fileExtension: fileExtension,
            reading: reading,
            requested: requested,
            distance: estimate.distance,
            elevationGain: estimate.elevationGain
        )
        switch (requested, reading.verdict) {
        case (.planned?, .planned), (.planned?, .unsure):
            await resolve(pending, planned: true)
        case (.done?, .done), (.done?, .unsure):
            await resolve(pending, planned: false)
        default:
            pendingImport = pending
        }
    }

    /// La respuesta a la pregunta: como salida hecha (con sus cumbres) o como ruta por hacer.
    func resolve(_ pending: PendingImport, planned: Bool) async {
        pendingImport = nil
        if planned {
            await plannedRoutes.save(data: pending.data, name: pending.name, fileExtension: pending.fileExtension)
            return
        }
        isImporting = true
        defer { isImporting = false }
        do {
            let outcome = try await sync.importFile(data: pending.data, name: pending.name, fileExtension: pending.fileExtension)
            await load()
            // Con cumbres nuevas ya salta la celebración; la hoja solo explica cuando no hay ninguna
            if !Self.celebrated(outcome) { lastImport = outcome }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func celebrated(_ outcome: ActivitySync.Outcome) -> Bool {
        outcome.isNew && !outcome.ascents.isEmpty
    }

    /// El ZIP de la exportación de Strava: todas las actividades, con la tarjeta de progreso.
    /// Devuelve `false` si no ha empezado porque ya había otra importación en marcha.
    @discardableResult
    func importStravaExport(at url: URL) async -> Bool {
        guard !isImportingStravaExport else { return false }
        isImportingStravaExport = true
        defer { isImportingStravaExport = false }
        await withBackgroundTime {
            do {
                try await self.sync.importStravaExport(at: url, progress: self.report)
            } catch {
                self.clearProgress(of: .stravaExport)
                self.errorMessage = error is URLError
                    ? "Se ha cortado la conexión. Vuelve a importar el ZIP para seguir: lo que ya está subido no se duplica."
                    : error.localizedDescription
            }
        }
        await load()
        return true
    }

    private(set) var isImportingStravaExport = false

    /// Archivos que ha dejado la Share Extension.
    func processSharedInbox() async {
        let pending = SharedInbox.pendingFiles()
        guard !pending.isEmpty else { return }
        // Los ZIP de Strava, de uno en uno y con su progreso
        for archive in pending where SharedInbox.isArchive(archive) {
            if await importStravaExport(at: archive) { SharedInbox.remove(archive) }
        }
        var files = pending.filter { !SharedInbox.isArchive($0) }
        if files.count > 1 {
            // Las que son claramente rutas para hacer van a Por hacer
            files = await savingPlannedRoutes(files) { SharedInbox.remove($0) }
            guard !files.isEmpty else { return }
            // Varios a la vez: con la tarjeta de progreso. Los que no se pueden leer se descartan
            // (y se informa); sin conexión se quedan en la bandeja para la próxima vez
            if let result = await importBatch(files, fromInbox: true) {
                files.forEach(SharedInbox.remove)
                if !result.failures.isEmpty { errorMessage = result.failures.joined(separator: "\n") }
            }
            return
        }
        // Uno solo: a su sitio si el archivo lo deja claro; si no, se pregunta
        guard let file = files.first else { return }
        if let data = try? Data(contentsOf: file) {
            await place(data: data, name: SharedInbox.originalName(of: file), fileExtension: file.pathExtension, requested: nil)
        }
        SharedInbox.remove(file)
    }

    /// Lo elegido en «Añadir rutas › Elegir archivos»: uno (con su hoja de resultado), varios (con la
    /// tarjeta de progreso) o el ZIP de Strava.
    func importFiles(_ urls: [URL]) async {
        for archive in urls where archive.pathExtension.lowercased() == "zip" { await importStravaExport(at: archive) }
        let files = urls.filter { $0.pathExtension.lowercased() != "zip" }
        if files.count == 1 {
            await importFile(at: files[0], as: .done)
        } else if files.count > 1 {
            // Las que son claramente rutas para hacer (de Wikiloc, sin horas…) van a Por hacer, no a tus salidas
            let outings = await savingPlannedRoutes(files)
            if !outings.isEmpty, let result = await importBatch(outings, fromInbox: false), !result.failures.isEmpty {
                errorMessage = "No se han podido leer:\n" + result.failures.joined(separator: "\n")
            }
        }
    }

    /// Guarda en Por hacer las que son claramente rutas para hacer y devuelve el resto.
    private func savingPlannedRoutes(_ files: [URL], saved: (URL) -> Void = { _ in }) async -> [URL] {
        var outings: [URL] = []
        for url in files {
            if let route = plannedRoute(at: url) {
                await plannedRoutes.save(data: route.data, name: route.name, fileExtension: url.pathExtension)
                saved(url)
            } else {
                outings.append(url)
            }
        }
        plannedRoutes.justSaved = nil
        return outings
    }

    /// El archivo, si es claramente una ruta para hacer.
    private func plannedRoute(at url: URL) -> (data: Data, name: String)? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let format = TrackFileFormat(fileExtension: url.pathExtension) ?? TrackFileFormat(sniffing: data),
              let parsed = try? TrackFile.parse(data: data, format: format),
              TrackOrigin.read(parsed).verdict == .planned else { return nil }
        return (data, parsed.name ?? url.deletingPathExtension().lastPathComponent)
    }

    /// `nil` si se ha cortado (sin conexión) o ya había otra tanda en marcha.
    private func importBatch(_ files: [URL], fromInbox: Bool) async -> (outcomes: [ActivitySync.Outcome], failures: [String])? {
        guard !isImportingBatch else { return nil }
        isImportingBatch = true
        defer { isImportingBatch = false }
        var result: (outcomes: [ActivitySync.Outcome], failures: [String])?
        await withBackgroundTime {
            do {
                result = try await self.sync.importFiles(files, fromInbox: fromInbox, progress: self.report)
            } catch {
                self.clearProgress(of: .files)
                self.errorMessage = error is URLError
                    ? "Se ha cortado la conexión. Vuelve a importarlos: lo que ya está subido no se duplica."
                    : error.localizedDescription
            }
        }
        await load()
        return result
    }

    private(set) var isImportingBatch = false

    func connectHealth() async {
        do {
            try await sync.healthKit.requestAuthorization()
            healthConnected = true
            AppServices.shared.startHealthObserver()
            await syncHealth()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func syncHealth() async {
        guard healthConnected else { return }
        // Con el iPhone bloqueado (o aún desbloqueándose) Salud no deja leer: se espera al desbloqueo
        guard UIApplication.shared.isProtectedDataAvailable else {
            pendingHealthSync = true
            return
        }
        pendingHealthSync = false
        isSyncingHealth = true
        defer { isSyncingHealth = false }
        await withBackgroundTime {
            do {
                try await self.sync.syncHealth(progress: self.report)
            } catch where HealthKitService.isLockedError(error) {
                // Se bloqueó a mitad: sigue al desbloquear, con lo que falte
                self.pendingHealthSync = true
                self.clearProgress(of: .health)
            } catch {
                self.clearProgress(of: .health)
                if UIApplication.shared.applicationState == .active {
                    self.errorMessage = "No se pudieron sincronizar los entrenos de Apple Health: \(error.localizedDescription)"
                }
            }
        }
        await load()
    }

    // MARK: Progreso

    /// La sincronización en curso (o la que acaba de terminar, unos segundos).
    private(set) var syncProgress: SyncProgress?

    private var report: ActivitySync.ProgressHandler {
        { [weak self] progress in
            guard let self else { return }
            withAnimation(Theme.Motion.spring) { self.syncProgress = progress }
            if progress.phase == .done {
                // El resumen se queda unos segundos y luego se va
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(progress.total == 0 ? 1.5 : 6))
                    guard let self, self.syncProgress == progress else { return }
                    withAnimation(Theme.Motion.spring) { self.syncProgress = nil }
                }
            }
        }
    }

    private func clearProgress(of source: SyncProgress.Source) {
        guard syncProgress?.source == source else { return }
        withAnimation(Theme.Motion.spring) { syncProgress = nil }
    }

    /// Pide a iOS tiempo para terminar aunque se bloquee el iPhone o se cambie de app. Si no le da
    /// tiempo, programa una tarea en segundo plano que sigue después con lo que falte.
    private func withBackgroundTime(_ work: @MainActor () async -> Void) async {
        let box = BackgroundTaskBox()
        box.id = UIApplication.shared.beginBackgroundTask(withName: "sarrio-sync") {
            MainActor.assumeIsolated {
                BackgroundSync.schedule()
                if box.id != .invalid { UIApplication.shared.endBackgroundTask(box.id) }
                box.id = .invalid
            }
        }
        await work()
        if box.id != .invalid { UIApplication.shared.endBackgroundTask(box.id) }
        box.id = .invalid
    }

    /// Hay una sincronización con Salud pendiente de que se desbloquee el iPhone.
    private(set) var pendingHealthSync = false

    // MARK: Polar

    /// Polar: conectado y si el servidor tiene Polar configurado.
    private(set) var polarConnected = false
    private(set) var polarAvailable = false
    private(set) var isSyncingPolar = false
    private let polarConnector = PolarConnector()

    func refreshProviders() async {
        guard let polar = try? await api.providers().first(where: { $0.provider == "polar" }) else { return }
        polarConnected = polar.connected
        polarAvailable = polar.configured
    }

    func connectPolar() async {
        do {
            let target = try await api.polarConnectURL()
            guard try await polarConnector.connect(url: target.url, callbackScheme: target.callbackScheme) else { return }
            polarConnected = true
            await syncPolar()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Devuelve cuántas salidas nuevas ha subido.
    @discardableResult
    func syncPolar() async -> Int {
        // Al arrancar aún no se sabe si Polar está conectado (llega con `load()`): se pregunta antes
        if !polarConnected { await refreshProviders() }
        guard polarConnected, !isSyncingPolar else { return 0 }
        isSyncingPolar = true
        defer { isSyncingPolar = false }
        var outcomes: [ActivitySync.Outcome] = []
        await withBackgroundTime {
            do {
                outcomes = try await self.sync.syncPolar(progress: self.report)
            } catch let error as APIError where error == .http(status: 409, code: "polar_revoked") || error == .http(status: 409, code: "polar_not_connected") {
                self.polarConnected = false
                self.clearProgress(of: .polar)
                self.errorMessage = error.localizedDescription
            } catch {
                self.clearProgress(of: .polar)
                // Cortada por iOS en segundo plano: la tarea programada sigue con lo que falte
                if UIApplication.shared.applicationState == .active {
                    self.errorMessage = "No se pudieron traer los entrenos de Polar: \(error.localizedDescription)"
                } else {
                    BackgroundSync.schedule()
                }
            }
        }
        await load()
        // Sin la app delante (la despertó el aviso de Polar o una tarea de fondo): una notificación
        let added = outcomes.filter(\.isNew).count
        guard UIApplication.shared.applicationState == .active else {
            OutingNotifier.post(outcomes)
            return added
        }
        // Como al importar un archivo: la ficha de la salida nueva. Con cumbres ya salta la celebración;
        // sin ellas, la ficha de la más reciente
        if !outcomes.contains(where: Self.celebrated),
           let latest = outcomes.filter({ $0.isNew }).max(by: { $0.activity.startAt < $1.activity.startAt }) {
            lastImport = latest
        }
        return added
    }

    func disconnectPolar() async {
        do {
            try await api.disconnectPolar()
            polarConnected = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func disconnectHealth() {
        sync.healthKit.disconnect()
        healthConnected = false
    }

    func delete(_ activity: Activity) async {
        do {
            try await api.deleteActivity(id: activity.id)
            activities.removeAll { $0.id == activity.id }
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func update(_ activity: Activity, visibility: Visibility) async {
        do {
            let updated = try await api.updateActivity(id: activity.id, ActivityUpdate(visibility: visibility))
            if let index = activities.firstIndex(where: { $0.id == activity.id }) {
                activities[index] = updated.activity
                activities[index].ascents = updated.ascents
            }
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Identificador de la tarea de segundo plano en curso (lo comparten la sincronización y su caducidad).
private final class BackgroundTaskBox: @unchecked Sendable {
    var id = UIBackgroundTaskIdentifier.invalid
}
