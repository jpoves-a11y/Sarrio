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
    /// La línea de las montañas que ve la cámara (solo cuando la calibración automática encaja).
    var detected: Path?
    /// Hacia dónde mira la cámara (rumbo verdadero, ya calibrado).
    var facing: Double = 0
}

/// «Picos a la vista»: la cámara con las crestas y los nombres de los picos que tienes delante.
///
/// - Dónde estás: el GPS (y la altitud del relieve en tu punto).
/// - Hacia dónde miras: ARKit, alineado con la gravedad y la brújula (`gravityAndHeading`).
/// - Qué se ve desde ahí: `Panorama` (horizonte, crestas y picos que no tapa nada), con el relieve de
///   `TerrainTileStore` y los picos de `PeakPackStore`.
/// - Encajarlo con la imagen, porque la brújula se desvía unos grados: solo (`automatic`: se detecta la
///   línea de las montañas en la imagen y se encaja con el horizonte calculado) o a mano (`manual`:
///   arrastrando). Nunca más allá de la desviación natural de la brújula en ese momento
///   (`headingLimit`, de su `headingAccuracy`).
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

    enum AutoState: Equatable { case searching, locked, unclear }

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
            misses = 0
            detectedPoints = []
        }
    }
    private(set) var autoState: AutoState = .searching
    private(set) var zoom: Double = 1
    /// Hasta cuántos grados a cada lado se deja corregir el giro: lo que se desvía la brújula ahora.
    private(set) var headingLimit: Double = 15
    /// El ajuste a mano ha llegado al tope (con un toque al llegar).
    private(set) var pinned = false
    var selected: Panorama.SightedPeak?
    /// Tus cumbres (llevan bandera y prioridad al poner nombres).
    @ObservationIgnored var climbed: Set<Int64> = []

    /// Giro y desfase vertical (grados) que encajan lo calculado con lo que ve la cámara. En automático
    /// se acercan suavemente, fotograma a fotograma, a lo último que encontró la calibración.
    @ObservationIgnored private(set) var heading: Double = 0
    @ObservationIgnored private(set) var pitch: Double = 0
    @ObservationIgnored private var headingTarget: Double = 0
    @ObservationIgnored private var pitchTarget: Double = 0

    let session = ARSession()
    @ObservationIgnored private(set) var projection: PeakFinderProjection?
    @ObservationIgnored var viewport: CGSize = .zero
    private let peakStore: PeakPackStore
    private let locationManager = CLLocationManager()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var locationTask: Task<Void, Never>?
    @ObservationIgnored private var computedAt: CLLocation?
    @ObservationIgnored private var building = false
    @ObservationIgnored private var detecting = false
    @ObservationIgnored private var lastDetection: CFTimeInterval = 0
    @ObservationIgnored private var misses = 0
    @ObservationIgnored private var detectedPoints: [CGPoint] = []
    /// Direcciones precalculadas (vectores unitarios en el mundo de ARKit) del horizonte, las crestas y
    /// los picos.
    @ObservationIgnored private var skylineVectors: [SIMD3<Float>] = []
    @ObservationIgnored private var ridgeVectors: [[SIMD3<Float>]] = []
    @ObservationIgnored private var ridgeNearness: [Double] = []
    @ObservationIgnored private var peakVectors: [SIMD3<Float>] = []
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
        // Los ojos: el relieve en tu punto (más fiable que la altitud del GPS) y 1,7 m
        let ground = model.elevation(lat: lat, lon: lon) ?? location.altitude
        let observer = Panorama.Observer(lat: lat, lon: lon, elevation: ground + 1.7)
        let built = await Task.detached(priority: .userInitiated) {
            PanoramaBuilder.build(observer: observer, model: model, peaks: peaks)
        }.value
        // Las direcciones, una vez: en cada fotograma solo se multiplican por una matriz
        skylineVectors = built.skylineContour().map { PeakFinderGeometry.vector(azimuth: $0.azimuth, elevation: $0.elevation) }
        ridgeVectors = built.ridges.map { ridge in ridge.map { PeakFinderGeometry.vector(azimuth: $0.azimuth, elevation: $0.elevation) } }
        ridgeNearness = built.ridges.map { ridge in
            let mean = ridge.reduce(0) { $0 + $1.distance } / Double(max(1, ridge.count))
            return max(0, min(1, 1 - mean / 60_000))
        }
        peakVectors = built.peaks.map { PeakFinderGeometry.vector(azimuth: $0.azimuth, elevation: $0.elevation) }
        labelState = [:]
        panorama = built
        computedAt = location
        phase = .ready
    }

    private func loaded(_ fraction: Double) {
        if case .loading = phase { phase = .loading(fraction) }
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

        // La calibración automática se acerca a su objetivo sin saltos; y nada pasa del tope (si la
        // brújula mejora, se vuelve a él también sin saltos)
        headingTarget = max(-headingLimit, min(headingLimit, headingTarget))
        let k = min(1, dt * 4)
        if calibration == .automatic {
            heading += Sight.azimuthDifference(heading, headingTarget) * k
            pitch += (pitchTarget - pitch) * k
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

        // Calibración automática, unas tres veces por segundo
        if calibration == .automatic, let panorama, panorama.hasTerrain, !detecting, now - lastDetection > 0.33 {
            lastDetection = now
            detect(frame: arFrame, projection: projection, panorama: panorama)
        }
    }

    /// Crestas, nombres y la línea detectada de este fotograma.
    private func makeFrame(panorama: Panorama, projection: PeakFinderProjection, dt: Double) -> PeakFinderFrame {
        var frame = PeakFinderFrame()
        let size = projection.size
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        guard let look = PeakFinderGeometry.direction(at: center, projection: projection) else { return frame }
        frame.facing = Sight.normalizedAzimuth(look.azimuth - heading)

        // Cámara × calibración: un vector verdadero → la pantalla sin zoom, en una multiplicación
        let transform = PeakFinderGeometry.calibratedTransform(projection: projection, heading: heading, pitch: pitch, facing: look.azimuth)
        func project(_ v: SIMD3<Float>) -> CGPoint? {
            let clip = transform * SIMD4<Float>(v, 1)
            guard clip.w > 0.001 else { return nil }
            let x = clip.x / clip.w, y = clip.y / clip.w
            // Un poco más allá de los bordes (las líneas entran y salen de la pantalla enteras)
            guard abs(x) < 1.6, abs(y) < 1.6 else { return nil }
            return projection.zoomed(CGPoint(x: Double(x + 1) / 2 * size.width, y: Double(1 - y) / 2 * size.height))
        }

        // Crestas, de lejos a cerca (las cercanas, encima): líneas suaves por sus puntos
        for index in ridgeNearness.indices.sorted(by: { ridgeNearness[$0] < ridgeNearness[$1] }) {
            var path = Path()
            var run: [CGPoint] = []
            for v in ridgeVectors[index] {
                if let p = project(v) {
                    run.append(p)
                } else {
                    PeakFinderGeometry.addSmooth(run, to: &path)
                    run.removeAll(keepingCapacity: true)
                }
            }
            PeakFinderGeometry.addSmooth(run, to: &path)
            if !path.isEmpty { frame.ridges.append(.init(path: path, nearness: ridgeNearness[index])) }
        }

        // El horizonte, una sola línea. Da la vuelta entera: se empieza por un punto que no se ve, para
        // no cortarlo donde se cierra (en el norte)
        if !skylineVectors.isEmpty {
            let points = skylineVectors.map { project($0) }
            let start = points.firstIndex { $0 == nil } ?? 0
            var path = Path()
            var run: [CGPoint] = []
            for k in 1...points.count {
                if let p = points[(start + k) % points.count] {
                    run.append(p)
                } else {
                    PeakFinderGeometry.addSmooth(run, to: &path)
                    run.removeAll(keepingCapacity: true)
                }
            }
            PeakFinderGeometry.addSmooth(run, to: &path)
            if !path.isEmpty { frame.skyline = path }
        }

        // Lo que ve la cámara, solo cuando encaja con el horizonte calculado
        if calibration == .automatic, autoState == .locked, detectedPoints.count > 1 {
            var path = Path()
            PeakFinderGeometry.addSmooth(detectedPoints, to: &path)
            frame.detected = path
        }

        // Nombres. Prioridad: el pico al que miras (cerca del centro), el de primer plano, los tuyos y,
        // sobre todo, el que ya tenía nombre (no se lo quita uno de detrás al moverte un poco)
        var candidates: [LabelLayout.Candidate] = []
        var anchors: [Int64: (sighted: Panorama.SightedPeak, point: CGPoint)] = [:]
        for (i, sighted) in panorama.peaks.enumerated() where i < peakVectors.count {
            guard let p = project(peakVectors[i]), p.x >= 0, p.x <= size.width, p.y >= 0, p.y <= size.height else { continue }
            anchors[sighted.id] = (sighted, p)
            let mine = climbed.contains(sighted.id)
            let state = labelState[sighted.id]
            let focus = max(0, 1 - abs(p.x - center.x) / (size.width / 2))
            var priority = 900 * focus
            priority += 400 * max(0, 1 - sighted.distance / 20_000)
            priority += sighted.onSkyline ? 150 : 0
            priority += (sighted.peak.ele ?? 0) / 10 + sighted.elevation * 20 - sighted.distance / 400
            priority += mine ? 350 : 0
            priority += (state?.alpha ?? 0) > 0.5 ? 1_000 : 0
            let width = Double(max(sighted.peak.displayName.count * 8, PeakFinderFrame.detail(sighted).count * 6)) + (mine ? 30 : 14)
            candidates.append(LabelLayout.Candidate(id: sighted.id, x: p.x, y: p.y, width: width, height: 36,
                                                    priority: priority, preferredStep: state?.step ?? 0))
        }
        let placed = LabelLayout.place(candidates, width: size.width, height: size.height, gap: 6, lift: 26,
                                       maxSteps: 6, limit: 16, top: 128)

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

    /// Busca la línea de las montañas en la imagen (cerca de donde debería estar) y la encaja con el
    /// horizonte calculado: el resultado es el objetivo al que se acerca la calibración.
    private func detect(frame: ARFrame, projection: PeakFinderProjection, panorama: Panorama) {
        let columns = 96, rows = 160
        let toImage = frame.displayTransform(for: .portrait, viewportSize: projection.size).inverted()
        let zoom = projection.zoom
        // Lo que se ve en pantalla (con zoom, el centro de la imagen)
        let toView = CGAffineTransform(translationX: 0.5, y: 0.5).scaledBy(x: 1 / zoom, y: 1 / zoom).translatedBy(x: -0.5, y: -0.5)
        guard let luma = PeakFinderGeometry.lumaGrid(frame.capturedImage, toImage: toView.concatenating(toImage), columns: columns, rows: rows) else { return }
        let heading = self.heading, pitch = self.pitch
        // Solo se busca dentro de lo que se desvía la brújula
        let headingRange = -headingLimit...headingLimit
        let pitchRange = -SkylineMatcher.pitchTolerance...SkylineMatcher.pitchTolerance
        // Dónde se espera el horizonte en cada columna (el calculado, con la calibración de ahora)
        let prior: [Double?] = (0..<columns).map { c in
            let x = (Double(c) + 0.5) / Double(columns) * projection.size.width
            guard let ray = PeakFinderGeometry.direction(at: CGPoint(x: x, y: projection.size.height / 2), projection: projection) else { return nil }
            let elevation = panorama.skylineAngle(at: ray.azimuth - heading) + pitch
            guard let point = PeakFinderGeometry.screenPoint(azimuth: ray.azimuth, elevation: elevation, projection: projection) else { return nil }
            return Double(point.y) / projection.size.height * Double(rows)
        }
        detecting = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = SkylineDetector.detect(luma: luma, columns: columns, rows: rows, prior: prior, band: rows / 5)
            var line: [CGPoint] = []
            var observed: [(azimuth: Double, elevation: Double)] = []
            if let result, result.confidence > 0.2 {
                for (c, row) in result.rows.enumerated() {
                    let point = CGPoint(x: (Double(c) + 0.5) / Double(columns) * projection.size.width,
                                        y: (row + 0.5) / Double(rows) * projection.size.height)
                    line.append(point)
                    if let ray = PeakFinderGeometry.direction(at: point, projection: projection) {
                        observed.append((ray.azimuth, ray.elevation))
                    }
                }
            }
            let fit = SkylineMatcher.fit(observed: observed, skyline: { panorama.skylineAngle(at: $0) },
                                         headingRange: headingRange, pitchRange: pitchRange)
            let found = line
            await MainActor.run { self?.detected(fit: fit, line: found) }
        }
    }

    private func detected(fit: SkylineMatcher.Fit?, line: [CGPoint]) {
        detecting = false
        guard calibration == .automatic else { return }
        detectedPoints = line
        if let fit, fit.confident {
            headingTarget = fit.heading
            pitchTarget = fit.pitch
            autoState = .locked
            misses = 0
        } else {
            misses += 1
            if misses >= 6 { autoState = .unclear }
        }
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
        headingTarget = heading
        pitchTarget = pitch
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
        headingTarget = 0
        pitchTarget = 0
        pinned = false
        autoState = .searching
        misses = 0
        detectedPoints = []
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
/// imagen de la cámara reducida a una rejilla de brillo con la orientación de la pantalla.
enum PeakFinderGeometry {
    /// Dirección en el mundo de ARKit (x este, y arriba, −z norte).
    static func vector(azimuth: Double, elevation: Double) -> SIMD3<Float> {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return SIMD3(Float(cos(e) * sin(a)), Float(sin(e)), Float(-cos(e) * cos(a)))
    }

    /// Cámara × calibración: lleva un vector de dirección verdadero a coordenadas de recorte. El giro
    /// (`heading`) rota alrededor de la vertical (acimut + giro) y el desfase (`pitch`) alrededor del eje
    /// horizontal de hacia donde mira la cámara (`facing`, en el mundo de ARKit).
    static func calibratedTransform(projection: PeakFinderProjection, heading: Double, pitch: Double, facing: Double) -> simd_float4x4 {
        let turn = simd_float4x4(simd_quatf(angle: Float(-heading * .pi / 180), axis: SIMD3<Float>(0, 1, 0)))
        let a = facing * .pi / 180
        let right = SIMD3<Float>(Float(cos(a)), 0, Float(sin(a)))
        let tilt = simd_float4x4(simd_quatf(angle: Float(pitch * .pi / 180), axis: right))
        var place = matrix_identity_float4x4
        place.columns.0 = SIMD4<Float>(1_000, 0, 0, 0)
        place.columns.1 = SIMD4<Float>(0, 1_000, 0, 0)
        place.columns.2 = SIMD4<Float>(0, 0, 1_000, 0)
        place.columns.3 = SIMD4<Float>(projection.camera, 1)
        return projection.viewProjection * place * tilt * turn
    }

    /// Añade una línea suave por los puntos: curvas por los puntos medios de cada tramo, sin las
    /// esquinas de una polilínea (de cerca, con zoom, se notarían).
    static func addSmooth(_ points: [CGPoint], to path: inout Path) {
        guard points.count > 1 else { return }
        path.move(to: points[0])
        guard points.count > 2 else {
            path.addLine(to: points[1])
            return
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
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

    /// La imagen de la cámara en `columns`×`rows` de brillo (el plano Y), orientada como la pantalla.
    /// `toImage` pasa de coordenadas normalizadas de la pantalla a las de la imagen.
    static func lumaGrid(_ buffer: CVPixelBuffer, toImage: CGAffineTransform, columns: Int, rows: Int) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) >= 1, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard width > 2, height > 2 else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var grid = [UInt8](repeating: 0, count: columns * rows)
        for r in 0..<rows {
            for c in 0..<columns {
                let v = CGPoint(x: (Double(c) + 0.5) / Double(columns), y: (Double(r) + 0.5) / Double(rows)).applying(toImage)
                let x = min(width - 2, max(0, Int(v.x * Double(width))))
                let y = min(height - 2, max(0, Int(v.y * Double(height))))
                let p = y * stride + x
                let sum = Int(bytes[p]) + Int(bytes[p + 1]) + Int(bytes[p + stride]) + Int(bytes[p + stride + 1])
                grid[r * columns + c] = UInt8(sum / 4)
            }
        }
        return grid
    }
}
