import CoreLocation
import Foundation
import Observation
import SarrioKit

/// El planificador: eliges desde dónde sales y las cimas, y Sarrio traza la ruta por los senderos
/// de OpenStreetMap (`SarrioKit.TrailRouter`), con el perfil del relieve y el tiempo MIDE.
@MainActor
@Observable
final class RoutePlannerModel {
    enum Phase: Equatable {
        case editing
        case working(String)
        case planned
        case failed(String)
    }

    struct Result {
        var points: [TrackPoint]
        var estimate: RouteEstimate
        var hardest: TrailDifficulty?
        var offTrail: Double
    }

    var start: CLLocationCoordinate2D? { didSet { invalidate() } }
    private(set) var targets: [PeakRef] = []
    var returnToStart = true { didSet { invalidate() } }
    var differentReturn = true { didSet { invalidate() } }
    /// Tramos T5-T6 (alpinismo exigente y escalada).
    var allowClimbing = false { didSet { invalidate() } }
    private(set) var phase: Phase = .editing
    private(set) var result: Result?
    /// Picos de la zona que se ven en el mapa (para tocarlos y añadirlos).
    private(set) var nearbyPeaks: [Peak] = []
    /// Aparcamientos cerca (de OpenStreetMap), para proponer una salida si la elegida no tiene sendero.
    private(set) var parkings: [GeoPoint] = []
    var locating = false

    private let peakPackStore: PeakPackStore
    private var loadedPeakArea: GeoPoint?

    init(peakPackStore: PeakPackStore, peak: PeakRef?) {
        self.peakPackStore = peakPackStore
        if let peak { targets = [peak] }
    }

    var canPlan: Bool { start != nil && !targets.isEmpty && !isWorking }
    var isWorking: Bool { if case .working = phase { true } else { false } }

    /// «Moncayo y Cerro de San Juan».
    var title: String {
        let names = targets.map(\.displayName)
        guard let last = names.last else { return "Ruta" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " y " + last
    }

    // MARK: Cimas

    func toggle(_ peak: PeakRef) {
        if let i = targets.firstIndex(where: { $0.id == peak.id }) { targets.remove(at: i) } else { targets.append(peak) }
        invalidate()
    }

    func remove(_ peak: PeakRef) {
        targets.removeAll { $0.id == peak.id }
        invalidate()
    }

    /// Los picos alrededor de un punto (los más altos, para no llenar el mapa).
    func loadPeaks(around center: CLLocationCoordinate2D) async {
        let here = GeoPoint(lat: center.latitude, lon: center.longitude)
        if let loaded = loadedPeakArea, Geo.distance(loaded.lat, loaded.lon, here.lat, here.lon) < 3_000 { return }
        loadedPeakArea = here
        let d = 8_000.0 / 111_195
        let corners = [
            TrackPoint(latitude: here.lat - d, longitude: here.lon - d / cos(here.lat * .pi / 180)),
            TrackPoint(latitude: here.lat + d, longitude: here.lon + d / cos(here.lat * .pi / 180)),
        ]
        let peaks = (try? await peakPackStore.candidates(for: corners)) ?? []
        nearbyPeaks = Array(peaks.sorted { ($0.ele ?? 0) > ($1.ele ?? 0) }.prefix(60))
    }

    // MARK: Salida

    /// La salida en tu posición (una lectura del GPS, como mucho 15 s).
    func useMyLocation() async {
        let tracker = LocationTracker()
        guard await tracker.requestPermission() else {
            phase = .failed("Sarrio necesita tu ubicación para usarla como salida. Actívala en Ajustes › Sarrio › Ubicación.")
            return
        }
        locating = true
        defer { locating = false }
        let found: CLLocation? = await withTaskGroup(of: CLLocation?.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let location = update.location, location.horizontalAccuracy >= 0, location.horizontalAccuracy < 150 {
                            return location
                        }
                    }
                } catch {}
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(15))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if let found { start = found.coordinate } else { phase = .failed("No se ha podido saber dónde estás. Toca el mapa donde quieras salir.") }
    }

    /// El aparcamiento más cercano a la primera cima (para cuando la salida no tiene sendero cerca).
    var suggestedParking: GeoPoint? {
        guard let first = targets.first else { return nil }
        return parkings.min {
            Geo.distance($0.lat, $0.lon, first.lat, first.lon) < Geo.distance($1.lat, $1.lon, first.lat, first.lon)
        }
    }

    // MARK: Trazar

    func plan() async {
        guard let start, !targets.isEmpty else { return }
        let all = [GeoPoint(lat: start.latitude, lon: start.longitude)] + targets.map { GeoPoint(lat: $0.lat, lon: $0.lon) }
        // La zona: la caja de la salida y las cimas con 2,5 km de margen (por si el camino da la vuelta)
        let margin = 2_500.0 / 111_195
        let south = all.map(\.lat).min()! - margin, north = all.map(\.lat).max()! + margin
        let lonMargin = margin / cos((south + north) / 2 * .pi / 180)
        let west = all.map(\.lon).min()! - lonMargin, east = all.map(\.lon).max()! + lonMargin

        do {
            phase = .working("Descargando los senderos de OpenStreetMap…")
            let trails = try await TrailDataService.trails(south: south, west: west, north: north, east: east)
            parkings = trails.parkings

            phase = .working("Leyendo el relieve…")
            let center = GeoPoint(lat: (south + north) / 2, lon: (west + east) / 2)
            let radius = Geo.distance(south, west, north, east) / 2 + 1_000
            let terrain = await TerrainTileStore.model(around: center.lat, lon: center.lon, radius: radius)

            phase = .working("Trazando la ruta…")
            let options = TrailRouter.Options(
                maxDifficulty: allowClimbing ? .t6 : .t4,
                returnToStart: returnToStart,
                differentReturn: returnToStart && differentReturn
            )
            let targetPoints = Array(all.dropFirst())
            let plan = try await Task.detached(priority: .userInitiated) {
                let network = TrailNetwork(ways: trails.ways) { terrain.elevation(lat: $0, lon: $1) }
                return try TrailRouter(network: network).plan(from: all[0], through: targetPoints, options: options)
            }.value

            // El perfil, con el relieve cada 25 m (y la altitud oficial en las cimas)
            let dense = TrailRouter.densify(plan.points.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) })
            let points = dense.map { p -> TrackPoint in
                let summit = targets.first { Geo.distance($0.lat, $0.lon, p.lat, p.lon) < 2 }
                return TrackPoint(latitude: p.lat, longitude: p.lon, elevation: summit?.ele ?? terrain.elevation(lat: p.lat, lon: p.lon))
            }
            result = Result(points: points, estimate: RouteEstimate(points: points), hardest: plan.hardest, offTrail: plan.offTrail)
            phase = .planned
        } catch let failure as TrailRouter.Failure {
            phase = .failed(message(for: failure))
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func message(for failure: TrailRouter.Failure) -> String {
        switch failure {
        case .noTrails:
            return "OpenStreetMap no tiene senderos en esta zona."
        case .startTooFar:
            return suggestedParking == nil
                ? "No hay ningún sendero cerca de la salida. Toca el mapa más cerca de un camino."
                : "No hay ningún sendero cerca de la salida. Prueba a salir del aparcamiento más cercano."
        case let .summitTooFar(index):
            return "No hay ningún sendero cerca de \(name(index)). Puede que haya que llegar campo a través: Sarrio no traza esos tramos."
        case let .unreachable(index):
            if index >= targets.count {
                return "No se encuentra camino de vuelta a la salida. Prueba sin volver a la salida."
            }
            return allowClimbing
                ? "No se encuentra camino hasta \(name(index)) por los senderos de OpenStreetMap."
                : "No se encuentra camino hasta \(name(index)) sin tramos de alpinismo exigente. Prueba a permitir los T5-T6, si sabes lo que haces."
        }
    }

    private func name(_ index: Int) -> String { targets.indices.contains(index) ? targets[index].displayName : "la cima" }

    /// Volver a los pasos para cambiar la salida, las cimas o las opciones.
    func reopen() { invalidate() }

    func useSuggestedParking() {
        guard let p = suggestedParking else { return }
        start = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
    }

    private func invalidate() {
        if phase == .planned || isFailed { phase = .editing }
        result = nil
    }

    private var isFailed: Bool { if case .failed = phase { true } else { false } }
}
