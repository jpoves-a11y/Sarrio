import AVFoundation
import CoreLocation
import CoreMedia
import MapboxMaps
import os
import ReplayKit
import SarrioKit
import SwiftUI
import UIKit
import VideoToolbox

// MARK: - Grabación en directo

/// Graba el vídeo del replay en directo, en lo que dura el vuelo (como komoot): el vuelo se reproduce
/// a pantalla completa y la grabación de pantalla de iOS (ReplayKit) lo va grabando. Antes se descarga
/// el mapa de la ruta y se cargan todas sus vistas: en directo no se puede esperar a las teselas.
///
/// ReplayKit graba solo la ventana principal de la app. El mapa y la capa del vídeo van en una vista
/// dentro de ella (`LiveRecordingHost`): debajo del contenido mientras se prepara (Mapbox carga sin
/// verse) y delante al grabar. La ventana del progreso (`VideoExportWindow`) no sale en el vídeo.
@MainActor
final class ReplayLiveRecorder: NSObject {
    enum RecordError: LocalizedError {
        /// iOS no deja grabar la pantalla ahora (otra grabación, duplicar pantalla, restricciones)
        case unavailable
        /// Sin permiso para grabar la pantalla
        case declined
        /// No llegan fotogramas de la grabación (o llegan vacíos)
        case noFrames
        /// Se salió de la app o se cortó la grabación
        case interrupted
        /// Parada tocando la pantalla
        case stopped
        case writer(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: "La grabación de pantalla no está disponible ahora."
            case .declined: "Sin permiso para grabar la pantalla."
            case .noFrames: "La grabación de pantalla no ha llegado."
            case .interrupted: "La grabación se ha interrumpido."
            case .stopped: "Grabación parada."
            case .writer(let reason): "No se ha podido crear el vídeo (\(reason))."
            }
        }
    }

    /// Parte de la barra que es la descarga del mapa (el resto, cargar las vistas).
    private static let downloadShare = 0.3
    private static let log = Logger(subsystem: "com.poves.sarrio", category: "video")

    let job: ReplayVideoRenderer.Job
    let progress = ReplayVideoProgress()
    let live = VideoExportLive()
    let videoSize: CGSize
    private let mapView: MapView
    private let host: LiveRecordingHost
    private let overlay: LiveOverlayModel
    private let timeline: ReplayTimeline
    private let scene: ReplayScene
    private var director: ReplayDirector
    private let loadState = MapLoadState()
    private(set) var isPrepared = false
    private var writer: LiveVideoWriter?
    /// Vuelos grabados (o intentados): al repetir, la escena vuelve a empezar
    private var flights = 0

    // El vuelo
    private var link: CADisplayLink?
    private var flightStart: CFTimeInterval?
    private var lastElapsed = 0.0
    private var lastPublished: CFTimeInterval = 0
    private var checkedCapture = false
    private var flightEnded: CheckedContinuation<Void, Never>?
    private var abortReason: RecordError?
    private var observers: [NSObjectProtocol] = []

    // Para medir
    private var startedAt: CFTimeInterval = 0
    private var downloadSeconds = 0.0
    private var preparationSeconds = 0.0

    /// Segundos de vídeo: el vuelo y el principio del giro final.
    var duration: Double { timeline.total + ReplayVideoRenderer.tail }

    init(job: ReplayVideoRenderer.Job) {
        self.job = job
        let timeline = ReplayTimeline.video(plan: job.plan)
        self.timeline = timeline
        let scene = ReplayScene(timeline: timeline, color: UIColor(named: "AccentColor") ?? .systemOrange, summits: job.summits)
        scene.start = job.start
        scene.end = job.end
        self.scene = scene
        director = ReplayDirector(timeline: timeline)
        videoSize = VideoEncoding.size(screen: job.screenSize, scale: job.screenScale, maxWidth: ReplayVideoRenderer.maxWidth).pixels
        // A pantalla completa y a la escala de la pantalla: es lo que se ve y lo que se graba
        let bounds = CGRect(origin: .zero, size: job.screenSize)
        let mapView = ReplayScene.makeMapView(frame: bounds)
        mapView.isUserInteractionEnabled = false
        let rate = Float(max(60, UIScreen.main.maximumFramesPerSecond))
        mapView.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: rate, preferred: rate)
        // Todo el vuelo en memoria (como el replay de la app): al grabar no puede faltar ninguna zona
        mapView.mapboxMap.setTileCacheBudget(size: .tiles(640))
        self.mapView = mapView
        let overlay = LiveOverlayModel()
        self.overlay = overlay
        host = LiveRecordingHost(mapView: mapView, plan: job.plan, overlay: overlay, frame: bounds)
        super.init()
        loadState.attach(to: mapView)
        scene.setWeather(job.weather)
        scene.setSurroundings(job.surroundings)
        scene.install(on: mapView)
        scene.setCamera(timeline.overviewCamera)
    }

    // MARK: Preparar

    /// Descarga el mapa de la ruta y carga todas las vistas del vuelo, con el mapa debajo del
    /// contenido de la app. Lanza CancellationError al cancelar.
    func prepare() async throws {
        guard !isPrepared else { return }
        let progress = self.progress, live = self.live
        startedAt = CACurrentMediaTime()
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        live.start(title: job.title, phase: .downloading)
        if job.weather.hasWeather { overlay.weatherMark = await ReplayVideoRenderer.loadWeatherMark() }

        // 1. El mapa de la ruta, a disco (si ya estaba, es inmediato)
        progress.stage = .downloading
        let points = timeline.plan.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        _ = try await RouteMapDownload.run(job: job, points: points, progress: progress, live: live, share: Self.downloadShare)
        downloadSeconds = CACurrentMediaTime() - startedAt

        // 2. Todas las vistas del vuelo, cargadas en memoria (el mapa, en la ventana principal y tapado)
        await RouteMapDownload.waitUntilActive(progress)
        guard host.installBehind() else { throw RecordError.unavailable }
        progress.stage = .loading
        live.update(phase: .loading, fraction: progress.fraction, remaining: nil, force: true)
        let loaded = await loadState.preload(ReplayDirector.preloadCameras(for: timeline), warm: ReplayDirector.startCameras(for: timeline),
                                             on: mapView, scene: scene) { fraction in
            progress.fraction = Self.downloadShare + fraction * (1 - Self.downloadShare)
            live.update(phase: .loading, fraction: progress.fraction, remaining: nil)
        }
        try Task.checkCancellation()
        guard loaded else { throw CancellationError() }
        preparationSeconds = CACurrentMediaTime() - startedAt - downloadSeconds
        isPrepared = true
        progress.fraction = 1
        progress.stage = .ready
    }

    // MARK: Grabar

    /// Pide a iOS grabar la pantalla (aquí sale su permiso) y prepara el archivo. Lo que se graba antes
    /// de `fly()` no entra en el vídeo.
    func startCapture() async throws {
        let recorder = RPScreenRecorder.shared()
        // Una grabación que quedara abierta (de un intento anterior), fuera
        if recorder.isRecording { await Self.stopCapture() }
        guard recorder.isAvailable else { throw RecordError.unavailable }
        recorder.isMicrophoneEnabled = false
        let writer: LiveVideoWriter
        do {
            writer = try LiveVideoWriter(size: videoSize)
        } catch {
            throw RecordError.writer(error.localizedDescription)
        }
        let handler = LiveVideoWriter.captureHandler(for: writer)
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                recorder.startCapture(handler: handler) { @Sendable error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        } catch {
            writer.cancel()
            Self.log.info("Grabación en directo: no empieza (\(error.localizedDescription, privacy: .public))")
            // -5801: el usuario no ha dado permiso (RPRecordingErrorUserDeclined)
            throw (error as NSError).code == -5801 ? RecordError.declined : RecordError.unavailable
        }
        self.writer = writer
    }

    /// El vuelo, en tiempo real y a pantalla completa, mientras se graba. Devuelve el archivo del vídeo.
    func fly() async throws -> URL {
        guard let writer else { throw RecordError.unavailable }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        progress.stage = .recording
        progress.fraction = 0
        abortReason = nil
        checkedCapture = false
        flightStart = nil
        lastElapsed = 0

        // Desde el principio: la vista general, sin montañero ni ruta recorrida (al repetir, la escena
        // otra vez: las banderas vuelven a esconderse; el mapa ya cargado se queda)
        if flights > 0 { scene.install(on: mapView) }
        flights += 1
        director = ReplayDirector(timeline: timeline)
        scene.setHikerAlpha(0, animated: false)
        scene.drawTrail(to: 0)
        scene.updateSky(fraction: 0)
        scene.updateHiker(dt: 0)
        scene.setCamera(timeline.overviewCamera)
        overlay.fraction = 0
        host.bringToFront()
        // Hasta que la grabación tenga un fotograma con el mapa ya delante (como mucho medio segundo):
        // es el primero del vídeo, la vista general quieta
        let shown = CACurrentMediaTime()
        let clock = FrameClock(rate: 60)
        clock.start()
        for _ in 0..<30 {
            await clock.next()
            if let latest = writer.latestFrame, latest > shown + 0.017 { break }
        }
        await clock.next()
        clock.stop()
        watchInterruptions()

        let flightStarted = CACurrentMediaTime()
        // (Si se paró justo antes de empezar, no se vuela)
        if abortReason == nil {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                flightEnded = continuation
                let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                let rate = Float(max(60, UIScreen.main.maximumFramesPerSecond))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: rate, preferred: rate)
                link.add(to: .main, forMode: .common)
                self.link = link
            }
        }
        let recordingSeconds = CACurrentMediaTime() - flightStarted
        stopWatchingInterruptions()
        await Self.stopCapture()
        host.sendToBack()
        self.writer = nil
        live.update(phase: .rendering, fraction: 1, remaining: nil, force: true)

        if let abortReason {
            writer.cancel()
            throw abortReason
        }
        guard let url = await writer.close() else { throw RecordError.writer(writer.failure ?? "sin fotogramas") }

        let stats = writer.stats
        let text = String(format: "En directo · Descarga %.0f s · Preparación %.0f s · Grabación %.0f s (%ld fotogramas, %ld huecos repetidos, %ld descartados, %ld sin sitio en el codificador) · %.0f×%.0f px",
                          downloadSeconds, preparationSeconds, recordingSeconds, stats.written, stats.held, stats.discarded, stats.notReady,
                          videoSize.width, videoSize.height)
        progress.timings = text
        Self.log.info("Vídeo: \(text, privacy: .public)")
        return url
    }

    /// Para la grabación (tocando la pantalla): el vuelo acaba y no hay vídeo.
    func stop() {
        abort(.stopped)
    }

    /// Lo deja todo: para lo que quede y quita el mapa de la ventana.
    func discard() {
        if link != nil { abort(.stopped) }
        stopWatchingInterruptions()
        writer?.cancel()
        writer = nil
        let recorder = RPScreenRecorder.shared()
        if recorder.isRecording { recorder.stopCapture(handler: nil) }
        host.remove()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Vuelo

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        guard let writer else { abort(.interrupted); return }
        if flightStart == nil {
            flightStart = now
            // El vídeo empieza con el fotograma que sale en este refresco
            writer.begin(at: now)
        }
        let elapsed = now - (flightStart ?? now)
        let dt = max(0, elapsed - lastElapsed)
        lastElapsed = elapsed
        if elapsed >= duration {
            writer.finish(at: now)
            endFlight()
            return
        }
        let frame = director.frame(at: elapsed, dt: dt)
        scene.setHikerAlpha(frame.showsHiker ? 1 : 0, animated: true)
        scene.setCamera(frame.camera)
        scene.drawTrail(to: frame.trail)
        scene.updateSky(fraction: frame.run / max(1, timeline.plan.length))
        scene.updateHiker(dt: dt)
        publish(fraction: min(1, frame.run / max(1, timeline.plan.length)), elapsed: elapsed)

        // Que la grabación llegue de verdad: si no, se hace fotograma a fotograma
        let health = writer.health
        if health.failed {
            abort(.interrupted)
        } else if !checkedCapture, elapsed > 2.5 {
            // (Al principio la vista general está quieta 0,8 s: iOS solo manda fotogramas si algo cambia)
            checkedCapture = true
            if health.received == 0 || (health.probed >= 8 && health.flat == health.probed) {
                Self.log.error("Grabación en directo: \(health.received) fotogramas, \(health.flat) de \(health.probed) vacíos")
                abort(.noFrames)
            }
        }
    }

    /// Las cifras de encima a ~15 Hz (como el vídeo de antes: no se nota y aligera) y el progreso.
    private func publish(fraction: Double, elapsed: Double) {
        let now = CACurrentMediaTime()
        guard now - lastPublished >= 1.0 / 15 || fraction >= 1 else { return }
        lastPublished = now
        overlay.fraction = fraction
        progress.fraction = min(1, elapsed / duration)
        live.update(phase: .rendering, fraction: progress.fraction, remaining: max(0, duration - elapsed))
    }

    private func abort(_ reason: RecordError) {
        if abortReason == nil { abortReason = reason }
        endFlight()
    }

    private func endFlight() {
        link?.invalidate()
        link = nil
        flightEnded?.resume()
        flightEnded = nil
    }

    /// Al salir de la app (o una llamada) se corta: iOS deja de dibujar el mapa.
    private func watchInterruptions() {
        stopWatchingInterruptions()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.abort(.interrupted) }
        })
    }

    private func stopWatchingInterruptions() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private static func stopCapture() async {
        let recorder = RPScreenRecorder.shared()
        guard recorder.isRecording else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            recorder.stopCapture { @Sendable _ in continuation.resume() }
        }
    }
}

// MARK: - El archivo

/// Escribe el vídeo con los fotogramas que da ReplayKit (en su propia cola): `FramePacer` elige uno
/// por cada 1/30 s, se escala a Full HD con VideoToolbox y se codifica en H.264. Nunca añade un
/// fotograma sin que el codificador esté listo (AVFoundation lanzaría una excepción y cerraría la app):
/// si no lo está, ese se descarta.
final class LiveVideoWriter: @unchecked Sendable {
    struct Health {
        /// Fotogramas llegados desde que empezó el vuelo
        var received = 0
        /// Fotogramas mirados y cuántos eran planos (sin nada: negro o de un color)
        var probed = 0
        var flat = 0
        /// La grabación de iOS ha dado un error
        var failed = false
    }

    struct Stats {
        var written = 0
        var held = 0
        var discarded = 0
        var notReady = 0
    }

    let url: URL
    private let lock = NSLock()
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let transfer: VTPixelTransferSession?
    private var pacer = FramePacer<CMSampleBuffer>(fps: Double(VideoEncoding.framesPerSecond))
    /// Diferencia entre el reloj de los fotogramas de ReplayKit y el de la pantalla (0: el mismo, lo normal)
    private var clockOffset: Double?
    /// El último fotograma antes de empezar: la vista general quieta, para el principio del vídeo (iOS
    /// solo manda fotogramas cuando algo cambia en la pantalla)
    private var lastBeforeStart: CMSampleBuffer?
    private var sessionStarted = false
    private var closed = false
    private var lastSlot: Int?
    private var written = 0
    private var notReady = 0
    private var healthState = Health()
    private var latestTime: Double?
    private(set) var failure: String?

    init(size: CGSize) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("sarrio-live-\(UUID().uuidString).mp4")
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: VideoEncoding.settings(size: size))
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(input) else { throw ReplayVideoRenderer.RenderError.writer("formato") }
        writer.add(input)
        guard writer.startWriting() else { throw ReplayVideoRenderer.RenderError.writer(writer.error?.localizedDescription ?? "inicio") }
        // Escalar (de los píxeles de la pantalla a Full HD) y pasar a BT.709, en el hardware
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        if let session {
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal)
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        }
        transfer = session
    }

    /// Lo que ReplayKit llama con cada fotograma y sonido, en su cola. Se crea fuera del hilo principal
    /// a propósito: si el cierre heredara el actor principal, Swift 6 cerraría la app al comprobarlo.
    static func captureHandler(for writer: LiveVideoWriter) -> @Sendable (CMSampleBuffer, RPSampleBufferType, Error?) -> Void {
        { sampleBuffer, type, error in writer.handle(sampleBuffer, type: type, error: error) }
    }

    /// El vídeo empieza en el fotograma de la hora `time` (la de la pantalla: CACurrentMediaTime).
    func begin(at time: Double) {
        lock.lock()
        pacer.begin(at: time)
        if let first = lastBeforeStart { _ = pacer.add(first, at: time) }
        lastBeforeStart = nil
        lock.unlock()
    }

    /// Lo que llegue después de `time` no entra.
    func finish(at time: Double) {
        lock.lock()
        pacer.finish(at: time)
        lock.unlock()
    }

    var health: Health {
        lock.lock()
        defer { lock.unlock() }
        return healthState
    }

    /// La hora (de la pantalla) del último fotograma llegado.
    var latestFrame: Double? {
        lock.lock()
        defer { lock.unlock() }
        return latestTime
    }

    var stats: Stats {
        lock.lock()
        defer { lock.unlock() }
        return Stats(written: written, held: pacer.heldSlots, discarded: pacer.discarded, notReady: notReady)
    }

    private func handle(_ sampleBuffer: CMSampleBuffer, type: RPSampleBufferType, error: Error?) {
        guard type == .video else { return }
        lock.lock()
        defer { lock.unlock() }
        if error != nil {
            healthState.failed = true
            return
        }
        guard !closed, CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let stamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard stamp.isFinite else { return }
        // Los fotogramas de ReplayKit llevan la hora del sistema (la de CACurrentMediaTime). Si no, se
        // pasa a ella con la hora de llegada del primero
        if clockOffset == nil {
            let arrival = CACurrentMediaTime()
            clockOffset = abs(arrival - stamp) < 1 ? 0 : arrival - stamp
        }
        let time = stamp + (clockOffset ?? 0)
        latestTime = time
        guard pacer.start != nil else {
            lastBeforeStart = sampleBuffer
            return
        }
        if let start = pacer.start, time >= start {
            healthState.received += 1
            if healthState.probed < 12, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
                healthState.probed += 1
                if Self.isFlat(pixels) { healthState.flat += 1 }
            }
        }
        if let ready = pacer.add(sampleBuffer, at: time) { write(ready.frame, slot: ready.slot) }
    }

    /// Con el cerrojo puesto.
    private func write(_ sampleBuffer: CMSampleBuffer, slot: Int) {
        guard writer.status == .writing, let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMTime(value: CMTimeValue(slot), timescale: VideoEncoding.framesPerSecond)
        if !sessionStarted {
            writer.startSession(atSourceTime: time)
            sessionStarted = true
        }
        guard input.isReadyForMoreMediaData else {
            notReady += 1
            return
        }
        guard let transfer, let pool = adaptor.pixelBufferPool else { return }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        guard let target = created, VTPixelTransferSessionTransferImage(transfer, from: source, to: target) == noErr else { return }
        if adaptor.append(target, withPresentationTime: time) {
            written += 1
            lastSlot = slot
        } else {
            failure = writer.error?.localizedDescription
        }
    }

    /// Tras parar la grabación: el último fotograma pendiente, el final y el archivo. nil si no hay vídeo.
    func close() async -> URL? {
        let end: CMTime? = lock.withLock {
            closed = true
            if let last = pacer.flush() { write(last.frame, slot: last.slot) }
            return lastSlot.map { CMTime(value: CMTimeValue($0 + 1), timescale: VideoEncoding.framesPerSecond) }
        }
        guard let end, writer.status == .writing else {
            cancel()
            return nil
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        let writer = self.writer
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { @Sendable in continuation.resume() }
        }
        guard writer.status == .completed else {
            failure = writer.error?.localizedDescription ?? "cierre"
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    func cancel() {
        lock.lock()
        closed = true
        if writer.status == .writing { writer.cancelWriting() }
        lock.unlock()
        try? FileManager.default.removeItem(at: url)
    }

    /// Un fotograma sin nada (negro o de un solo color): la grabación no ve el mapa.
    private static func isFlat(_ pixels: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pixels)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pixels, 0) : CVPixelBufferGetBaseAddress(pixels) else { return false }
        let width = planar ? CVPixelBufferGetWidthOfPlane(pixels, 0) : CVPixelBufferGetWidth(pixels)
        let height = planar ? CVPixelBufferGetHeightOfPlane(pixels, 0) : CVPixelBufferGetHeight(pixels)
        let rowBytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) : CVPixelBufferGetBytesPerRow(pixels)
        guard width > 16, height > 16 else { return false }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var lowest = 255, highest = 0
        for j in 1..<16 {
            for i in 1..<16 {
                let x = width * i / 16, y = height * j / 16
                // Plano: el brillo (Y); si no, BGRA (el canal más alto)
                let value: Int
                if planar {
                    value = Int(bytes[y * rowBytes + x])
                } else {
                    let p = y * rowBytes + x * 4
                    value = max(Int(bytes[p]), Int(bytes[p + 1]), Int(bytes[p + 2]))
                }
                lowest = min(lowest, value)
                highest = max(highest, value)
            }
        }
        return highest - lowest <= 6
    }
}

// MARK: - Lo que se graba

/// Las cifras y la marca del tiempo de la capa del vídeo en directo.
@MainActor
@Observable
final class LiveOverlayModel {
    var fraction: Double = 0
    var weatherMark: UIImage?
}

/// El mapa del vídeo y su capa (marca, cifras, crédito del tiempo), a pantalla completa dentro de la
/// ventana principal: es lo que graba ReplayKit.
@MainActor
final class LiveRecordingHost: UIView {
    private let mapView: MapView
    private let overlay: UIHostingController<LiveVideoOverlay>

    init(mapView: MapView, plan: ReplayPlan, overlay model: LiveOverlayModel, frame: CGRect) {
        self.mapView = mapView
        overlay = UIHostingController(rootView: LiveVideoOverlay(plan: plan, model: model))
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.frame = bounds
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(mapView)
        overlay.safeAreaRegions = []
        overlay.view.backgroundColor = .clear
        overlay.view.isUserInteractionEnabled = false
        overlay.view.frame = bounds
        overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(overlay.view)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// En la ventana principal, debajo de todo: Mapbox dibuja y carga sin verse. False si no hay ventana.
    func installBehind() -> Bool {
        guard let window = Self.mainWindow() else { return false }
        if superview !== window {
            removeFromSuperview()
            frame = window.bounds
            window.insertSubview(self, at: 0)
        } else {
            window.sendSubviewToBack(self)
        }
        return true
    }

    func bringToFront() {
        superview?.bringSubviewToFront(self)
    }

    func sendToBack() {
        superview?.sendSubviewToBack(self)
    }

    func remove() {
        removeFromSuperview()
    }

    /// La ventana de la app (la que graba ReplayKit), no la del vídeo.
    static func mainWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first { !($0 is VideoExportWindow) && $0.windowLevel == .normal }
    }
}

/// La capa del vídeo sobre el mapa, en directo: la misma que se pintaba fotograma a fotograma (maqueta
/// de 390 pt de ancho, escalada a la pantalla), con las cifras centradas bajo la marca.
struct LiveVideoOverlay: View {
    let plan: ReplayPlan
    let model: LiveOverlayModel

    var body: some View {
        GeometryReader { geo in
            let width: CGFloat = 390
            let scale = geo.size.width / width
            let height = geo.size.height / max(0.01, scale)
            ZStack(alignment: .top) {
                ReplayVideoOverlay(plan: plan, fraction: 0, weatherMark: model.weatherMark, part: .fixed)
                    .frame(width: width, height: height)
                ReplayVideoOverlay(plan: plan, fraction: model.fraction, weatherMark: nil, part: .counters)
                    .padding(.top, ReplayVideoOverlay.statsTop - ReplayVideoOverlay.statsMargin)
            }
            .frame(width: width, height: height, alignment: .top)
            .scaleEffect(scale, anchor: .topLeading)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
    }
}
