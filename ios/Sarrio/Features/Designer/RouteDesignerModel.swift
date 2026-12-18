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

    /// El paso en que está: elegir adónde, ver las rutas que llegan, elegir la salida a mano o editar.
    enum Stage: Equatable {
        case destination
        case suggestions
        case manual(ManualStep)
        case editing
    }

    /// Lo que pone el próximo toque en el mapa al elegir a mano: la salida o dónde acabar (solo ida).
    enum ManualStep: Equatable { case start, end }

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

    private(set) var stage: Stage = .destination {
        // Las rutas sugeridas solo se ven en su paso
        didSet {
            guard oldValue != stage else { return }
            approachVersion += 1
            marking = nil
        }
    }
    /// Adónde se quiere ir: la cima o el punto elegido al empezar.
    private(set) var destination: RouteDesign.Waypoint?
    /// Las rutas sugeridas hasta el destino.
    private(set) var approaches: [ApproachOption] = []
    /// Dónde va la etiqueta con el tiempo de cada una.
    private(set) var approachLabels: [GeoPoint] = []
    private(set) var findingApproaches = false
    /// Sube al cambiar las rutas sugeridas o la elegida (para redibujarlas).
    private(set) var approachVersion = 0
    var selectedApproach = 0 { didSet { approachVersion += 1 } }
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
            stage = .editing
        } else if let peak {
            // Con la cima ya elegida, directos a las rutas que llegan
            destination = Self.summit(peak.lat, peak.lon, name: peak.displayName, id: peak.id, ele: peak.ele)
            stage = .suggestions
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

    /// Las cimas que se ven en el mapa según el paso: eligiendo adónde, las de la zona (el mapa deja las
    /// principales según el zoom); con destino, él y las 3 más altas a menos de 3 km; editando, las de
    /// la ruta, las que quedan cerca y el destino.
    var visiblePeaks: [Peak] {
        switch stage {
        case .destination:
            return mapPeaks
        case .suggestions, .manual:
            guard let destination else { return [] }
            let target = mapPeaks.filter { $0.id == destination.peakId }
            let near = mapPeaks.filter {
                $0.id != destination.peakId && Geo.distance($0.lat, $0.lon, destination.lat, destination.lon) < 3_000
            }
            return target + near.sorted { ($0.ele ?? 0) > ($1.ele ?? 0) }.prefix(3)
        case .editing:
            let nearby = result?.nearbyPeaks.map(\.peak) ?? []
            let ids = Set(design.waypoints.compactMap(\.peakId) + [destination?.peakId].compactMap { $0 })
            let shown = mapPeaks.filter { ids.contains($0.id) }
            return shown + nearby.filter { peak in !shown.contains { $0.id == peak.id } }
        }
    }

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
        if stage == .suggestions, let destination {
            fitToken += 1
            await findApproaches(to: destination)
            return
        }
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
        if stage == .destination, !isLoading { await ensureArea(for: [point]) }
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
        let chosen = Set(design.waypoints.compactMap(\.peakId) + [destination?.peakId].compactMap { $0 })
        let top = peaks.sorted { ($0.ele ?? 0) > ($1.ele ?? 0) }.prefix(60)
        mapPeaks = Array(top) + peaks.filter { chosen.contains($0.id) && !top.contains($0) }
    }

    // MARK: - Editar

    /// Toca el mapa. Al empezar, el destino; eligiendo a mano, la salida o el final; editando, la
    /// salida si aún no hay o un punto nuevo al final.
    func tapMap(_ coordinate: CLLocationCoordinate2D) {
        let point = GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude)
        switch stage {
        case .destination:
            chooseDestination(RouteDesign.Waypoint(point: point, kind: .via))
        case .suggestions:
            break
        case let .manual(step):
            placeManually(RouteDesign.Waypoint(point: point, kind: step == .start ? .start : .via), step: step)
        case .editing:
            if let mark = marking {
                markInEditor(RouteDesign.Waypoint(point: point, kind: mark == .start ? .start : .via), mark)
            } else if !hasStart {
                setStart(point, name: nil, kind: .start)
            } else {
                apply { $0.waypoints.append(RouteDesign.Waypoint(point: point, kind: .via)) }
            }
        }
    }

    /// Toca la ruta: un punto nuevo en medio, en la etapa que toca.
    func tapRoute(_ coordinate: CLLocationCoordinate2D) {
        guard stage == .editing, let route else { return tapMap(coordinate) }
        let point = GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude)
        let insertAt = insertionIndex(for: point, in: route)
        apply { $0.waypoints.insert(RouteDesign.Waypoint(point: point, kind: .via), at: insertAt) }
    }

    /// Toca una cima. Al empezar, es el destino; eligiendo a mano el final, se acaba en ella; editando,
    /// la añade donde menos alarga la ruta, o la quita si ya estaba.
    func tapPeak(_ peak: Peak) {
        let summit = Self.summit(peak.lat, peak.lon, name: peak.nameEs ?? peak.name, id: peak.id, ele: peak.ele)
        switch stage {
        case .destination, .suggestions:
            // La misma cima otra vez: nada que buscar
            guard destination?.peakId != peak.id else { return }
            return chooseDestination(summit)
        case .manual(.end):
            return placeManually(summit, step: .end)
        case .manual(.start):
            return
        case .editing:
            if marking == .end { return markInEditor(summit, .end) }
        }
        if let index = design.waypoints.firstIndex(where: { $0.peakId == peak.id }) {
            apply { $0.waypoints.remove(at: index) }
            return
        }
        let at = bestInsertion(for: summit.point)
        apply { $0.waypoints.insert(summit, at: at) }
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

    /// Toca un sitio del mapa (aparcamiento, fuente, refugio…).
    func tapPlace(_ place: TrailPlace) {
        switch stage {
        case .destination:
            // Un refugio, una fuente o un mirador pueden ser el destino; un aparcamiento, no
            guard !place.kind.isStart else { return }
            chooseDestination(RouteDesign.Waypoint(point: place.point, kind: .via, name: place.title))
        case .suggestions:
            // Una salida del mapa que no está entre las sugeridas: elegirla a mano
            guard place.kind.isStart else { return }
            chooseStartMyself()
            placeManually(Self.startWaypoint(place), step: .start)
        case let .manual(step):
            placeManually(step == .start ? Self.startWaypoint(place) : RouteDesign.Waypoint(point: place.point, kind: .via, name: place.title), step: step)
        case .editing:
            if let mark = marking {
                markInEditor(mark == .start ? Self.startWaypoint(place) : RouteDesign.Waypoint(point: place.point, kind: .via, name: place.title), mark)
            } else {
                selectedPlace = place
            }
        }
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
        guard stage == .editing, let index = design.waypoints.firstIndex(where: { $0.id == id }) else { return }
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

    /// Empezar de nuevo: otra vez a elegir adónde.
    func clear() {
        changeDestination()
    }

    // MARK: - Antes de editar: adónde, las rutas que llegan y la salida a mano

    /// Elige adónde ir y busca las rutas que llegan.
    func chooseDestination(_ waypoint: RouteDesign.Waypoint) {
        destination = waypoint
        stage = .suggestions
        selectedPlace = nil
        setDesign(RouteDesign(profile: design.profile))
        fitToken += 1
        Task { await findApproaches(to: waypoint) }
    }

    /// Vuelve a elegir adónde ir.
    func changeDestination() {
        destination = nil
        approaches = []
        approachLabels = []
        findingApproaches = false
        approachVersion += 1
        selectedPlace = nil
        stage = .destination
        setDesign(RouteDesign(profile: design.profile))
    }

    private func findApproaches(to target: RouteDesign.Waypoint) async {
        findingApproaches = true
        approaches = []
        approachLabels = []
        approachVersion += 1
        // Las salidas pueden estar lejos (Ordesa queda a 9 km del Monte Perdido): toda la zona
        // alrededor del destino y, si no sale ninguna, más grande
        var found: [ApproachOption] = []
        for reach in [6_000.0, 11_000.0] {
            await ensureArea(for: [target.point], margin: reach)
            guard destination == target else { return }
            if case .failed = status { break }
            found = await engine.approaches(to: target, profile: design.profile)
            guard destination == target else { return }
            if !found.isEmpty { break }
        }
        approaches = found
        approachLabels = RouteSuggestions.labelPoints(for: found.map(\.approach.outbound), avoid: [target.point])
        selectedApproach = 0
        findingApproaches = false
        approachVersion += 1
        if stage == .suggestions, !found.isEmpty { fitToken += 1 }
    }

    /// Una ruta sugerida, al editor: su salida, el destino y vuelta por el mismo camino.
    func useApproach(_ index: Int) {
        guard approaches.indices.contains(index) else { return }
        var next = approaches[index].approach.design
        next.profile = design.profile
        stage = .editing
        setDesign(next)
        fitToken += 1
    }

    /// En vez de una sugerida, elegir uno la salida (y dónde acabar si es solo ida).
    func chooseStartMyself() {
        guard let destination else { return }
        stage = .manual(.start)
        setDesign(RouteDesign(waypoints: [destination], ending: .sameWay, profile: design.profile))
    }

    func setManualStep(_ step: ManualStep) {
        guard case .manual = stage else { return }
        stage = .manual(step)
    }

    /// La salida elegida a mano.
    var manualStart: RouteDesign.Waypoint? { hasStart ? design.waypoints.first : nil }

    /// Dónde se acaba (solo ida).
    var manualEnd: RouteDesign.Waypoint? {
        guard design.ending == .none, design.waypoints.count >= 2, let last = design.waypoints.last,
              last.id != destination?.id else { return nil }
        return last
    }

    /// Lista para editar: con salida y, si es solo ida, con final.
    var manualReady: Bool { hasStart && (design.ending != .none || manualEnd != nil) && analysis != nil }

    // MARK: Misma salida que llegada

    /// Editando: lo que pone el próximo toque en el mapa (la salida o la llegada), si se ha pedido.
    private(set) var marking: ManualStep?
    /// La vuelta de antes de apagar «Misma salida que llegada», para volver a ella.
    private var lastLoopEnding: RouteDesign.Ending = .sameWay

    /// Se vuelve a la salida (ida y vuelta o circular); si no, se acaba en la llegada.
    var sameStartAndEnd: Bool { design.ending != .none }

    /// La llegada cuando no es la salida: el último punto.
    var arrival: RouteDesign.Waypoint? {
        guard design.ending == .none, design.waypoints.count >= 2, let last = design.waypoints.last,
              stage == .editing || last.id != destination?.id else { return nil }
        return last
    }

    /// Se está esperando el toque que marca la salida o la llegada.
    func isMarking(_ step: ManualStep) -> Bool {
        switch stage {
        case let .manual(current): !sameStartAndEnd && current == step
        case .editing: marking == step
        default: false
        }
    }

    func setSameStartAndEnd(_ on: Bool) {
        guard on != sameStartAndEnd else { return }
        if !on { lastLoopEnding = design.ending }
        switch stage {
        case .manual:
            setManualEnding(on ? lastLoopEnding : .none)
        case .editing:
            setEnding(on ? lastLoopEnding : .none)
            marking = on ? nil : .end
        default:
            break
        }
    }

    /// Pide marcar la salida o la llegada con el próximo toque.
    func mark(_ step: ManualStep) {
        switch stage {
        case .manual: setManualStep(step)
        case .editing: marking = marking == step ? nil : step
        default: break
        }
    }

    /// Editando: la salida sustituye al primer punto; la llegada, al último si era un paso (si no, se añade).
    private func markInEditor(_ waypoint: RouteDesign.Waypoint, _ step: ManualStep) {
        marking = nil
        switch step {
        case .start:
            setStart(waypoint.point, name: waypoint.name, kind: waypoint.kind == .parking ? .parking : .start)
        case .end:
            apply { design in
                if design.waypoints.count >= 2, let last = design.waypoints.last, last.kind == .via {
                    design.waypoints[design.waypoints.count - 1] = waypoint
                } else {
                    design.waypoints.append(waypoint)
                }
                design.ending = .none
            }
        }
    }

    func setManualEnding(_ ending: RouteDesign.Ending) {
        guard case .manual = stage, let destination else { return }
        var next = design
        next.ending = ending
        next.waypoints = [manualStart, destination, ending == .none ? manualEnd : nil].compactMap { $0 }
        setDesign(next)
        stage = .manual(ending == .none && hasStart && manualEnd == nil ? .end : .start)
    }

    /// Pone la salida o el final elegidos y pasa a lo siguiente que falte.
    private func placeManually(_ waypoint: RouteDesign.Waypoint, step: ManualStep) {
        guard let destination else { return }
        var start = manualStart, end = manualEnd
        if step == .start { start = waypoint } else { end = waypoint }
        var next = design
        next.waypoints = [start, destination, design.ending == .none ? end : nil].compactMap { $0 }
        setDesign(next)
        if step == .start, design.ending == .none, end == nil { stage = .manual(.end) }
    }

    /// Con la salida (y el final) elegidos: al editor.
    func finishManual() {
        guard case .manual = stage, hasStart else { return }
        stage = .editing
        fitToken += 1
    }

    /// Un paso atrás: de la salida a mano a las sugeridas; de las sugeridas, a elegir adónde.
    func back() {
        switch stage {
        case .manual:
            stage = .suggestions
            setDesign(RouteDesign(profile: design.profile))
            approachVersion += 1
            fitToken += 1
        case .suggestions:
            changeDestination()
        case .destination, .editing:
            break
        }
    }

    /// Cambia el diseño sin pasar por deshacer (los pasos antes de editar).
    private func setDesign(_ next: RouteDesign) {
        guard next != design else { return }
        design = next
        undoStack.removeAll()
        redoStack.removeAll()
        afterChange()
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
    private func ensureArea(for points: [GeoPoint], margin: Double = 400) async {
        while let running = areaTask { await running.value }
        if await engine.covers(points, margin: margin) { return }
        if areaTask != nil { return await ensureArea(for: points, margin: margin) }
        let task = Task { @MainActor in
            await self.loadArea(for: points, margin: margin > 400 ? margin : nil)
            self.areaTask = nil
        }
        areaTask = task
        await task.value
    }

    private func loadArea(for points: [GeoPoint], margin: Double? = nil) async {
        guard let needed = DesignerEngine.Bounds.around(points, margin: margin ?? (points.count == 1 ? 5_000 : 3_000)) else { return }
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
        if stage == .suggestions, let destination {
            Task { await findApproaches(to: destination) }
        } else if design.waypoints.isEmpty {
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

    private static func startWaypoint(_ place: TrailPlace) -> RouteDesign.Waypoint {
        RouteDesign.Waypoint(point: place.point, kind: place.kind == .parking ? .parking : .start, name: place.title)
    }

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
