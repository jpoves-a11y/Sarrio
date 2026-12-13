import ARKit
import AVFoundation
import CoreLocation
import QuartzCore
import SarrioKit
import SwiftUI

/// La cámara en un instante: lo que hace falta para pasar de direcciones a la pantalla y al revés.
struct PeakFinderProjection: Sendable {
    var viewProjection: simd_float4x4
    var inverse: simd_float4x4
    var camera: SIMD3<Float>
    var size: CGSize
    /// Puntos de pantalla por grado (para el ajuste a mano y el campo de visión).
    var pointsPerDegree: Double
}

/// «Picos a la vista»: la cámara con los nombres de los picos que tienes delante.
///
/// - Dónde estás: el GPS (y la altitud del relieve en tu punto).
/// - Hacia dónde miras: ARKit, alineado con la gravedad y la brújula (`gravityAndHeading`).
/// - Qué se ve desde ahí: `Panorama` (horizonte, crestas y picos que no tapa nada), con el relieve de
///   `TerrainTileStore` y los picos de `PeakPackStore`.
/// - Encajarlo con la imagen, porque la brújula se desvía unos grados: solo (`automatic`: se detecta la
///   línea de las montañas en la imagen y se encaja con el horizonte calculado) o a mano (`manual`:
///   arrastrando).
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

    private(set) var phase: Phase = .starting
    private(set) var panorama: Panorama?
    var calibration: Calibration = .automatic {
        didSet {
            guard calibration != oldValue else { return }
            autoState = .searching
            misses = 0
            detectedLine = []
        }
    }
    /// Giro y desfase vertical (grados) que encajan lo calculado con lo que ve la cámara.
    private(set) var heading: Double = 0
    private(set) var pitch: Double = 0
    private(set) var autoState: AutoState = .searching
    /// La línea de las montañas detectada en la imagen (en pantalla), para ver cómo la encuentra.
    private(set) var detectedLine: [CGPoint] = []
    var selected: Panorama.SightedPeak?
    /// Hacia dónde mira la cámara (rumbo verdadero, ya calibrado).
    private(set) var facing: Double = 0

    let session = ARSession()
    @ObservationIgnored private(set) var projection: PeakFinderProjection?
    @ObservationIgnored var viewport: CGSize = .zero
    private let peakStore: PeakPackStore
    private let locationManager = CLLocationManager()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var locationTask: Task<Void, Never>?
    @ObservationIgnored private var computedAt: CLLocation?
    @ObservationIgnored private var building = false
    @ObservationIgnored private var detecting = false
    @ObservationIgnored private var lastDetection: CFTimeInterval = 0
    @ObservationIgnored private var misses = 0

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
        phase = .locating

        // El mundo de ARKit alineado con la gravedad y el norte (de la brújula): x este, y arriba, −z norte
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravityAndHeading
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])

        link?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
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
        panorama = built
        computedAt = location
        phase = .ready
    }

    private func loaded(_ fraction: Double) {
        if case .loading = phase { phase = .loading(fraction) }
    }

    // MARK: Cada fotograma

    @objc private func tick(_ link: CADisplayLink) {
        if phase == .locating, [.denied, .restricted].contains(locationManager.authorizationStatus) {
            phase = .denied("Sarrio necesita tu ubicación para saber qué picos tienes delante. Actívala en Ajustes → Sarrio → Ubicación.")
        }
        guard let frame = session.currentFrame, viewport.width > 0, viewport.height > 0 else { return }
        let camera = frame.camera
        let view = camera.viewMatrix(for: .portrait)
        let proj = camera.projectionMatrix(for: .portrait, viewportSize: viewport, zNear: 0.1, zFar: 5_000)
        let viewProjection = proj * view
        let position = camera.transform.columns.3
        let projection = PeakFinderProjection(
            viewProjection: viewProjection, inverse: viewProjection.inverse,
            camera: SIMD3(position.x, position.y, position.z), size: viewport,
            pointsPerDegree: Double(proj.columns.1.y) * Double(viewport.height) / 2 * .pi / 180
        )
        self.projection = projection

        // Rumbo de la cámara para la brújula de arriba (solo si cambia un grado)
        if let center = PeakFinderGeometry.direction(at: CGPoint(x: viewport.width / 2, y: viewport.height / 2), projection: projection) {
            let azimuth = Sight.normalizedAzimuth(center.azimuth - heading)
            if abs(Sight.azimuthDifference(facing, azimuth)) >= 1 { facing = azimuth }
        }

        // Calibración automática, unas tres veces por segundo
        if calibration == .automatic, let panorama, panorama.hasTerrain, !detecting, link.targetTimestamp - lastDetection > 0.33 {
            lastDetection = link.targetTimestamp
            detect(frame: frame, projection: projection, panorama: panorama)
        }
    }

    // MARK: Calibración automática

    /// Busca la línea de las montañas en la imagen (cerca de donde debería estar) y la encaja con el
    /// horizonte calculado; el giro y el desfase se acercan poco a poco al encaje (sin saltos).
    private func detect(frame: ARFrame, projection: PeakFinderProjection, panorama: Panorama) {
        let columns = 96, rows = 160
        let toImage = frame.displayTransform(for: .portrait, viewportSize: projection.size).inverted()
        guard let luma = PeakFinderGeometry.lumaGrid(frame.capturedImage, toImage: toImage, columns: columns, rows: rows) else { return }
        let heading = self.heading, pitch = self.pitch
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
            let fit = SkylineMatcher.fit(observed: observed, skyline: { panorama.skylineAngle(at: $0) })
            let found = line
            await MainActor.run { self?.detected(fit: fit, line: found) }
        }
    }

    private func detected(fit: SkylineMatcher.Fit?, line: [CGPoint]) {
        detecting = false
        guard calibration == .automatic else { return }
        detectedLine = line
        if let fit, fit.confident {
            heading += Sight.azimuthDifference(heading, fit.heading) * 0.35
            pitch += (fit.pitch - pitch) * 0.35
            autoState = .locked
            misses = 0
        } else {
            misses += 1
            if misses >= 6 { autoState = .unclear }
        }
    }

    // MARK: Calibración a mano

    /// Arrastrar mueve las crestas y los nombres con el dedo (desde la calibración de cuando empezó).
    func adjust(from start: (heading: Double, pitch: Double), translation: CGSize) {
        if calibration != .manual { calibration = .manual }
        let k = max(1, projection?.pointsPerDegree ?? 8)
        heading = start.heading + Double(translation.width) / k
        pitch = max(-5, min(5, start.pitch - Double(translation.height) / k))
    }

    func resetCalibration() {
        heading = 0
        pitch = 0
        autoState = .searching
        misses = 0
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

    /// Dónde cae en la pantalla una dirección (nil si queda detrás de la cámara).
    static func screenPoint(azimuth: Double, elevation: Double, projection: PeakFinderProjection) -> CGPoint? {
        let world = projection.camera + vector(azimuth: azimuth, elevation: elevation) * 1_000
        let clip = projection.viewProjection * SIMD4<Float>(world, 1)
        guard clip.w > 0.001 else { return nil }
        let x = Double(clip.x / clip.w), y = Double(clip.y / clip.w)
        return CGPoint(x: (x + 1) / 2 * projection.size.width, y: (1 - y) / 2 * projection.size.height)
    }

    /// La dirección que se ve en un punto de la pantalla.
    static func direction(at point: CGPoint, projection: PeakFinderProjection) -> (azimuth: Double, elevation: Double)? {
        let x = Float(2 * point.x / projection.size.width - 1), y = Float(1 - 2 * point.y / projection.size.height)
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
