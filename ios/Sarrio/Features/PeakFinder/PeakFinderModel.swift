import ARKit
import AVFoundation
import CoreLocation
import QuartzCore
import SarrioKit
import SwiftUI

/// La cámara en un instante: lo que hace falta para pasar de direcciones a la pantalla y al revés.
/// Con zoom, la imagen se amplía desde el centro de la pantalla y todo lo pintado con ella.
struct PeakFinderProjection: Sendable {
    var viewProjection: simd_float4x4
    var inverse: simd_float4x4
    var camera: SIMD3<Float>
    var size: CGSize
    var zoom: Double
    /// Puntos de pantalla por grado (ya con el zoom): para el ajuste a mano.
    var pointsPerDegree: Double

    /// De la pantalla sin zoom a la pantalla con zoom (y al revés).
    func zoomed(_ p: CGPoint) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - size.width / 2) * zoom, y: size.height / 2 + (p.y - size.height / 2) * zoom)
    }

    func unzoomed(_ p: CGPoint) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - size.width / 2) / zoom, y: size.height / 2 + (p.y - size.height / 2) / zoom)
    }

    /// La misma cámara sin zoom (la imagen entera): para leerla y calibrar.
    var withoutZoom: PeakFinderProjection {
        var copy = self
        copy.pointsPerDegree = pointsPerDegree / max(1, zoom)
        copy.zoom = 1
        return copy
    }
}

/// Lo que se pinta sobre la cámara en un fotograma (lo calcula el modelo en cada refresco).
struct PeakFinderFrame: Sendable {
    struct Ridge: Sendable {
        var path: Path
        /// 0 lejos … 1 cerca.
        var nearness: Double
    }

    struct Label: Sendable, Identifiable {
        var sighted: Panorama.SightedPeak
        var x: Double
        var y: Double
        var anchor: CGPoint
        var climbed: Bool
        /// Aparece y desaparece fundiéndose.
        var alpha: Double
        var id: Int64 { sighted.id }
    }

    /// Las crestas de delante, de lejos a cerca (así se pintan: las cercanas, encima).
    var ridges: [Ridge] = []
    /// El horizonte: una sola línea continua, la de arriba.
    var skyline: Path?
    var labels: [Label] = []
    /// El borde de las montañas que ve la cámara (solo cuando la calibración automática encaja).
    var detected: Path?
    /// Hacia dónde mira la cámara (rumbo verdadero, ya calibrado).
    var facing: Double = 0
}

/// «Picos a la vista»: la cámara con las crestas y los nombres de los picos que tienes delante.
///
/// - Dónde estás: el GPS (y la altitud del relieve en tu punto, o la oficial si estás en una cima).
/// - Hacia dónde miras: ARKit, alineado con la gravedad y la brújula (`gravityAndHeading`).
/// - Qué se ve desde ahí: `Panorama` (horizonte, crestas y picos que no tapa nada), con el relieve de
///   `TerrainTileStore` y los picos de `PeakPackStore`.
/// - Encajarlo con la imagen, porque la brújula se desvía unos grados:
///   - solo (`automatic`), unas cuatro veces por segundo y en segundo plano: se lee la imagen entera de la
///     cámara en color, se aprende en ella qué es cielo (`SkyClassifier`), se encaja el horizonte
///     calculado con el mapa de cielo y monte y se afina en franjas a resolución completa
///     (`SkylineAligner`); las medidas se juntan en el tiempo (`CalibrationFilter`);
///   - o a mano (`manual`), arrastrando.
///   Nunca más allá de la desviación natural de la brújula en ese momento (`headingLimit`).
///
/// Cada fotograma se calcula en el refresco de pantalla: las direcciones de crestas y picos están
/// precalculadas y se proyectan con una sola matriz (cámara × calibración), sin trigonometría.
@MainActor
@Observable
final class PeakFinderModel: NSObject {
    enum Phase: Equatable {
        case starting
        case unsupported
        case denied(String)
        case locating
        case loading(Double)
        case ready
    }

    enum Calibration: String, CaseIterable, Identifiable {
        case automatic, manual
        var id: String { rawValue }
        var title: String { self == .automatic ? "Automático" : "Manual" }
    }

    enum AutoState: Equatable { case searching, locked, flat, unclear }

    /// Zooms rápidos (el botón los recorre); con los dedos, cualquiera entre el primero y el último.
    static let zoomSteps: [Double] = [1, 2, 4]
    static let maxZoom = 5.0

    private(set) var phase: Phase = .starting
    private(set) var panorama: Panorama?
    private(set) var frame = PeakFinderFrame()
    var calibration: Calibration = .automatic {
        didSet {
            guard calibration != oldValue else { return }
            autoState = .searching
            boundaryVectors = []
        }
    }
    private(set) var autoState: AutoState = .searching
    private(set) var zoom: Double = 1
    /// Hasta cuántos grados a cada lado se deja corregir el giro: lo que se desvía la brújula ahora.
    private(set) var headingLimit: Double = 15
    /// El ajuste a mano ha llegado al tope (con un toque al llegar).
    private(set) var pinned = false
    /// Tu altitud (metros) y, si estás en una cima, cuál.
    private(set) var altitude: Double?
    private(set) var summitName: String?
    var selected: Panorama.SightedPeak?
    /// Tus cumbres (llevan bandera y prioridad al poner nombres).
    @ObservationIgnored var climbed: Set<Int64> = []

    /// Giro y desfase vertical (grados) que encajan lo calculado con lo que ve la cámara. En automático
    /// se acercan suavemente, fotograma a fotograma, a lo que sabe el filtro.
    @ObservationIgnored private(set) var heading: Double = 0
    @ObservationIgnored private(set) var pitch: Double = 0
    @ObservationIgnored private var filter = CalibrationFilter()

    let session = ARSession()
    @ObservationIgnored private(set) var projection: PeakFinderProjection?
    @ObservationIgnored var viewport: CGSize = .zero
    private let peakStore: PeakPackStore
    private let locationManager = CLLocationManager()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var locationTask: Task<Void, Never>?
    @ObservationIgnored private var computedAt: CLLocation?
    @ObservationIgnored private(set) var lastLocation: CLLocation?
    @ObservationIgnored private var terrainModel: ElevationModel?
    @ObservationIgnored private var nearbyPeaks: [Peak] = []
    @ObservationIgnored private var building = false
    @ObservationIgnored private var detecting = false
    @ObservationIgnored private var lastDetection: CFTimeInterval = 0
    @ObservationIgnored private var lastWideSearch: CFTimeInterval = 0
    /// El borde de las montañas que encontró la última medida buena (direcciones tal como las ve la cámara).
    @ObservationIgnored private var boundaryVectors: [SIMD3<Float>] = []
    /// Direcciones precalculadas (vectores unitarios en el mundo de ARKit) del horizonte, las crestas y
    /// los picos, y lo que destaca cada pico.
    @ObservationIgnored private var skylineVectors: [SIMD3<Float>] = []
    @ObservationIgnored private var ridgeVectors: [[SIMD3<Float>]] = []
    @ObservationIgnored private var ridgeNearness: [Double] = []
    @ObservationIgnored private var peakVectors: [SIMD3<Float>] = []
    @ObservationIgnored private var peakImportance: [Double] = []
    /// Lo que recuerda cada nombre entre fotogramas: lo visible que está, su escalón y su altura sobre la
    /// cima (así no parpadea ni salta).
    @ObservationIgnored private var labelState: [Int64: (alpha: Double, step: Int, offset: Double)] = [:]

    init(peakStore: PeakPackStore) {
        self.peakStore = peakStore
        super.init()
    }

    // MARK: Arranque y parada

    func start() async {
        guard ARWorldTrackingConfiguration.isSupported else {
            phase = .unsupported
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                phase = .denied("Sarrio necesita la cámara para reconocer los picos. Actívala en Ajustes → Sarrio → Cámara.")
                return
            }
        default:
            phase = .denied("Sarrio necesita la cámara para reconocer los picos. Actívala en Ajustes → Sarrio → Cámara.")
            return
        }
        if locationManager.authorizationStatus == .notDetermined { locationManager.requestWhenInUseAuthorization() }
        // La brújula: lo que se desvía ahora es el tope del ajuste
        if CLLocationManager.headingAvailable() {
            locationManager.headingFilter = 1
            locationManager.startUpdatingHeading()
        }
        phase = .locating

        // El mundo de ARKit alineado con la gravedad y el norte (de la brújula): x este, y arriba, −z norte.
        // La imagen de más resolución a 60 fotogramas por segundo (más nítida con zoom, igual de fluida)
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravityAndHeading
        if let best = ARWorldTrackingConfiguration.supportedVideoFormats
            .filter({ $0.framesPerSecond >= 60 })
            .max(by: { $0.imageResolution.width * $0.imageResolution.height < $1.imageResolution.width * $1.imageResolution.height }) {
            configuration.videoFormat = best
        }
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])

        link?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link

        locationTask?.cancel()
        locationTask = Task { [weak self] in await self?.followLocation() }
    }

    func stop() {
        link?.invalidate()
        link = nil
        locationTask?.cancel()
        locationTask = nil
        locationManager.stopUpdatingHeading()
        session.pause()
    }

    // MARK: Dónde estás

    private func followLocation() async {
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if Task.isCancelled { return }
                guard let location = update.location, location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 150 else { continue }
                lastLocation = location
                updateAltitude(location)
                await rebuild(at: location)
            }
        } catch {}
    }

    /// Calcula lo que se ve desde aquí (y otra vez si te mueves más de 200 m).
    private func rebuild(at location: CLLocation) async {
        if let computedAt, location.distance(from: computedAt) < 200 { return }
        guard !building else { return }
        building = true
        defer { building = false }
        if panorama == nil { phase = .loading(0) }
        let lat = location.coordinate.latitude, lon = location.coordinate.longitude
        let store = peakStore, owner = self
        async let terrain = TerrainTileStore.model(around: lat, lon: lon) { fraction in
            Task { @MainActor in owner.loaded(fraction) }
        }
        async let candidates = store.peaks(around: lat, lon: lon, radius: TerrainTileStore.farRadius)
        let (model, peaks) = await (terrain, candidates)
        // Los ojos: el relieve en tu punto (más fiable que la altitud del GPS), o la altitud oficial si
        // estás en una cima (el relieve las redondea), y 1,7 m
        let ground = PanoramaBuilder.ground(lat: lat, lon: lon, model: model, peaks: peaks)
        let observer = Panorama.Observer(lat: lat, lon: lon, elevation: (ground.elevation ?? location.altitude) + 1.7)
        let built = await Task.detached(priority: .userInitiated) {
            PanoramaBuilder.build(observer: observer, model: model, peaks: peaks)
        }.value
        terrainModel = model
        nearbyPeaks = peaks
        // Las direcciones, una vez: en cada fotograma solo se multiplican por una matriz
        skylineVectors = built.skylineContour().map { PeakFinderGeometry.vector(azimuth: $0.azimuth, elevation: $0.elevation) }
        ridgeVectors = built.ridges.map { ridge in ridge.map { PeakFinderGeometry.vector(azimuth: $0.azimuth, elevation: $0.elevation) } }
        ridgeNearness = built.ridges.map { ridge in
            let mean = ridge.reduce(0) { $0 + $1.distance } / Double(max(1, ridge.count))
            return max(0, min(1, 1 - mean / 60_000))
        }
        peakVectors = built.peaks.map { PeakFinderGeometry.vector(azimuth: $0.azimuth, elevation: $0.elevation) }
        let mine = climbed
        peakImportance = built.peaks.map { PeakImportance.score($0, climbed: mine.contains($0.id)) }
        labelState = [:]
        panorama = built
        computedAt = location
        updateAltitude(location)
        phase = .ready
    }

    private func loaded(_ fraction: Double) {
        if case .loading = phase { phase = .loading(fraction) }
    }

    /// Tu altitud: en una cima, la oficial; si no, la del GPS si es precisa; si no, la del relieve.
    private func updateAltitude(_ location: CLLocation) {
        let lat = location.coordinate.latitude, lon = location.coordinate.longitude
        var summit: Peak?
        var terrainHeight: Double?
        if let terrainModel {
            summit = PanoramaBuilder.ground(lat: lat, lon: lon, model: terrainModel, peaks: nearbyPeaks).summit
            terrainHeight = terrainModel.elevation(lat: lat, lon: lon)
        }
        let value = AltitudeReading.best(summit: summit?.ele, gps: location.altitude,
                                         gpsVerticalAccuracy: location.verticalAccuracy, terrain: terrainHeight)?.rounded()
        if value != altitude { altitude = value }
        let name = summit?.displayName
        if name != summitName { summitName = name }
    }

    // MARK: Zoom

    func setZoom(_ value: Double) {
        zoom = min(Self.maxZoom, max(1, value))
    }

    /// El botón del zoom: 1× → 2× → 4× → 1×.
    func nextZoom() {
        let next = Self.zoomSteps.first { $0 > zoom + 0.05 } ?? Self.zoomSteps[0]
        setZoom(next)
    }

    // MARK: Cada fotograma

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = lastTick == 0 ? 1.0 / 60 : min(0.1, max(0, now - lastTick))
        lastTick = now
        if phase == .locating, [.denied, .restricted].contains(locationManager.authorizationStatus) {
            phase = .denied("Sarrio necesita tu ubicación para saber qué picos tienes delante. Actívala en Ajustes → Sarrio → Ubicación.")
        }
        // El tope del ajuste sigue a la brújula (en grados enteros: no cambia a cada fotograma)
        let limit = SkylineMatcher.headingTolerance(compassAccuracy: locationManager.heading?.headingAccuracy).rounded()
        if limit != headingLimit { headingLimit = limit }
        guard let arFrame = session.currentFrame, viewport.width > 0, viewport.height > 0 else { return }

        // En automático, lo dibujado se acerca a lo que sabe el filtro sin saltos; nada pasa del tope (si
        // la brújula mejora, se vuelve a él también sin saltos)
        let k = min(1, dt * 4)
        if calibration == .automatic {
            filter.advance(to: now)
            let state = Self.mapped(filter.state(at: now))
            if state != autoState { autoState = state }
            if filter.headingSigma.isFinite {
                heading += Sight.azimuthDifference(heading, max(-headingLimit, min(headingLimit, filter.heading))) * k
            }
            if filter.pitchSigma.isFinite {
                let tolerance = SkylineMatcher.pitchTolerance
                pitch += (max(-tolerance, min(tolerance, filter.pitch)) - pitch) * k
            }
        } else if abs(heading) > headingLimit {
            heading += (max(-headingLimit, min(headingLimit, heading)) - heading) * k
        }

        let camera = arFrame.camera
        let view = camera.viewMatrix(for: .portrait)
        let proj = camera.projectionMatrix(for: .portrait, viewportSize: viewport, zNear: 0.1, zFar: 5_000)
        let viewProjection = proj * view
        let position = camera.transform.columns.3
        let projection = PeakFinderProjection(
            viewProjection: viewProjection, inverse: viewProjection.inverse,
            camera: SIMD3(position.x, position.y, position.z), size: viewport, zoom: zoom,
            pointsPerDegree: Double(proj.columns.1.y) * Double(viewport.height) / 2 * .pi / 180 * zoom
        )
        self.projection = projection

        if phase == .ready, let panorama {
            frame = makeFrame(panorama: panorama, projection: projection, dt: dt)
        }

        // Calibración automática, unas cuatro veces por segundo (en segundo plano)
        if calibration == .automatic, let panorama, panorama.hasTerrain, !detecting, now - lastDetection > 0.25 {
            lastDetection = now
            detect(frame: arFrame, projection: projection, panorama: panorama, now: now)
        }
    }

    private static func mapped(_ state: CalibrationFilter.State) -> AutoState {
        switch state {
        case .searching: .searching
        case .locked: .locked
        case .flat: .flat
        case .unclear: .unclear
        }
    }

    /// Crestas, nombres y el borde detectado de este fotograma.
    private func makeFrame(panorama: Panorama, projection: PeakFinderProjection, dt: Double) -> PeakFinderFrame {
        var frame = PeakFinderFrame()
        let size = projection.size
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        guard let look = PeakFinderGeometry.direction(at: center, projection: projection) else { return frame }
        frame.facing = Sight.normalizedAzimuth(look.azimuth - heading)

        // Cámara × calibración: un vector verdadero → la pantalla sin zoom, en una multiplicación
        let transform = PeakFinderGeometry.calibratedTransform(projection: projection, heading: heading, pitch: pitch, facing: look.azimuth)
        func projectThrough(_ matrix: simd_float4x4, _ v: SIMD3<Float>) -> CGPoint? {
            let clip = matrix * SIMD4<Float>(v, 1)
            guard clip.w > 0.001 else { return nil }
            let x = clip.x / clip.w, y = clip.y / clip.w
            // Las líneas son de tramos largos: un vértice muy fuera de la pantalla también cuenta
            guard abs(x) < 20, abs(y) < 20 else { return nil }
            return projection.zoomed(CGPoint(x: Double(x + 1) / 2 * size.width, y: Double(1 - y) / 2 * size.height))
        }
        func project(_ v: SIMD3<Float>) -> CGPoint? { projectThrough(transform, v) }
        /// Una línea de tramos rectos (técnica, con sus esquinas), cortada donde un punto queda detrás.
        func lines(_ points: [CGPoint?]) -> Path {
            var path = Path()
            var run: [CGPoint] = []
            for p in points {
                if let p {
                    run.append(p)
                } else {
                    if run.count > 1 { path.addLines(run) }
                    run.removeAll(keepingCapacity: true)
                }
            }
            if run.count > 1 { path.addLines(run) }
            return path
        }

        // Crestas, de lejos a cerca (las cercanas, encima)
        for index in ridgeNearness.indices.sorted(by: { ridgeNearness[$0] < ridgeNearness[$1] }) {
            let path = lines(ridgeVectors[index].map { project($0) })
            if !path.isEmpty { frame.ridges.append(.init(path: path, nearness: ridgeNearness[index])) }
        }

        // El horizonte, una sola línea de norte a norte. Se empieza por un punto que no se ve, para no
        // cortarla donde se cierra
        if !skylineVectors.isEmpty {
            let points = skylineVectors.map { project($0) }
            let start = points.firstIndex { $0 == nil } ?? 0
            let path = lines((1...points.count).map { points[(start + $0) % points.count] })
            if !path.isEmpty { frame.skyline = path }
        }

        // El borde que ve la cámara (sin calibrar: está en la imagen), solo cuando encaja
        if calibration == .automatic, autoState == .locked, boundaryVectors.count > 1 {
            let plain = projection.viewProjection * PeakFinderGeometry.place(projection)
            var points: [CGPoint?] = []
            var previous: CGPoint?
            for v in boundaryVectors {
                let p = projectThrough(plain, v)
                // Sin unir los trozos que no se tocan (franjas sin borde claro entre medias)
                if let p, let previous, Double(hypot(p.x - previous.x, p.y - previous.y)) > 40 * projection.zoom { points.append(nil) }
                points.append(p)
                previous = p
            }
            let path = lines(points)
            if !path.isEmpty { frame.detected = path }
        }

        // Nombres. Prioridad: lo que destaca cada pico (cumbre principal antes que antecima, altitud, lo
        // que sobresale desde aquí, los tuyos), algo el que miras y el que ya tenía nombre (no se lo quita
        // otro parecido); uno por zona: los pequeños salen con zoom
        var candidates: [LabelLayout.Candidate] = []
        var anchors: [Int64: (sighted: Panorama.SightedPeak, point: CGPoint)] = [:]
        for (i, sighted) in panorama.peaks.enumerated() where i < peakVectors.count {
            guard let p = project(peakVectors[i]), p.x >= 0, p.x <= size.width, p.y >= 0, p.y <= size.height else { continue }
            anchors[sighted.id] = (sighted, p)
            let mine = climbed.contains(sighted.id)
            let state = labelState[sighted.id]
            let focus = max(0, 1 - abs(p.x - center.x) / (size.width / 2))
            var priority = (i < peakImportance.count ? peakImportance[i] : PeakImportance.score(sighted, climbed: mine)) * 1_000
            priority += 300 * focus
            priority += (state?.alpha ?? 0) > 0.5 ? 500 : 0
            let width = Double(max(sighted.peak.displayName.count * 8, PeakFinderFrame.detail(sighted).count * 6)) + (mine ? 30 : 14)
            candidates.append(LabelLayout.Candidate(id: sighted.id, x: p.x, y: p.y, width: width, height: 36,
                                                    priority: priority, preferredStep: state?.step ?? 0))
        }
        let placed = LabelLayout.place(candidates, width: size.width, height: size.height, gap: 6, lift: 26,
                                       maxSteps: 2, limit: 12, top: 128, separation: 56, separationHeight: 80)

        // Fundidos y escalones suaves
        var next: [Int64: (alpha: Double, step: Int, offset: Double)] = [:]
        for placement in placed {
            guard let anchor = anchors[placement.id] else { continue }
            let old = labelState[placement.id]
            let target = placement.y - anchor.point.y
            let offset = old.map { $0.offset + (target - $0.offset) * min(1, dt * 12) } ?? target
            let alpha = min(1, (old?.alpha ?? 0) + dt * 5)
            next[placement.id] = (alpha, placement.step, offset)
            frame.labels.append(.init(sighted: anchor.sighted, x: placement.x, y: anchor.point.y + offset, anchor: anchor.point,
                                      climbed: climbed.contains(placement.id), alpha: alpha))
        }
        for (id, old) in labelState where next[id] == nil {
            guard let anchor = anchors[id] else { continue }
            let alpha = old.alpha - dt * 5
            guard alpha > 0 else { continue }
            next[id] = (alpha, old.step, old.offset)
            let half = Double(max(anchor.sighted.peak.displayName.count * 8, 60)) / 2 + 4
            let x = min(size.width - half, max(half, anchor.point.x))
            frame.labels.append(.init(sighted: anchor.sighted, x: x, y: anchor.point.y + old.offset, anchor: anchor.point,
                                      climbed: climbed.contains(id), alpha: alpha))
        }
        labelState = next
        return frame
    }

    // MARK: Calibración automática

    /// Lee la imagen entera de la cámara y encaja el horizonte calculado con ella (en segundo plano); la
    /// medida pasa al filtro. Hasta encajar busca en todo el margen de la brújula; después, cerca de lo
    /// encajado, con una búsqueda completa cada 2 s por si algo ha cambiado.
    private func detect(frame: ARFrame, projection: PeakFinderProjection, panorama: Panorama, now: CFTimeInterval) {
        let wide = filter.state(at: now) != .locked || now - lastWideSearch > 2
        if wide { lastWideSearch = now }
        let ranges = filter.searchRanges(limit: headingLimit, pitchLimit: SkylineMatcher.pitchTolerance, wide: wide)
        let base = projection.withoutZoom
        let toView = frame.displayTransform(for: .portrait, viewportSize: projection.size)
        let profile = panorama.profile
        nonisolated(unsafe) let buffer = frame.capturedImage
        detecting = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let measurement = PeakFinderGeometry.measure(buffer, toView: toView, projection: base, profile: profile,
                                                         headings: ranges.headings, pitches: ranges.pitches)
            await MainActor.run { self?.measured(measurement) }
        }
    }

    private func measured(_ measurement: SkylineAligner.Measurement?) {
        detecting = false
        guard calibration == .automatic else { return }
        let now = CACurrentMediaTime()
        if let measurement, filter.update(with: measurement, at: now) {
            boundaryVectors = measurement.boundary.map { PeakFinderGeometry.vector(azimuth: $0.azimuth, elevation: $0.elevation) }
        }
        let state = Self.mapped(filter.state(at: now))
        if state != autoState { autoState = state }
    }

    // MARK: Calibración a mano

    /// Arrastrar mueve las crestas y los nombres con el dedo (desde la calibración de cuando empezó),
    /// hasta el tope: lo que se desvía la brújula en giro, y unos pocos grados en vertical.
    func adjust(from start: (heading: Double, pitch: Double), translation: CGSize) {
        if calibration != .manual { calibration = .manual }
        let k = max(1, projection?.pointsPerDegree ?? 8)
        let wantedHeading = start.heading + Double(translation.width) / k
        let wantedPitch = start.pitch - Double(translation.height) / k
        let pitchLimit = SkylineMatcher.pitchTolerance
        heading = max(-headingLimit, min(headingLimit, wantedHeading))
        pitch = max(-pitchLimit, min(pitchLimit, wantedPitch))
        let atLimit = heading != wantedHeading || pitch != wantedPitch
        if atLimit != pinned { pinned = atLimit }
    }

    /// Al soltar el dedo.
    func endAdjust() {
        if pinned { pinned = false }
    }

    func resetCalibration() {
        heading = 0
        pitch = 0
        filter.reset()
        pinned = false
        autoState = .searching
        boundaryVectors = []
    }

    // MARK: Capturas para afinar

    /// Guarda la imagen de la cámara de ahora (a resolución completa) con todo lo necesario para repetir
    /// la calibración fuera del iPhone: posición, orientación, cámara y lo que se había encajado.
    func captureCalibration() async -> URL? {
        guard let arFrame = session.currentFrame else { return nil }
        let camera = arFrame.camera
        let intrinsics = camera.intrinsics, transform = camera.transform
        let toView = viewport.width > 0 ? arFrame.displayTransform(for: .portrait, viewportSize: viewport) : .identity
        let location = lastLocation
        let info = PeakFinderCapture.Info(
            date: Date(),
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            latitude: location?.coordinate.latitude, longitude: location?.coordinate.longitude,
            altitude: location?.altitude, horizontalAccuracy: location?.horizontalAccuracy, verticalAccuracy: location?.verticalAccuracy,
            observerElevation: panorama?.observer.elevation,
            compassAccuracy: locationManager.heading?.headingAccuracy, headingLimit: headingLimit,
            mode: calibration.rawValue, state: "\(autoState)",
            heading: heading, pitch: pitch, filterHeading: filter.heading, filterPitch: filter.pitch,
            headingSigma: filter.headingSigma.isFinite ? filter.headingSigma : nil,
            pitchSigma: filter.pitchSigma.isFinite ? filter.pitchSigma : nil,
            imageWidth: Int(camera.imageResolution.width), imageHeight: Int(camera.imageResolution.height),
            intrinsics: (0..<3).flatMap { c in (0..<3).map { r in intrinsics[c][r] } },
            transform: (0..<4).flatMap { c in (0..<4).map { r in transform[c][r] } },
            displayTransform: [toView.a, toView.b, toView.c, toView.d, toView.tx, toView.ty].map { Double($0) },
            viewportWidth: Double(viewport.width), viewportHeight: Double(viewport.height), zoom: zoom
        )
        nonisolated(unsafe) let buffer = arFrame.capturedImage
        return await Task.detached(priority: .userInitiated) { PeakFinderCapture.save(buffer, info: info) }.value
    }
}

extension PeakFinderFrame {
    /// «3404 m · 12,4 km».
    static func detail(_ sighted: Panorama.SightedPeak) -> String {
        let km = (sighted.distance / 1000).formatted(.number.precision(.fractionLength(sighted.distance < 10_000 ? 1 : 0)))
        let ele = sighted.peak.ele.map { "\($0.groupedInteger) m · " } ?? ""
        return "\(ele)\(km) km"
    }
}

/// Las cuentas de la cámara: de una dirección (acimut y elevación) a la pantalla y al revés, y la
/// imagen de la cámara leída en color para calibrar.
enum PeakFinderGeometry {
    /// Dirección en el mundo de ARKit (x este, y arriba, −z norte).
    static func vector(azimuth: Double, elevation: Double) -> SIMD3<Float> {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return SIMD3(Float(cos(e) * sin(a)), Float(sin(e)), Float(-cos(e) * cos(a)))
    }

    /// Lleva una dirección a un punto a 1 km de la cámara (para multiplicarla por la cámara).
    static func place(_ projection: PeakFinderProjection) -> simd_float4x4 {
        var place = matrix_identity_float4x4
        place.columns.0 = SIMD4<Float>(1_000, 0, 0, 0)
        place.columns.1 = SIMD4<Float>(0, 1_000, 0, 0)
        place.columns.2 = SIMD4<Float>(0, 0, 1_000, 0)
        place.columns.3 = SIMD4<Float>(projection.camera, 1)
        return place
    }

    /// Cámara × calibración: lleva un vector de dirección verdadero a coordenadas de recorte. El giro
    /// (`heading`) rota alrededor de la vertical (acimut + giro) y el desfase (`pitch`) alrededor del eje
    /// horizontal de hacia donde mira la cámara (`facing`, en el mundo de ARKit).
    static func calibratedTransform(projection: PeakFinderProjection, heading: Double, pitch: Double, facing: Double) -> simd_float4x4 {
        let turn = simd_float4x4(simd_quatf(angle: Float(-heading * .pi / 180), axis: SIMD3<Float>(0, 1, 0)))
        let a = facing * .pi / 180
        let right = SIMD3<Float>(Float(cos(a)), 0, Float(sin(a)))
        let tilt = simd_float4x4(simd_quatf(angle: Float(pitch * .pi / 180), axis: right))
        return projection.viewProjection * place(projection) * tilt * turn
    }

    /// Dónde cae en la pantalla (con zoom) una dirección del mundo de ARKit (nil si queda detrás).
    static func screenPoint(azimuth: Double, elevation: Double, projection: PeakFinderProjection) -> CGPoint? {
        let world = projection.camera + vector(azimuth: azimuth, elevation: elevation) * 1_000
        let clip = projection.viewProjection * SIMD4<Float>(world, 1)
        guard clip.w > 0.001 else { return nil }
        let x = Double(clip.x / clip.w), y = Double(clip.y / clip.w)
        return projection.zoomed(CGPoint(x: (x + 1) / 2 * projection.size.width, y: (1 - y) / 2 * projection.size.height))
    }

    /// La dirección (en el mundo de ARKit) que se ve en un punto de la pantalla (con zoom).
    static func direction(at point: CGPoint, projection: PeakFinderProjection) -> (azimuth: Double, elevation: Double)? {
        let p = projection.unzoomed(point)
        let x = Float(2 * p.x / projection.size.width - 1), y = Float(1 - 2 * p.y / projection.size.height)
        let far = projection.inverse * SIMD4<Float>(x, y, 1, 1)
        guard abs(far.w) > 1e-6 else { return nil }
        let ray = SIMD3<Float>(far.x, far.y, far.z) / far.w - projection.camera
        guard simd_length(ray) > 1e-4 else { return nil }
        let d = simd_normalize(ray)
        let azimuth = atan2(Double(d.x), Double(-d.z)) * 180 / .pi
        let elevation = asin(Double(max(-1, min(1, d.y)))) * 180 / .pi
        return (Sight.normalizedAzimuth(azimuth), elevation)
    }

    // MARK: La imagen de la cámara, para calibrar

    /// Los dos planos de la imagen de la cámara (brillo Y a resolución completa y color CbCr a la mitad),
    /// leídos mientras está bloqueada.
    struct CameraImage {
        let luma: UnsafePointer<UInt8>
        let lumaStride: Int
        let chroma: UnsafePointer<UInt8>
        let chromaStride: Int
        let width: Int
        let height: Int
        /// Rango de vídeo (16-235): se lleva a 0-255 como el de la calibración
        let videoRange: Bool

        func y(_ x: Int, _ y: Int) -> Float {
            let v = Float(luma[min(height - 1, max(0, y)) * lumaStride + min(width - 1, max(0, x))])
            return videoRange ? max(0, min(255, (v - 16) * 255 / 219)) : v
        }

        func cbcr(_ x: Int, _ y: Int) -> (Float, Float) {
            let cx = min(width / 2 - 1, max(0, x / 2)), cy = min(height / 2 - 1, max(0, y / 2))
            let p = cy * chromaStride + cx * 2
            let cb = Float(chroma[p]), cr = Float(chroma[p + 1])
            return videoRange ? ((cb - 128) * 255 / 224 + 128, (cr - 128) * 255 / 224 + 128) : (cb, cr)
        }
    }

    static func withImage<T>(_ buffer: CVPixelBuffer, _ body: (CameraImage) -> T?) -> T? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(buffer) >= 2 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let c = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let image = CameraImage(luma: UnsafePointer(y.assumingMemoryBound(to: UInt8.self)), lumaStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                                chroma: UnsafePointer(c.assumingMemoryBound(to: UInt8.self)), chromaStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1),
                                width: CVPixelBufferGetWidthOfPlane(buffer, 0), height: CVPixelBufferGetHeightOfPlane(buffer, 0),
                                videoRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        guard image.width > 8, image.height > 8 else { return nil }
        return body(image)
    }

    /// La imagen entera (no solo lo que cabe en la pantalla: en vertical, un 60 % más de ancho) en
    /// coordenadas normalizadas de la pantalla.
    static func imageRect(toView: CGAffineTransform) -> CGRect {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)].map { $0.applying(toView) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 1) - (xs.min() ?? 0), height: (ys.max() ?? 1) - (ys.min() ?? 0))
    }

    /// Mide la calibración en una imagen de la cámara: la rejilla de color de la imagen entera, qué es
    /// cielo en ella, el encaje global y el fino en franjas a resolución completa. Nil si no hay con qué.
    static func measure(_ buffer: CVPixelBuffer, toView: CGAffineTransform, projection: PeakFinderProjection,
                                    profile: SkylineProfile, headings: ClosedRange<Double>, pitches: ClosedRange<Double>) -> SkylineAligner.Measurement? {
        withImage(buffer) { (image: CameraImage) -> SkylineAligner.Measurement? in
            let toImage = toView.inverted()
            let rect = imageRect(toView: toView)
            // Celdas cuadradas en la pantalla: unas 190 filas
            let rows = 192
            let wide = Double(rect.width) * Double(projection.size.width)
            let tall = max(1, Double(rect.height) * Double(projection.size.height))
            let columns = max(48, min(256, Int((Double(rows) * wide / tall).rounded())))
            guard let grid = skyGrid(image, toImage: toImage, rect: rect, projection: projection, columns: columns, rows: rows),
                  let model = SkyClassifier.train(grid: grid, profile: profile, headings: headings, pitches: pitches) else { return nil }
            let odds = SkyClassifier.classify(grid, with: model)
            guard let search = SkylineAligner.search(grid: grid, logOdds: odds, profile: profile, headings: headings, pitches: pitches) else {
                return nil
            }
            let crossings = SkylineAligner.crossings(grid: grid, profile: profile, heading: search.heading, pitch: search.pitch)
            let found = strips(image, crossings: crossings, rect: rect, toImage: toImage, projection: projection, rows: rows, columns: columns)
            return SkylineAligner.refine(strips: found.strips, model: model, profile: profile, start: search, headings: headings,
                                         pitches: pitches, sampleAngle: found.sampleAngle)
        }
    }

    /// La imagen en `columns` × `rows` celdas: color medio (4×4 puntos de brillo, 2×2 de color), textura
    /// (cuánto varía el brillo dentro) y la dirección de su centro.
    static func skyGrid(_ image: CameraImage, toImage: CGAffineTransform, rect: CGRect, projection: PeakFinderProjection,
                        columns: Int, rows: Int) -> SkyGrid? {
        let n = columns * rows
        var luma = [Float](repeating: 0, count: n), cb = luma, cr = luma, texture = luma, azimuth = luma, elevation = luma
        let w = Double(image.width), h = Double(image.height)
        let left = Double(rect.minX), top = Double(rect.minY), across = Double(rect.width), down = Double(rect.height)
        let screenWidth = Double(projection.size.width), screenHeight = Double(projection.size.height)
        for r in 0..<rows {
            for c in 0..<columns {
                var sum: Float = 0, squares: Float = 0, sumCb: Float = 0, sumCr: Float = 0
                for sy in 0..<4 {
                    for sx in 0..<4 {
                        let fx = (Double(c) + (Double(sx) + 0.5) / 4) / Double(columns)
                        let fy = (Double(r) + (Double(sy) + 0.5) / 4) / Double(rows)
                        let p = CGPoint(x: left + fx * across, y: top + fy * down).applying(toImage)
                        let px = Int(Double(p.x) * w), py = Int(Double(p.y) * h)
                        let value = image.y(px, py)
                        sum += value
                        squares += value * value
                        if sx % 2 == 1, sy % 2 == 1 {
                            let chroma = image.cbcr(px, py)
                            sumCb += chroma.0
                            sumCr += chroma.1
                        }
                    }
                }
                let i = r * columns + c
                let mean = sum / 16
                luma[i] = mean
                texture[i] = max(0, squares / 16 - mean * mean).squareRoot()
                cb[i] = sumCb / 4
                cr[i] = sumCr / 4
                let center = CGPoint(x: (left + (Double(c) + 0.5) / Double(columns) * across) * screenWidth,
                                     y: (top + (Double(r) + 0.5) / Double(rows) * down) * screenHeight)
                guard let d = direction(at: center, projection: projection) else { return nil }
                azimuth[i] = Float(d.azimuth)
                elevation[i] = Float(d.elevation)
            }
        }
        return SkyGrid(columns: columns, rows: rows, luma: luma, cb: cb, cr: cr, texture: texture, azimuth: azimuth, elevation: elevation)
    }

    /// Franjas verticales finas a resolución completa (una cada dos columnas de la rejilla), de 1,2° a
    /// cada lado de donde el encaje global pone el horizonte, con una muestra cada medio punto.
    static func strips(_ image: CameraImage, crossings: [Double?], rect: CGRect, toImage: CGAffineTransform, projection: PeakFinderProjection,
                       rows: Int, columns: Int) -> (strips: [SkyStrip], sampleAngle: Double) {
        let spacing = 0.5, band = 1.2 * max(1, projection.pointsPerDegree)
        let count = Int((2 * band / spacing).rounded())
        let w = Double(image.width), h = Double(image.height)
        let screenWidth = Double(projection.size.width), screenHeight = Double(projection.size.height)
        let left = Double(rect.minX), top0 = Double(rect.minY), across = Double(rect.width), down = Double(rect.height)
        var result: [SkyStrip] = []
        for c in stride(from: 0, to: min(columns, crossings.count), by: 2) {
            guard let crossing = crossings[c], crossing > 0, crossing < Double(rows) else { continue }
            let x = (left + (Double(c) + 0.5) / Double(columns) * across) * screenWidth
            let y0 = (top0 + crossing / Double(rows) * down) * screenHeight
            let top = y0 - band, bottom = y0 + band
            guard let start = direction(at: CGPoint(x: x, y: top), projection: projection),
                  let end = direction(at: CGPoint(x: x, y: bottom), projection: projection) else { continue }
            var luma: [Float] = [], cb: [Float] = [], cr: [Float] = [], texture: [Float] = []
            luma.reserveCapacity(count)
            for i in 0..<count {
                let y = top + (Double(i) + 0.5) * (bottom - top) / Double(count)
                let p = CGPoint(x: x / screenWidth, y: y / screenHeight).applying(toImage)
                let px = Int(Double(p.x) * w), py = Int(Double(p.y) * h)
                // Brillo y textura alrededor (a lo ancho, como en las celdas de la rejilla; poco a lo alto,
                // para no mezclar cielo y monte encima y debajo del borde)
                var sum: Float = 0, squares: Float = 0
                for dy in -1...1 {
                    for dx in stride(from: -3, through: 3, by: 3) {
                        let v = image.y(px + dx, py + dy)
                        sum += v
                        squares += v * v
                    }
                }
                let mean = sum / 9
                let chroma = image.cbcr(px, py)
                luma.append(mean)
                texture.append(max(0, squares / 9 - mean * mean).squareRoot())
                cb.append(chroma.0)
                cr.append(chroma.1)
            }
            result.append(SkyStrip(luma: luma, cb: cb, cr: cr, texture: texture, startAzimuth: start.azimuth, startElevation: start.elevation,
                                   endAzimuth: end.azimuth, endElevation: end.elevation))
        }
        return (result, spacing / max(1, projection.pointsPerDegree))
    }
}
