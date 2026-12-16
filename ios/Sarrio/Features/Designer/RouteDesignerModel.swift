import CoreLocation
import Foundation
import Observation
import SarrioKit
import SwiftUI

/// El diseñador de rutas: el diseño que se edita (con deshacer y rehacer), su cálculo al vuelo sobre
/// los senderos de la zona, las sugerencias y guardarlo con nombre.
@MainActor
@Observable
final class RouteDesignerModel {
    enum Status: Equatable {
        case idle
        case loading(DesignerLoading)
        case failed(String)
    }

    enum ColorMode: String, CaseIterable, Identifiable {
        case slope, surface, kind
        var id: String { rawValue }
        var title: String {
            switch self {
            case .slope: "Pendiente"
            case .surface: "Superficie"
            case .kind: "Tipo de camino"
            }
        }
    }

    private(set) var design = RouteDesign()
    private(set) var result: DesignResult?
    /// Para el perfil de elevación.
    private(set) var plan: ReplayPlan?
    private(set) var status: Status = .idle
    private(set) var computing = false
    private(set) var overlay: TrailOverlay?
    /// Sube cada vez que cambia lo dibujado (para no redibujar el mapa sin necesidad).
    private(set) var overlayVersion = 0
    private(set) var resultVersion = 0
    private(set) var mapPeaks: [Peak] = []
    /// Las mejores salidas hacia la primera cima.
    private(set) var starts: [RouteSuggestions.Start] = []
    private(set) var markedRoutes: [RouteSuggestions.NearbyRoute] = []
    var colorMode: ColorMode = .slope { didSet { resultVersion += 1 } }
    var showTrails = true
    var profileFraction: Double?
    var selectedPlace: TrailPlace?
    /// Pide al mapa que encuadre la ruta.
    private(set) var fitToken = 0
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// Pregunta antes de cerrar con cambios sin guardar.
    var confirmingClose = false

    /// La ruta guardada que se está editando (nil: una nueva).
    let editing: PlannedRoute?
    let center: CLLocationCoordinate2D

    private let engine = DesignerEngine()
    private let peakPackStore: PeakPackStore
    private var undoStack: [RouteDesign] = []
    private var redoStack: [RouteDesign] = []
    private var recomputeTask: Task<Void, Never>?
    private var loadedPeaksAround: GeoPoint?
    private var startsTarget: GeoPoint?
    private var trackDistances: [Double] = []
    /// La carga de zona en marcha (una a la vez).
    private var areaTask: Task<Void, Never>?
    /// Donde se paró el mapa por última vez (para reintentar sin puntos).
    private var lastCameraPoint: GeoPoint?
    /// Lo último guardado (o lo que se abrió), para avisar antes de perder cambios.
    private var savedDesign = RouteDesign()

    init(peakPackStore: PeakPackStore, center: CLLocationCoordinate2D, peak: PeakRef?, editing: PlannedRoute?) {
        self.peakPackStore = peakPackStore
        self.center = center
        self.editing = editing
        if let editing, let waypoints = editing.waypoints, !waypoints.isEmpty {
            design = RouteDesign(
                waypoints: waypoints,
                ending: editing.stats?.ending.flatMap(RouteDesign.Ending.init(rawValue:)) ?? .otherWay,
                profile: editing.stats?.profile ?? RouteProfile()
            )
        } else if let peak {
            design.waypoints = [Self.summit(peak.lat, peak.lon, name: peak.displayName, id: peak.id, ele: peak.ele)]
        }
        savedDesign = design
    }

    // MARK: - Estado

    /// La ruta empieza en una salida (sin ella no se puede trazar).
    var hasStart: Bool { design.waypoints.first.map { $0.kind == .start || $0.kind == .parking } ?? false }
    var analysis: RouteAnalysis? { result?.analysis }
    var route: DesignedRoute? { result?.route }
    var isLoading: Bool { if case .loading = status { true } else { false } }
    /// Hay algo hecho que aún no se ha guardado.
    var hasUnsavedChanges: Bool { design != savedDesign && design.waypoints.count >= 2 }

    /// La primera cima (o el último punto): hacia donde se buscan salidas.
    private var mainTarget: GeoPoint? {
        (design.waypoints.first { $0.kind == .summit } ?? (hasStart ? design.waypoints.dropFirst().last : design.waypoints.last))?.point
    }

    /// El punto del mapa que corresponde al dedo en el perfil.
    var scrubPoint: GeoPoint? {
        guard let fraction = profileFraction, let track = analysis?.track, track.count >= 2,
              let total = trackDistances.last, total > 0 else { return nil }
        let target = fraction * total
        var lo = 0, hi = trackDistances.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if trackDistances[mid] <= target { lo = mid } else { hi = mid }
        }
        let span = trackDistances[hi] - trackDistances[lo]
        let t = span > 0 ? (target - trackDistances[lo]) / span : 0
        let a = track[lo], b = track[hi]
        return GeoPoint(lat: a.latitude + (b.latitude - a.latitude) * t, lon: a.longitude + (b.longitude - a.longitude) * t)
    }

    /// «Moncayo desde el aparcamiento de Agramonte».
    var suggestedName: String {
        let summits = design.waypoints.filter { $0.kind == .summit }.compactMap(\.name)
        let start = design.waypoints.first.flatMap { $0.kind == .start || $0.kind == .parking ? $0.name : nil }
        let what: String
        if let highest = design.waypoints.filter({ $0.kind == .summit }).max(by: { ($0.ele ?? 0) < ($1.ele ?? 0) })?.name {
            what = summits.count > 1 ? summits.joined(separator: ", ") : highest
        } else if let marked = analysis?.markedRoutes.first, let routes = analysis?.routes, routes.indices.contains(marked.key) {
            what = routes[marked.key].label
        } else {
            what = "Mi ruta"
        }
        return start.map { "\(what) desde \($0.lowercased().hasPrefix("aparcamiento") ? "el " + $0.lowercased() : $0)" } ?? what
    }

    // MARK: - Arrancar

    func start() async {
        await loadPeaks(around: GeoPoint(lat: center.latitude, lon: center.longitude))
        await ensureArea(for: design.waypoints.map(\.point).isEmpty ? [GeoPoint(lat: center.latitude, lon: center.longitude)] : design.waypoints.map(\.point))
        await recompute()
        fitToken += 1
    }

    /// El mapa se ha parado: los picos de la zona y, si aún no hay ruta, sus senderos (para verlos
    /// antes de empezar). Muy alejado, nada.
    func cameraIdle(at point: GeoPoint, zoom: Double) async {
        guard zoom >= 10.5 else { return }
        lastCameraPoint = point
        await loadPeaks(around: point)
        if design.waypoints.isEmpty, !isLoading { await ensureArea(for: [point]) }
    }

    /// Los picos de la zona para el mapa (los más altos, para no llenarlo).
    func loadPeaks(around point: GeoPoint) async {
        if let loaded = loadedPeaksAround, Geo.distance(loaded.lat, loaded.lon, point.lat, point.lon) < 3_000 { return }
        loadedPeaksAround = point
        let d = 8_000.0 / 111_195
        let k = cos(point.lat * .pi / 180)
        let corners = [
            TrackPoint(latitude: point.lat - d, longitude: point.lon - d / k),
            TrackPoint(latitude: point.lat + d, longitude: point.lon + d / k),
        ]
        let peaks = (try? await peakPackStore.candidates(for: corners)) ?? []
        // Sin perder las elegidas aunque no estén entre las más altas
        let chosen = Set(design.waypoints.compactMap(\.peakId))
        let top = peaks.sorted { ($0.ele ?? 0) > ($1.ele ?? 0) }.prefix(60)
        mapPeaks = Array(top) + peaks.filter { chosen.contains($0.id) && !top.contains($0) }
    }

    // MARK: - Editar

    /// Toca el mapa: la salida si aún no hay, o un punto nuevo al final.
    func tapMap(_ coordinate: CLLocationCoordinate2D) {
        let point = GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude)
        if !hasStart {
            setStart(point, name: nil, kind: .start)
        } else {
            apply { $0.waypoints.append(RouteDesign.Waypoint(point: point, kind: .via)) }
        }
    }

    /// Toca la ruta: un punto nuevo en medio, en la etapa que toca.
    func tapRoute(_ coordinate: CLLocationCoordinate2D) {
        guard let route else { return tapMap(coordinate) }
        let point = GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude)
        let insertAt = insertionIndex(for: point, in: route)
        apply { $0.waypoints.insert(RouteDesign.Waypoint(point: point, kind: .via), at: insertAt) }
    }

    /// Toca una cima: la añade donde menos alarga la ruta, o la quita si ya estaba.
    func tapPeak(_ peak: Peak) {
        if let index = design.waypoints.firstIndex(where: { $0.peakId == peak.id }) {
            apply { $0.waypoints.remove(at: index) }
            return
        }
        let waypoint = Self.summit(peak.lat, peak.lon, name: peak.nameEs ?? peak.name, id: peak.id, ele: peak.ele)
        let at = bestInsertion(for: waypoint.point)
        apply { $0.waypoints.insert(waypoint, at: at) }
    }

    func setStart(_ point: GeoPoint, name: String?, kind: RouteDesign.Waypoint.Kind) {
        let waypoint = RouteDesign.Waypoint(point: point, kind: kind, name: name)
        apply { design in
            if let first = design.waypoints.first, first.kind == .start || first.kind == .parking {
                design.waypoints[0] = waypoint
            } else {
                design.waypoints.insert(waypoint, at: 0)
            }
        }
    }

    func useStart(_ start: RouteSuggestions.Start) {
        setStart(start.place.point, name: start.place.title, kind: start.place.kind == .parking ? .parking : .start)
    }

    func usePlace(_ place: TrailPlace) {
        selectedPlace = nil
        if place.kind.isStart {
            setStart(place.point, name: place.title, kind: place.kind == .parking ? .parking : .start)
        } else {
            let waypoint = RouteDesign.Waypoint(point: place.point, kind: .via, name: place.title)
            let at = bestInsertion(for: place.point)
            apply { $0.waypoints.insert(waypoint, at: at) }
        }
    }

    func move(_ id: UUID, to coordinate: CLLocationCoordinate2D) {
        guard let index = design.waypoints.firstIndex(where: { $0.id == id }) else { return }
        apply { design in
            design.waypoints[index].point = GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude)
            // Un punto movido ya no es la cima ni el aparcamiento que era
            if design.waypoints[index].kind == .summit || design.waypoints[index].kind == .parking {
                design.waypoints[index].kind = index == 0 ? .start : .via
                design.waypoints[index].peakId = nil
                design.waypoints[index].ele = nil
                design.waypoints[index].name = nil
            }
        }
    }

    func remove(_ id: UUID) {
        apply { $0.waypoints.removeAll { $0.id == id } }
    }

    func reorder(from source: IndexSet, to destination: Int) {
        apply { $0.waypoints.move(fromOffsets: source, toOffset: destination) }
    }

    func toggleMode(_ id: UUID) {
        guard let index = design.waypoints.firstIndex(where: { $0.id == id }) else { return }
        apply { $0.waypoints[index].mode = $0.waypoints[index].mode == .trails ? .straight : .trails }
    }

    func setEnding(_ ending: RouteDesign.Ending) {
        guard ending != design.ending else { return }
        apply { $0.ending = ending }
    }

    func setProfile(_ change: (inout RouteProfile) -> Void) {
        var profile = design.profile
        change(&profile)
        guard profile != design.profile else { return }
        apply { $0.profile = profile }
    }

    func useNearbyPeak(_ nearby: RouteSuggestions.NearbyPeak) {
        let peak = nearby.peak
        let waypoint = Self.summit(peak.lat, peak.lon, name: peak.nameEs ?? peak.name, id: peak.id, ele: peak.ele)
        apply { $0.waypoints.insert(waypoint, at: min(nearby.insertAt, $0.waypoints.count)) }
    }

    func useAlternative(_ alternative: RouteSuggestions.Alternative) {
        switch alternative {
        case .otherWayBack: setEnding(.otherWay)
        case .avoidPrivate: setProfile { $0.avoidPrivate = true }
        }
    }

    /// Seguir una ruta señalizada entera.
    func follow(_ nearby: RouteSuggestions.NearbyRoute) {
        let profile = design.profile
        apply { $0 = RouteDesign.following(nearby.line, name: nearby.route.label, profile: profile) }
        fitToken += 1
    }

    func clear() {
        apply { $0.waypoints.removeAll() }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(design)
        design = previous
        afterChange()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(design)
        design = next
        afterChange()
    }

    func refit() { fitToken += 1 }

    private func apply(_ change: (inout RouteDesign) -> Void) {
        var next = design
        change(&next)
        guard next != design else { return }
        undoStack.append(design)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        design = next
        afterChange()
    }

    private func afterChange() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        recomputeTask?.cancel()
        recomputeTask = Task { [weak self] in
            // Un respiro: si se sigue editando, se calcula solo lo último
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            await self?.recompute()
        }
    }

    // MARK: - Calcular

    private func recompute() async {
        let current = design
        let points = current.waypoints.map(\.point)
        if !points.isEmpty { await ensureArea(for: points) }
        guard current == design else { return }

        if hasStart, current.waypoints.count >= 2 {
            computing = true
            let computed = await engine.compute(current, peaks: mapPeaks)
            computing = false
            guard current == design else { return }
            result = computed
            if let track = computed?.analysis.track {
                plan = ReplayPlan(track: track, summits: current.waypoints.filter { $0.kind == .summit }.map(\.point))
                var distances = [0.0]
                for (a, b) in zip(track, track.dropFirst()) { distances.append(distances[distances.count - 1] + Geo.distance(a, b)) }
                trackDistances = distances
            } else {
                plan = nil
                trackDistances = []
            }
        } else {
            result = nil
            plan = nil
            trackDistances = []
        }
        resultVersion += 1
        await refreshSuggestions()
    }

    /// Salidas hacia la primera cima y rutas señalizadas cercanas (solo si cambia el destino).
    private func refreshSuggestions() async {
        guard let target = mainTarget ?? design.waypoints.first?.point else {
            starts = []
            return
        }
        if let previous = startsTarget, Geo.distance(previous.lat, previous.lon, target.lat, target.lon) < 50 { return }
        startsTarget = target
        starts = await engine.starts(toward: target, profile: design.profile)
        markedRoutes = await engine.markedRoutes(near: target)
    }

    /// Una salida sugerida que llega antes que la elegida (más de 10 min).
    var fasterStart: (start: RouteSuggestions.Start, saving: TimeInterval)? {
        guard hasStart, let analysis, let summitIndex = design.waypoints.firstIndex(where: { $0.kind == .summit }),
              summitIndex < analysis.waypointTimes.count else { return nil }
        let current = analysis.waypointTimes[summitIndex]
        guard let best = starts.first, current - best.duration > 600,
              let first = design.waypoints.first,
              Geo.distance(first.lat, first.lon, best.place.point.lat, best.place.point.lon) > 150 else { return nil }
        return (best, current - best.duration)
    }

    // MARK: - Zona

    /// Descarga la zona si los puntos se salen de la que hay (hasta unos 38 km de lado). Una carga a la
    /// vez: si hay otra en marcha, se espera y después se mira si aún falta algo.
    private func ensureArea(for points: [GeoPoint]) async {
        while let running = areaTask { await running.value }
        if await engine.covers(points, margin: 400) { return }
        if areaTask != nil { return await ensureArea(for: points) }
        let task = Task { @MainActor in
            await self.loadArea(for: points)
            self.areaTask = nil
        }
        areaTask = task
        await task.value
    }

    private func loadArea(for points: [GeoPoint]) async {
        guard let needed = DesignerEngine.Bounds.around(points, margin: points.count == 1 ? 5_000 : 3_000) else { return }
        var area = needed
        if let current = await engine.bounds, current.union(needed).span <= 0.34 { area = current.union(needed) }
        guard area.span <= 0.36 else {
            status = .failed("La ruta abarca demasiada zona (más de unos 40 km). Acerca los puntos.")
            return
        }
        status = .loading(.starting)
        do {
            overlay = try await engine.load(area) { [weak self] phase in
                Task { @MainActor in
                    // Un aviso que llega tarde no vuelve a poner «cargando»
                    guard let self, self.isLoading else { return }
                    self.status = .loading(phase)
                }
            }
            overlayVersion += 1
            status = .idle
            startsTarget = nil
            await loadPeaks(around: area.center)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func retry() {
        status = .idle
        if design.waypoints.isEmpty {
            // Aún sin ruta: la zona que se estaba mirando
            let point = lastCameraPoint ?? GeoPoint(lat: center.latitude, lon: center.longitude)
            Task { await ensureArea(for: [point]) }
        } else {
            afterChange()
        }
    }

    // MARK: - Guardar

    func save(name: String, sport: SportType, store: PlannedRoutesStore) async -> PlannedRoute? {
        guard let analysis else { return nil }
        var stats = analysis.stats
        stats.ending = design.ending.rawValue
        stats.profile = design.profile
        let saved = design
        let route = await store.saveDesigned(
            points: analysis.track,
            title: name,
            sport: sport,
            peakIds: saved.waypoints.compactMap(\.peakId),
            waypoints: saved.waypoints,
            stats: stats,
            editing: editing
        )
        if route != nil { savedDesign = saved }
        return route
    }

    // MARK: - Ayudas

    private static func summit(_ lat: Double, _ lon: Double, name: String, id: Int64, ele: Double?) -> RouteDesign.Waypoint {
        RouteDesign.Waypoint(point: GeoPoint(lat: lat, lon: lon), kind: .summit, name: name, peakId: id, ele: ele)
    }

    /// Dónde meter un punto para alargar lo menos posible (en línea recta entre puntos).
    private func bestInsertion(for point: GeoPoint) -> Int {
        let waypoints = design.waypoints
        guard !waypoints.isEmpty else { return 0 }
        func d(_ a: GeoPoint, _ b: GeoPoint) -> Double { Geo.distance(a.lat, a.lon, b.lat, b.lon) }
        var best = (cost: Double.infinity, index: waypoints.count)
        let first = hasStart ? 1 : 0
        for i in first ... waypoints.count {
            let previous = i > 0 ? waypoints[i - 1].point : nil
            let next = i < waypoints.count ? waypoints[i].point : nil
            var cost = 0.0
            switch (previous, next) {
            case let (p?, n?): cost = d(p, point) + d(point, n) - d(p, n)
            case let (p?, nil): cost = d(p, point)
            case let (nil, n?): cost = d(point, n)
            default: cost = 0
            }
            if cost < best.cost { best = (cost, i) }
        }
        return best.index
    }

    /// La etapa de la ruta que pasa más cerca de un punto (en la vuelta, al final).
    private func insertionIndex(for point: GeoPoint, in route: DesignedRoute) -> Int {
        var best = (distance: Double.infinity, segment: 0)
        for i in 0 ..< max(0, route.points.count - 1) {
            let a = route.points[i], b = route.points[i + 1]
            let mid = GeoPoint(lat: (a.lat + b.lat) / 2, lon: (a.lon + b.lon) / 2)
            let d = min(Geo.distance(a.lat, a.lon, point.lat, point.lon), Geo.distance(mid.lat, mid.lon, point.lat, point.lon))
            if d < best.distance { best = (d, i) }
        }
        if let returnStart = route.returnStart, best.segment >= returnStart { return design.waypoints.count }
        return max(1, route.waypointIndices.firstIndex { $0 > best.segment } ?? design.waypoints.count)
    }
}
