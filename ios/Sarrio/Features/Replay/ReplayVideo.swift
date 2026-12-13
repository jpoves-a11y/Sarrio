import ActivityKit
import AVFoundation
import CoreLocation
import MapboxMaps
import os
import Photos
import SarrioKit
import SwiftUI
import UIKit
import WeatherKit

// MARK: - El vídeo del replay

/// Cuánto lleva el vídeo, para la pantalla de progreso.
@MainActor
@Observable
final class ReplayVideoProgress {
    enum Stage { case downloading, loading, rendering, joining }
    /// 0…1 del trabajo entero (descargar el mapa, cargarlo y luego los fotogramas)
    var fraction: Double = 0
    var stage: Stage = .downloading
    var isLoadingMap: Bool { stage == .downloading || stage == .loading }
    /// Cuánto ha tardado cada parte (al terminar)
    var timings: String?
    /// La app ha salido: el mapa no se dibuja en segundo plano, se sigue al volver
    var isPaused = false
    /// Segundos que faltan, en cuanto hay unos cuantos fotogramas hechos
    var remaining: Double?
}

/// Hace el vídeo del replay sin grabar la pantalla (portado del de KM2). La misma animación que en la
/// app (`ReplayDirector` y `ReplayScene`) se calcula fotograma a fotograma a 30 fps exactos, en un mapa
/// propio a la resolución de la pantalla (que Mapbox solo dibuja en pantalla: se ve, en pequeño, en la
/// pantalla de progreso):
/// 1. Primero se cargan todas las vistas por las que pasa el replay.
/// 2. Cada fotograma se prepara y espera a que Mapbox lo haya dibujado entero (teselas, relieve 3D,
///    la línea, las banderas); entonces se copia al vídeo con los datos y la marca de Sarrio encima.
/// Las banderas, el montañero y el tiempo sobre el cristal avanzan con el reloj del vídeo, no el real.
/// Si la app sale (o se bloquea el móvil), espera y sigue al volver sin perder lo hecho.
@MainActor
final class ReplayVideoRenderer {
    struct Job: Identifiable {
        let id = UUID()
        /// La salida (para guardar el mapa de su ruta)
        let activityId: String
        let plan: ReplayPlan
        let summits: [PeakRef]
        let start: Date?
        let end: Date?
        let weather: ReplayWeather
        let title: String
        /// Puntos de la pantalla y su escala: el vídeo sale a su resolución nativa
        let screenSize: CGSize
        let screenScale: CGFloat
    }

    enum RenderError: LocalizedError {
        case capture
        case writer(String)

        var errorDescription: String? {
            switch self {
            case .capture: "No se ha podido dibujar el mapa del vídeo."
            case .writer(let reason): "No se ha podido crear el vídeo (\(reason))."
            }
        }
    }

    static let framesPerSecond: Int32 = 30
    /// Segundos tras la llegada: el principio del giro lento
    static let tail: Double = 3
    /// Partes de la barra: descargar el mapa, cargar las vistas de arranque y el resto, los fotogramas
    private static let downloadShare = 0.2
    private static let loadingShare = 0.28
    private static let log = Logger(subsystem: "com.poves.sarrio", category: "video")

    let progress = ReplayVideoProgress()
    let live = VideoExportLive()
    let mapView: MapView
    let mapSize: CGSize
    let videoSize: CGSize

    private let job: Job
    private let timeline: ReplayTimeline
    private let scene: ReplayScene
    private var director: ReplayDirector
    private let loadState = MapLoadState()
    private let clock: FrameClock
    private var overlayCache: (key: String, image: CGImage)?
    private var staticLayer: CGImage?
    /// El tramo que se está escribiendo, los que se han cerrado al salir y su cierre en curso.
    private var segment: VideoSegment?
    private var closedSegments: [VideoSegment] = []
    private var closingSegment: Task<Bool, Never>?
    private var finishedOK = false
    private var weatherMark: UIImage?
    private var observers: [NSObjectProtocol] = []

    init(job: Job) {
        self.job = job
        let timeline = ReplayTimeline(plan: job.plan)
        self.timeline = timeline
        let scene = ReplayScene(timeline: timeline, color: UIColor(named: "AccentColor") ?? .systemOrange, summits: job.summits)
        scene.start = job.start
        scene.end = job.end
        scene.videoClock = true
        self.scene = scene
        director = ReplayDirector(timeline: timeline)
        // Resolución nativa de la pantalla, en píxeles pares (como pide el codificador)
        let scale = max(1, job.screenScale)
        let pixelsW = (job.screenSize.width * scale / 2).rounded(.down) * 2
        let pixelsH = (job.screenSize.height * scale / 2).rounded(.down) * 2
        videoSize = CGSize(width: max(2, pixelsW), height: max(2, pixelsH))
        mapSize = CGSize(width: videoSize.width / scale, height: videoSize.height / scale)
        mapView = ReplayScene.makeMapView(frame: CGRect(origin: .zero, size: mapSize))
        let rate = max(60, UIScreen.main.maximumFramesPerSecond)
        clock = FrameClock(rate: rate)
        mapView.isUserInteractionEnabled = false
        mapView.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: Float(rate), preferred: Float(rate))
        mapView.mapboxMap.setTileCacheBudget(size: .tiles(320))
        loadState.attach(to: mapView)
        scene.setWeather(job.weather)
        scene.install(on: mapView)
        scene.setCamera(timeline.overviewCamera)
    }

    /// Segundos de vídeo.
    var duration: Double { timeline.total + Self.tail }

    /// Hace el vídeo y devuelve su archivo (en la carpeta temporal). Lanza CancellationError al cancelar.
    func render() async throws -> URL {
        UIApplication.shared.isIdleTimerDisabled = true
        live.start(title: job.title, phase: .downloading)
        watchAppState()
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
        }
        do {
            let url = try await make()
            live.end(phase: .done)
            return url
        } catch {
            live.end(phase: error is CancellationError ? nil : .failed)
            throw error
        }
    }

    private func make() async throws -> URL {
        let started0 = CACurrentMediaTime()
        weatherMark = job.weather.hasWeather ? await Self.loadWeatherMark() : nil
        let progress = self.progress
        let live = self.live

        // 1. El mapa de la ruta, descargado en paralelo (satélite y relieve a disco). No usa la GPU:
        // sigue con la app fuera o el móvil bloqueado (iOS 26+). Si ya estaba guardado, es inmediato.
        progress.stage = .downloading
        let mapComplete = try await downloadMap()
        let downloaded = CACurrentMediaTime()

        // 2. Las vistas del replay cargadas antes del primer fotograma. Con el mapa en disco basta con
        // las del arranque (cada fotograma espera igualmente a estar completo); sin él, todas.
        await waitUntilActive()
        progress.stage = .loading
        live.update(phase: .loading, fraction: progress.fraction, remaining: nil, force: true)
        let cameras = mapComplete ? [] : ReplayDirector.preloadCameras(for: timeline)
        let warm = ReplayDirector.startCameras(for: timeline)
        let loaded = await loadState.preload(cameras, warm: warm, on: mapView, scene: scene) { fraction in
            progress.fraction = Self.downloadShare + fraction * (Self.loadingShare - Self.downloadShare)
            live.update(phase: .loading, fraction: progress.fraction, remaining: nil)
        }
        try Task.checkCancellation()
        guard loaded else { throw CancellationError() }
        progress.stage = .rendering
        let preloaded = CACurrentMediaTime()
        defer {
            if finishedOK {
                let end = CACurrentMediaTime()
                let text = "Hecho en \(Self.clock(end - started0)) · mapa \(Self.clock(preloaded - started0)) · fotogramas \(Self.clock(end - preloaded))"
                progress.timings = text
                Self.log.info("Vídeo: descarga \(downloaded - started0, format: .fixed(precision: 1)) s, carga \(preloaded - downloaded, format: .fixed(precision: 1)) s, fotogramas y unión \(end - preloaded, format: .fixed(precision: 1)) s, mapa completo: \(mapComplete)")
            }
        }

        // 2. Los fotogramas, por tramos: cada tramo es un archivo con su codificador. Al salir de la app
        // iOS apaga el codificador (el archivo quedaría roto: «Operation interrupted»), así que el tramo
        // se cierra antes; al volver se abre otro. Al final se unen sin recodificar.
        clock.start()
        defer { clock.stop() }
        let step = 1 / Double(Self.framesPerSecond)
        let frames = Int((duration / step).rounded(.up))
        var started = CACurrentMediaTime()
        var timedFrames = 0
        var failing = 0
        var done: [VideoSegment] = []
        defer {
            // Si no se llega al final, fuera los archivos
            if !finishedOK {
                for seg in done { try? FileManager.default.removeItem(at: seg.url) }
                segment?.cancel()
                segment = nil
            }
        }

        var index = 0
        /// El último fotograma escrito, para repetirlo si el siguiente es idéntico (la vista fija del
        /// principio, sin montañero ni tiempo): no hace falta esperar a Mapbox para lo mismo
        var previous: (buffer: CVPixelBuffer, camera: ReplayCamera, segment: VideoSegment)?
        while index < frames {
            try Task.checkCancellation()
            if segment == nil { segment = try VideoSegment(size: videoSize, firstIndex: index, director: director) }
            let elapsed = Double(index) * step
            let dt = index == 0 ? 0 : step
            let frame = director.frame(at: elapsed, dt: dt)
            apply(frame, dt: dt)

            if let previous, let current = segment, previous.segment === current, previous.camera == frame.camera,
               frame.run == 0, !frame.showsHiker, !job.weather.hasWeather,
               UIApplication.shared.applicationState == .active, current.append(previous.buffer, at: index) {
                progress.fraction = Self.loadingShare + (1 - Self.loadingShare) * Double(index + 1) / Double(frames)
                live.update(phase: .rendering, fraction: progress.fraction, remaining: progress.remaining)
                index += 1
                continue
            }
            let overlay = autoreleasepool { overlayImage(for: frame) }

            var buffer: CVPixelBuffer?
            var rollback = false
            capture: while true {
                // Fuera de la app el mapa no se dibuja: se espera a volver y se repite este fotograma
                if await waitUntilActive() {
                    started = CACurrentMediaTime()
                    timedFrames = 0
                }
                // El tramo que se cerró al salir (aunque se volviera enseguida): si no quedó bien, se rehace
                if let closing = closingSegment {
                    closingSegment = nil
                    if await closing.value {
                        done.append(contentsOf: closedSegments)
                        closedSegments = []
                    } else {
                        rollback = true
                        break capture
                    }
                }
                if segment == nil { segment = try VideoSegment(size: videoSize, firstIndex: index, director: director) }
                let errorsBefore = loadState.errors
                // Un fotograma completo dibujado después de mover la cámara y un refresco más (para que
                // esté ya en pantalla): ni atrasado ni repetido
                let settled = await loadState.settleFresh(clock: clock, maxSeconds: failing >= 5 ? 0.15 : (index == 0 ? 5 : 3))
                failing = !settled && loadState.errors > errorsBefore ? failing + 1 : 0
                try Task.checkCancellation()
                guard UIApplication.shared.applicationState == .active, let current = segment else { continue }

                guard let created = try await current.makeBuffer() else { rollback = true; break capture }
                var drew = autoreleasepool { draw(overlay: overlay, into: created, forcingUpdate: !settled) }
                var retries = 0
                while !drew && retries < 3 && UIApplication.shared.applicationState == .active {
                    retries += 1
                    _ = await loadState.settle(clock: clock, maxSeconds: 0.5)
                    try Task.checkCancellation()
                    drew = autoreleasepool { draw(overlay: overlay, into: created, forcingUpdate: true) }
                }
                // Si la app salió mientras tanto, el fotograma puede estar a medias: otra vez al volver
                guard UIApplication.shared.applicationState == .active, segment === current else { continue }
                guard drew else { throw RenderError.capture }
                buffer = created
                break
            }

            if !rollback, let buffer, let current = segment {
                if current.append(buffer, at: index) {
                    previous = (buffer, frame.camera, current)
                } else {
                    rollback = true
                }
            }
            if rollback {
                // El codificador se cortó antes de cerrar el tramo: se rehace desde su principio
                // El más antiguo de los perdidos (los cerrados al salir van antes que el abierto)
                let failed = closedSegments.first ?? segment
                segment?.cancel()
                segment = nil
                for lost in closedSegments { lost.cancel() }
                closedSegments = []
                if let failed {
                    director = failed.directorAtStart
                    index = failed.firstIndex
                }
                previous = nil
                continue
            }

            progress.fraction = Self.loadingShare + (1 - Self.loadingShare) * Double(index + 1) / Double(frames)
            timedFrames += 1
            if timedFrames == 1 {
                started = CACurrentMediaTime()
            } else if timedFrames >= 15 {
                let perFrame = (CACurrentMediaTime() - started) / Double(timedFrames - 1)
                progress.remaining = perFrame * Double(frames - index - 1)
            }
            live.update(phase: .rendering, fraction: progress.fraction, remaining: progress.remaining)
            index += 1
            if frame.isOver { break }
        }

        // 3. Se cierra el último tramo y se unen todos
        progress.stage = .joining
        if let closing = closingSegment {
            closingSegment = nil
            if await closing.value { done.append(contentsOf: closedSegments) }
            closedSegments = []
        }
        if let last = segment {
            segment = nil
            guard await last.finish() else { throw RenderError.writer(last.errorText ?? "cierre") }
            done.append(last)
        }
        guard !done.isEmpty else { throw RenderError.writer("sin fotogramas") }
        let url = try await VideoSegment.join(done)
        finishedOK = true
        return url
    }

    // MARK: Descarga del mapa

    /// Descarga el mapa de la ruta. Con la app fuera sigue (iOS 26+: tarea continua; antes, el rato
    /// extra que da iOS); si se corta, se reintenta al volver (lo ya descargado se queda). Si termina
    /// estando fuera, avisa: el resto (dibujar el vídeo) necesita la app abierta.
    private func downloadMap() async throws -> Bool {
        let progress = self.progress
        let live = self.live
        let points = timeline.plan.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        let work = BackgroundWork.begin(title: "Vídeo de \(job.title)", subtitle: "Descargando el mapa")
        var complete = false
        for _ in 0..<3 {
            complete = await MapPrefetcher.shared.prefetchRoute(activityId: job.activityId, points: points) { fraction in
                progress.fraction = fraction * Self.downloadShare
                live.update(phase: .downloading, fraction: progress.fraction, remaining: nil)
                work.report(fraction)
            }
            try Task.checkCancellation()
            // Sin red, o cortada al salir sin tarea continua: al volver, otra vez
            if complete || UIApplication.shared.applicationState == .active { break }
            await waitUntilActive()
        }
        work.end(success: complete)
        progress.fraction = Self.downloadShare
        if UIApplication.shared.applicationState != .active {
            live.update(phase: .mapReady, fraction: progress.fraction, remaining: nil, force: true)
            VideoNotices.mapReady(title: job.title)
        }
        return complete
    }

    /// «1:05», «0:42».
    private static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Pausa al salir de la app

    /// Avisa a la Live Activity en cuanto la app va a salir (luego ya no puede).
    private func watchAppState() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // La descarga del mapa sigue fuera de la app: no es una pausa
                guard self.progress.stage != .downloading else { return }
                self.progress.isPaused = true
                let task = UIApplication.shared.beginBackgroundTask(withName: "Sarrio vídeo en pausa")
                // Cierra el tramo abierto antes de que iOS apague el codificador
                if let open = self.segment {
                    self.segment = nil
                    self.closedSegments.append(open)
                    let closeTask = UIApplication.shared.beginBackgroundTask(withName: "Sarrio cierra el tramo")
                    self.closingSegment = Task { @MainActor in
                        let ok = await open.finish()
                        UIApplication.shared.endBackgroundTask(closeTask)
                        return ok
                    }
                }
                self.live.update(phase: .paused, fraction: self.progress.fraction, remaining: nil, force: true) {
                    UIApplication.shared.endBackgroundTask(task)
                }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.progress.isPaused = false
                let phase: VideoExportAttributes.Phase = switch self.progress.stage {
                case .downloading: .downloading
                case .loading: .loading
                case .rendering, .joining: .rendering
                }
                self.live.update(phase: phase, fraction: self.progress.fraction, remaining: nil, force: true)
            }
        })
    }

    /// Espera a que la app vuelva a estar activa. True si ha tenido que esperar.
    @discardableResult
    private func waitUntilActive() async -> Bool {
        guard UIApplication.shared.applicationState != .active else { return false }
        progress.isPaused = true
        while UIApplication.shared.applicationState != .active {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        progress.isPaused = false
        return true
    }

    // MARK: Fotogramas

    private func apply(_ frame: ReplayFrame, dt: Double) {
        scene.setHikerAlpha(frame.showsHiker ? 1 : 0, animated: true)
        scene.setCamera(frame.camera)
        scene.drawTrail(to: frame.trail)
        scene.updateSky(fraction: frame.run / max(1, timeline.plan.length))
        scene.updateHiker(dt: dt)
        scene.stepFlags(dt: dt)
    }

    private func draw(overlay: OverlayLayers, into buffer: CVPixelBuffer, forcingUpdate: Bool) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return false }
        let rect = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        context.translateBy(x: 0, y: rect.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        context.setFillColor(UIColor.black.cgColor)
        context.fill(rect)
        // El mapa con las banderas, el montañero, el tiempo y la atribución de Mapbox, como en pantalla
        _ = mapView.drawHierarchy(in: rect, afterScreenUpdates: forcingUpdate)
        guard !Self.isBlank(context) else { return false }
        if let fixed = overlay.fixed { UIImage(cgImage: fixed).draw(in: rect) }
        drawProfile(fraction: overlay.fraction, in: context)
        if let counters = overlay.counters {
            // Arriba a la izquierda, como en la maqueta (16 pt del borde, 54 pt de arriba)
            let s = layoutScale
            UIImage(cgImage: counters).draw(in: CGRect(x: 16 * s, y: 54 * s, width: CGFloat(counters.width), height: CGFloat(counters.height)))
        }
        return true
    }

    private static func isBlank(_ context: CGContext) -> Bool {
        guard let data = context.data else { return true }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for i in 1...4 {
            for j in 1...4 {
                let offset = (context.height * j / 5) * context.bytesPerRow + (context.width * i / 5) * 4
                if bytes[offset] != 0 || bytes[offset + 1] != 0 || bytes[offset + 2] != 0 { return false }
            }
        }
        return true
    }

    /// Ancho de maqueta de las capas (sus tamaños siguen al ancho); se dibujan a los píxeles del vídeo.
    private static let layoutWidth: CGFloat = 390
    private var layoutScale: CGFloat { videoSize.width / Self.layoutWidth }
    private var layoutHeight: CGFloat { (Self.layoutWidth * videoSize.height / videoSize.width).rounded() }

    /// Lo de encima del mapa en este fotograma. La marca y el crédito no cambian (se pintan una vez);
    /// las cifras son una cajita que se rehace solo cuando cambia su texto; el perfil se dibuja directo.
    private func overlayImage(for frame: ReplayFrame) -> OverlayLayers {
        let fraction = min(1, max(0, frame.run / max(1, timeline.plan.length)))
        if staticLayer == nil {
            let renderer = ImageRenderer(content: ReplayVideoOverlay(plan: timeline.plan, fraction: 0, weatherMark: weatherMark, part: .fixed)
                .frame(width: Self.layoutWidth, height: layoutHeight)
                .environment(\.colorScheme, .dark))
            renderer.scale = layoutScale
            renderer.isOpaque = false
            staticLayer = renderer.cgImage
        }
        let text = ReplayVideoOverlay.counterText(plan: timeline.plan, fraction: fraction)
        if overlayCache?.key != text.key {
            let renderer = ImageRenderer(content: ReplayVideoOverlay(plan: timeline.plan, fraction: fraction, weatherMark: nil, part: .counters)
                .environment(\.colorScheme, .dark))
            renderer.scale = layoutScale
            renderer.isOpaque = false
            if let image = renderer.cgImage { overlayCache = (text.key, image) }
        }
        return OverlayLayers(fixed: staticLayer, counters: overlayCache?.image, fraction: fraction)
    }

    struct OverlayLayers {
        var fixed: CGImage?
        var counters: CGImage?
        var fraction: Double
    }

    /// El perfil de altitud (la línea entera en blanco, lo recorrido en acento y el punto), con Core
    /// Graphics: lo mismo que `ElevationProfileView` sobre el mapa, sin pasar por SwiftUI cada fotograma.
    private func drawProfile(fraction: Double, in context: CGContext) {
        guard timeline.plan.elevations.contains(where: { $0 != nil }) else { return }
        let values = profileValues
        guard let lo = values.min(), let hi = values.max(), hi > lo else { return }
        let s = layoutScale
        // Como en la maqueta: 64 pt de alto, sobre el crédito (14 + 6) y el margen de abajo (26)
        let rect = CGRect(x: 16 * s, y: (layoutHeight - 46 - 64) * s, width: (Self.layoutWidth - 32) * s, height: 64 * s)
        let samples = ElevationProfileView.samples
        func point(_ i: Int) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * CGFloat(i) / CGFloat(samples),
                    y: rect.maxY - 4 * s - (rect.height - 10 * s) * CGFloat((values[i] - lo) / (hi - lo)))
        }
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1 * s), blur: 3 * s, color: UIColor.black.withAlphaComponent(0.55).cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let full = CGMutablePath()
        full.move(to: point(0))
        for i in 1...samples { full.addLine(to: point(i)) }
        context.addPath(full)
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(3 * 0.75 * s)
        context.strokePath()

        let done = max(1, Int((Double(samples) * fraction).rounded()))
        let walked = CGMutablePath()
        walked.move(to: point(0))
        for i in 1...done { walked.addLine(to: point(i)) }
        context.addPath(walked)
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(3 * s)
        context.strokePath()

        let m = point(done)
        let dot = CGRect(x: m.x - 4.5 * s, y: m.y - 4.5 * s, width: 9 * s, height: 9 * s)
        context.setFillColor(UIColor.white.cgColor)
        context.fillEllipse(in: dot)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(2 * s)
        context.strokeEllipse(in: dot)
        context.restoreGState()
    }

    private lazy var profileValues: [Double] = ElevationProfileView.values(timeline.plan)
    private let accent = UIColor(named: "AccentColor") ?? .systemOrange

    /// La marca oficial de Apple Weather (obligatoria si el vídeo muestra su tiempo), versión clara.
    private static func loadWeatherMark() async -> UIImage? {
        guard let attribution = try? await WeatherService.shared.attribution,
              let (data, _) = try? await URLSession.shared.data(from: attribution.combinedMarkDarkURL) else { return nil }
        return UIImage(data: data)
    }
}

/// Lo que va encima del mapa en el vídeo: cifras, perfil, marca de Sarrio y crédito del tiempo.
private struct ReplayVideoOverlay: View {
    enum Part { case fixed, counters }
    let plan: ReplayPlan
    let fraction: Double
    let weatherMark: UIImage?
    var part: Part = .fixed

    /// El texto de las cifras: si no cambia, la cajita no se vuelve a pintar.
    static func counterText(plan: ReplayPlan, fraction: Double) -> (km: String, ele: String?, gain: String?, key: String) {
        let distance = plan.length * fraction
        let km = (distance / 1000).formatted(.number.precision(.fractionLength(1)))
        let ele = plan.elevation(at: distance).map { $0.groupedInteger }
        let gain = ele == nil ? nil : "+" + plan.elevationGain(upTo: distance).groupedInteger
        return (km, ele, gain, "\(km)|\(ele ?? "")|\(gain ?? "")")
    }

    var body: some View {
        switch part {
        case .counters: counters
        case .fixed: fixed
        }
    }

    private var counters: some View {
        let text = Self.counterText(plan: plan, fraction: fraction)
        return HStack(spacing: 14) {
            counter(text.km, "km")
            if let ele = text.ele, let gain = text.gain {
                counter(ele, "m")
                counter(gain, "m")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
        .fixedSize()
    }

    private var fixed: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Spacer()
                SarrioWatermark(height: 38)
            }
            Spacer()
            HStack {
                if let weatherMark {
                    Image(uiImage: weatherMark).resizable().scaledToFit().frame(height: 11).opacity(0.85)
                }
                Spacer()
            }
            .frame(height: 14)
            .padding(.top, 6)
            // Encima de la atribución de Mapbox (que queda abajo, en el mapa)
            .padding(.bottom, 26)
        }
        .padding(.horizontal, 16)
        .padding(.top, 54)
    }

    private func counter(_ value: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.sarrio(19, .semibold).monospacedDigit()).foregroundStyle(.white)
            Text(unit).font(.sarrio(12, .medium)).foregroundStyle(.white.opacity(0.7))
        }
    }
}

// MARK: - Live Activity

/// La Live Activity del vídeo: progreso en la pantalla de bloqueo y la isla dinámica. Se guarda solo
/// su identificador (la Activity no se puede pasar entre hilos) y se busca al actualizarla.
@MainActor
final class VideoExportLive {
    private typealias LiveActivity = ActivityKit.Activity<VideoExportAttributes>
    private var activityID: String?
    private var lastSent: (phase: VideoExportAttributes.Phase, fraction: Double, at: Date)?

    func start(title: String, phase: VideoExportAttributes.Phase = .loading) {
        guard activityID == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = VideoExportAttributes.ContentState(phase: phase, fraction: 0, remaining: nil)
        activityID = (try? LiveActivity.request(attributes: VideoExportAttributes(title: title), content: .init(state: state, staleDate: nil)))?.id
        lastSent = (phase, 0, .now)
    }

    /// Como mucho una vez por segundo (o al cambiar de fase).
    func update(phase: VideoExportAttributes.Phase, fraction: Double, remaining: Double?, force: Bool = false,
                done: (@MainActor @Sendable () -> Void)? = nil) {
        guard let id = activityID else { done?(); return }
        if !force, let lastSent, lastSent.phase == phase,
           Date.now.timeIntervalSince(lastSent.at) < 1 || abs(fraction - lastSent.fraction) < 0.005 {
            done?()
            return
        }
        lastSent = (phase, fraction, .now)
        let state = VideoExportAttributes.ContentState(phase: phase, fraction: fraction, remaining: remaining)
        Task.detached {
            if let activity = LiveActivity.activities.first(where: { $0.id == id }) {
                await activity.update(.init(state: state, staleDate: nil))
            }
            await done?()
        }
    }

    /// nil: se quita al momento (cancelado).
    func end(phase: VideoExportAttributes.Phase?) {
        guard let id = activityID else { return }
        activityID = nil
        let state = VideoExportAttributes.ContentState(phase: phase ?? .failed, fraction: phase == .done ? 1 : lastSent?.fraction ?? 0, remaining: nil)
        let policy: ActivityUIDismissalPolicy = phase == nil ? .immediate : .after(.now.addingTimeInterval(10 * 60))
        Task.detached {
            guard let activity = LiveActivity.activities.first(where: { $0.id == id }) else { return }
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: policy)
        }
    }
}

// MARK: - Pantalla del vídeo

/// La pantalla del vídeo en curso (del `VideoExportCenter`): el mapa dibujándose en directo y el
/// progreso; se puede minimizar y seguir usando Sarrio. Al acabar, el vídeo con «Guardar en Fotos» y
/// «Compartir».
struct ReplayVideoScreen: View {
    @Environment(VideoExportCenter.self) private var center
    @State private var saving = false
    @State private var saveError: String?

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            HStack(spacing: Theme.Spacing.m) {
                if center.isWorking {
                    Button { center.minimize() } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Minimizar y seguir usando Sarrio")
                }
                Text(center.url == nil ? "Creando tu vídeo" : "Tu vídeo")
                    .font(.sarrio(22, .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                Button(center.isWorking ? "Cancelar" : "Hecho") { center.close() }
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
            }
            if let url = center.url {
                LoopingVideo(url: url)
                    .aspectRatio(aspect, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                    .elevation(.high)
                    .frame(maxHeight: .infinity)
                if let timings = center.renderer?.progress.timings {
                    Text(timings)
                        .font(.sarrio(12, .medium).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                doneActions(url)
            } else if let errorMessage = center.errorMessage {
                Spacer()
                EmptyStateView(icon: "exclamationmark.triangle", title: "No se pudo crear el vídeo", message: errorMessage)
                Spacer()
            } else if let renderer = center.renderer {
                // El mapa del vídeo dibujándose, en pequeño: así se ve cómo avanza
                ReplayVideoMapHost(renderer: renderer)
                    .aspectRatio(renderer.mapSize.width / max(1, renderer.mapSize.height), contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                    .elevation(.high)
                    .frame(maxHeight: .infinity)
                ReplayVideoProgressPanel(progress: renderer.progress)
            }
        }
        .padding(Theme.Spacing.m)
        .background(Theme.Colors.page.ignoresSafeArea())
        .alert("No se pudo guardar", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    private var aspect: CGFloat {
        guard let job = center.job else { return 9 / 19.5 }
        return job.screenSize.width / max(1, job.screenSize.height)
    }

    private func doneActions(_ url: URL) -> some View {
        VStack(spacing: Theme.Spacing.s) {
            Button {
                Task {
                    saving = true
                    defer { saving = false }
                    guard await VideoLibrary.requestAccess() else {
                        saveError = "Sarrio no tiene permiso para guardar en Fotos. Actívalo en Ajustes."
                        return
                    }
                    center.saved = await VideoLibrary.save(url)
                    if center.saved { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                }
            } label: {
                Label(center.saved ? "Guardado en Fotos" : "Guardar en Fotos", systemImage: center.saved ? "checkmark" : "square.and.arrow.down")
            }
            .buttonStyle(.primary)
            .disabled(center.saved || saving)
            ShareLink(item: url) {
                Label("Compartir", systemImage: "square.and.arrow.up")
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        }
    }
}

/// Porcentaje grande, barra fina, qué está pasando y qué se puede hacer mientras.
private struct ReplayVideoProgressPanel: View {
    let progress: ReplayVideoProgress

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Int((progress.fraction * 100).rounded(.down)))")
                    .font(.sarrio(44, .bold).monospacedDigit())
                    .foregroundStyle(progress.isPaused ? Theme.Colors.textSecondary : Theme.Colors.accent)
                    .contentTransition(.numericText(value: progress.fraction))
                    .animation(Theme.Motion.spring, value: Int(progress.fraction * 100))
                Text("%").font(.sarrio(20, .semibold)).foregroundStyle(Theme.Colors.textSecondary)
                Spacer()
                Text(status)
                    .font(.sarrio(14, .medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.Colors.separator)
                    Rectangle()
                        .fill(progress.isPaused ? Theme.Colors.textSecondary : Theme.Colors.accent)
                        .frame(width: geo.size.width * min(1, max(0, progress.fraction)))
                        .animation(.easeOut(duration: 0.3), value: progress.fraction)
                }
            }
            .frame(height: 4)
            Text(hint)
                .font(.sarrio(13))
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var status: String {
        if progress.isPaused { return "En pausa" }
        switch progress.stage {
        case .downloading: return "Descargando el mapa…"
        case .loading: return "Cargando el mapa…"
        case .joining: return "Terminando…"
        case .rendering:
            if let remaining = progress.remaining, remaining > 0 {
                return remaining < 60 ? "Quedan \(Int(remaining.rounded())) s" : "Quedan \(Int((remaining / 60).rounded(.up))) min"
            }
            return "Preparando…"
        }
    }

    /// Lo que se puede hacer en cada fase: mientras se descarga, salir o bloquear; mientras se dibuja,
    /// minimizar y seguir en Sarrio (fuera de la app, se pausa: iOS no deja dibujar mapas en segundo plano).
    private var hint: String {
        if progress.stage == .downloading {
            if #available(iOS 26.0, *) {
                return "Descargando el mapa de la ruta. Puedes salir de Sarrio o bloquear el móvil: la descarga sigue y te avisamos cuando esté listo. El vídeo se dibuja después, con Sarrio abierto."
            }
            return "Descargando el mapa de la ruta. Si sales de Sarrio sigue unos segundos y, si no le da tiempo, continúa al volver. El vídeo se dibuja después, con Sarrio abierto."
        }
        return "Puedes minimizar esta pantalla (⌄) y seguir usando Sarrio mientras se crea. Si sales de la app se pausa y sigue al volver: iOS no deja dibujar el mapa 3D en segundo plano."
    }
}

/// El vídeo terminado, en bucle y sin sonido.
private struct LoopingVideo: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        let item = AVPlayerItem(url: url)
        let player = AVQueuePlayer()
        player.isMuted = true
        context.coordinator.looper = AVPlayerLooper(player: player, templateItem: item)
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        player.play()
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var looper: AVPlayerLooper? }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// MARK: - El mapa del vídeo en pantalla

/// Muestra el mapa del vídeo reducido, mientras se dibuja a su propio tamaño (los píxeles del vídeo):
/// el mapa solo se dibuja cuando está en pantalla.
struct ReplayVideoMapHost: UIViewRepresentable {
    let renderer: ReplayVideoRenderer

    func makeUIView(context: Context) -> ReplayVideoMapContainer {
        ReplayVideoMapContainer(mapView: renderer.mapView, mapSize: renderer.mapSize)
    }

    func updateUIView(_ uiView: ReplayVideoMapContainer, context: Context) {}
}

final class ReplayVideoMapContainer: UIView {
    private let scaler = UIView()
    private let mapView: MapView
    private let mapSize: CGSize

    init(mapView: MapView, mapSize: CGSize) {
        self.mapView = mapView
        self.mapSize = mapSize
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        scaler.bounds = CGRect(origin: .zero, size: mapSize)
        addSubview(scaler)
        mapView.frame = CGRect(origin: .zero, size: mapSize)
        scaler.addSubview(mapView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard mapSize.width > 0, mapSize.height > 0 else { return }
        let scale = min(bounds.width / mapSize.width, bounds.height / mapSize.height)
        scaler.bounds = CGRect(origin: .zero, size: mapSize)
        scaler.center = CGPoint(x: bounds.midX, y: bounds.midY)
        scaler.transform = scale > 0 ? CGAffineTransform(scaleX: scale, y: scale) : .identity
        mapView.frame = CGRect(origin: .zero, size: mapSize)
    }
}

// MARK: - Fotos

/// Guardar vídeos en Fotos (solo añadir: Sarrio no ve la fototeca).
enum VideoLibrary {
    static func requestAccess() async -> Bool {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited: return true
        case .notDetermined:
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            return status == .authorized || status == .limited
        default: return false
        }
    }

    static func save(_ url: URL) async -> Bool {
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
            return true
        } catch {
            return false
        }
    }
}


// MARK: - Tramos del vídeo

/// Un tramo del vídeo: su archivo y su codificador. Se cierra al salir de la app (iOS apaga el
/// codificador en segundo plano) y al final los tramos se unen sin recodificar.
@MainActor
final class VideoSegment {
    let url: URL
    let firstIndex: Int
    /// El director al empezar el tramo: si el tramo se pierde, se rehace desde aquí
    let directorAtStart: ReplayDirector
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var count = 0
    var errorText: String? { writer.error?.localizedDescription }

    init(size: CGSize, firstIndex: Int, director: ReplayDirector) throws {
        self.firstIndex = firstIndex
        directorAtStart = director
        url = FileManager.default.temporaryDirectory.appendingPathComponent("sarrio-part-\(UUID().uuidString).mp4")
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let fps = Int(ReplayVideoRenderer.framesPerSecond)
        let pixels = size.width * size.height
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(min(40_000_000, max(10_000_000, pixels * 7))),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ])
        guard writer.canAdd(input) else { throw ReplayVideoRenderer.RenderError.writer("formato") }
        writer.add(input)
        guard writer.startWriting() else { throw ReplayVideoRenderer.RenderError.writer(writer.error?.localizedDescription ?? "inicio") }
        writer.startSession(atSourceTime: .zero)
    }

    /// Un búfer libre para el siguiente fotograma; nil si el codificador ya no escribe.
    func makeBuffer() async throws -> CVPixelBuffer? {
        var waits = 0
        while !input.isReadyForMoreMediaData {
            waits += 1
            guard waits < 1000, writer.status == .writing else { return nil }
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        guard writer.status == .writing, let pool = adaptor.pixelBufferPool else { return nil }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        return created
    }

    /// Añade el fotograma `index` del vídeo (en el tramo, desde su principio).
    func append(_ buffer: CVPixelBuffer, at index: Int) -> Bool {
        guard writer.status == .writing else { return false }
        let ok = adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index - firstIndex), timescale: ReplayVideoRenderer.framesPerSecond))
        if ok { count += 1 }
        return ok
    }

    /// Cierra el archivo con la duración exacta de sus fotogramas. True si quedó bien (o vacío).
    func finish() async -> Bool {
        guard writer.status == .writing else { return writer.status == .completed }
        if count == 0 {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return true
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: ReplayVideoRenderer.framesPerSecond))
        let writer = self.writer
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        return writer.status == .completed
    }

    var isEmpty: Bool { count == 0 }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }

    /// Une los tramos en un solo archivo sin recodificar (copia directa del vídeo).
    static func join(_ segments: [VideoSegment]) async throws -> URL {
        let parts = segments.filter { !$0.isEmpty }
        guard parts.count > 1 else {
            guard let only = parts.first else { throw ReplayVideoRenderer.RenderError.writer("sin fotogramas") }
            return only.url
        }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ReplayVideoRenderer.RenderError.writer("unión")
        }
        var cursor = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part.url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("sarrio-\(UUID().uuidString).mp4")
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw ReplayVideoRenderer.RenderError.writer("unión")
        }
        export.outputURL = out
        export.outputFileType = .mp4
        nonisolated(unsafe) let session = export
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        guard session.status == .completed else {
            throw ReplayVideoRenderer.RenderError.writer(session.error?.localizedDescription ?? "unión")
        }
        for part in parts { try? FileManager.default.removeItem(at: part.url) }
        return out
    }
}
