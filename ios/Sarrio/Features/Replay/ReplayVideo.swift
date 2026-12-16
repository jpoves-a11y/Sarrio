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
    /// `ready` y `recording`: la grabación en directo (lista para grabar y grabando).
    enum Stage { case downloading, loading, rendering, joining, ready, recording }
    /// 0…1 del trabajo entero (descargar el mapa, cargarlo y luego los fotogramas)
    var fraction: Double = 0
    var stage: Stage = .downloading
    var isLoadingMap: Bool { stage == .downloading || stage == .loading }
    /// La app ha salido: el mapa no se dibuja en segundo plano, se sigue al volver
    var isPaused = false
    /// Segundos que faltan, en cuanto hay unos cuantos fotogramas hechos
    var remaining: Double?
    /// Cuánto ha tardado cada parte (al terminar; se ve manteniendo pulsado el vídeo)
    var timings: String?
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
        /// Los picos de alrededor, con nombre
        var surroundings: [Peak] = []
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

    static let framesPerSecond: Int32 = VideoEncoding.framesPerSecond
    /// Segundos tras la llegada: el principio del giro lento
    static let tail: Double = 2
    /// Full HD: como mucho 1080 px de ancho (lo que usan Instagram y TikTok; recomprimen lo que pase)
    static let maxWidth: CGFloat = 1_080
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
    /// El fotograma en que se rehicieron las cifras por última vez
    private var countersIndex = -100
    private var staticLayer: CGImage?
    private var staticBands: [(image: CGImage, rect: CGRect)] = []
    /// El tramo que se está escribiendo, los que se han cerrado al salir y su cierre en curso.
    private var segment: VideoSegment?
    private var closedSegments: [VideoSegment] = []
    private var closingSegment: Task<Bool, Never>?
    private var finishedOK = false
    private var weatherMark: UIImage?
    private var observers: [NSObjectProtocol] = []

    init(job: Job) {
        self.job = job
        // Los tiempos del vídeo: los mismos que el vuelo de la app
        let timeline = ReplayTimeline.video(plan: job.plan)
        self.timeline = timeline
        let scene = ReplayScene(timeline: timeline, color: UIColor(named: "AccentColor") ?? .systemOrange, summits: job.summits)
        scene.start = job.start
        scene.end = job.end
        scene.videoClock = true
        self.scene = scene
        director = ReplayDirector(timeline: timeline)
        // Full HD con la proporción de la pantalla, en píxeles pares (como pide el codificador). El mapa
        // se dibuja justo a esos píxeles (menos que los de la pantalla): menos que dibujar y copiar
        let (pixels, scale) = VideoEncoding.size(screen: job.screenSize, scale: job.screenScale, maxWidth: Self.maxWidth)
        videoSize = pixels
        mapSize = CGSize(width: videoSize.width / scale, height: videoSize.height / scale)
        mapView = ReplayScene.makeMapView(frame: CGRect(origin: .zero, size: mapSize), pixelRatio: scale)
        let rate = max(60, UIScreen.main.maximumFramesPerSecond)
        clock = FrameClock(rate: rate)
        mapView.isUserInteractionEnabled = false
        mapView.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: Float(rate), preferred: Float(rate))
        // Lo que vuelve a verse (al alejarse al final) no se recarga
        mapView.mapboxMap.setTileCacheBudget(size: .tiles(640))
        loadState.attach(to: mapView)
        scene.setWeather(job.weather)
        scene.setSurroundings(job.surroundings)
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
        /// Fotogramas seguidos que agotaron la espera (teselas que no llegan, con o sin error)
        var slow = 0
        var stats = FrameStats()
        /// La barra de progreso se mueve como mucho 10 veces por segundo (no en cada fotograma)
        var shownAt: CFTimeInterval = 0
        func show(_ index: Int) {
            let now = CACurrentMediaTime()
            guard now - shownAt >= 0.1 || index + 1 >= frames else { return }
            shownAt = now
            progress.fraction = Self.loadingShare + (1 - Self.loadingShare) * Double(index + 1) / Double(frames)
            live.update(phase: .rendering, fraction: progress.fraction, remaining: progress.remaining)
        }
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

            // Repetir el anterior también espera al codificador: seguidos sin esperar llenarían su cola y
            // AVFoundation cerraría la app
            if let previous, let current = segment, previous.segment === current, previous.camera == frame.camera,
               frame.run == 0, !frame.showsHiker, !job.weather.hasWeather,
               UIApplication.shared.applicationState == .active, try await current.append(previous.buffer, at: index) {
                stats.repeated += 1
                show(index)
                index += 1
                continue
            }
            let overlay = autoreleasepool { overlayImage(for: frame, index: index) }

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
                // esté ya en pantalla): ni atrasado ni repetido. Hasta 3 s (el primero, 5); si dos seguidos
                // agotan la espera (teselas que no llegan), los siguientes esperan poco hasta que vuelvan a
                // completarse: mejor un trozo algo borroso que fotogramas de segundos
                let wait = index == 0 ? 5 : (failing >= 5 ? 0.15 : (slow >= 2 ? 0.4 : 3))
                let waitStart = CACurrentMediaTime()
                let settled = await loadState.settleFresh(clock: clock, maxSeconds: wait)
                stats.waiting += CACurrentMediaTime() - waitStart
                failing = !settled && loadState.errors > errorsBefore ? failing + 1 : 0
                slow = settled ? max(0, slow - 1) : min(10, slow + 1)
                if !settled { stats.unsettled += 1 }
                try Task.checkCancellation()
                guard UIApplication.shared.applicationState == .active, let current = segment else { continue }

                guard let created = try await current.makeBuffer() else {
                    // Se cerró al salir de la app mientras esperaba al codificador: este fotograma, al volver
                    if segment !== current { continue }
                    rollback = true
                    break capture
                }
                let captureStart = CACurrentMediaTime()
                var drew = autoreleasepool { draw(overlay: overlay, into: created, forcingUpdate: !settled) }
                stats.capturing += CACurrentMediaTime() - captureStart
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
                // Al vídeo en cuanto el codificador lo admite (si mientras tanto se sale de la app y se
                // cierra el tramo, este fotograma otra vez al volver)
                if try await current.append(created, at: index) {
                    buffer = created
                    break
                }
                if segment !== current { continue }
                rollback = true
                break capture
            }

            if !rollback, let buffer, let current = segment {
                previous = (buffer, frame.camera, current)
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

            stats.drawn += 1
            timedFrames += 1
            if timedFrames == 1 {
                started = CACurrentMediaTime()
            } else if timedFrames >= 15 {
                let perFrame = (CACurrentMediaTime() - started) / Double(timedFrames - 1)
                progress.remaining = perFrame * Double(frames - index - 1)
            }
            show(index)
            index += 1
            if frame.isOver { break }
        }
        let rendered = CACurrentMediaTime()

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

        // Dónde se ha ido el tiempo (en el registro y, manteniendo pulsado el vídeo, a la vista)
        let end = CACurrentMediaTime()
        let drawn = max(1, stats.drawn)
        let perFrame = (rendered - preloaded) / Double(drawn) * 1000
        let text = String(format: "Descarga %.0f s · Preparación %.0f s · Fotogramas %.0f s (%ld a %.0f ms: %.0f esperando al mapa, %.0f copiándolo; %ld repetidos, %ld sin completar) · Unión %.0f s · %.0f×%.0f px",
                          downloaded - started0, preloaded - downloaded, rendered - preloaded, stats.drawn, perFrame,
                          stats.waiting / Double(drawn) * 1000, stats.capturing / Double(drawn) * 1000, stats.repeated, stats.unsettled,
                          end - rendered, videoSize.width, videoSize.height)
        progress.timings = text
        Self.log.info("Vídeo: \(text, privacy: .public); mapa completo: \(mapComplete)")
        return url
    }

    /// Para medir dónde se va el tiempo de los fotogramas.
    private struct FrameStats {
        /// Fotogramas dibujados (los repetidos de la vista fija, aparte)
        var drawn = 0
        var repeated = 0
        /// Segundos esperando a que Mapbox dibuje y copiando el mapa y las capas
        var waiting = 0.0
        var capturing = 0.0
        /// Fotogramas que agotaron la espera
        var unsettled = 0
    }

    // MARK: Descarga del mapa

    /// Descarga el mapa de la ruta (ver `RouteMapDownload`).
    private func downloadMap() async throws -> Bool {
        let points = timeline.plan.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        return try await RouteMapDownload.run(job: job, points: points, progress: progress, live: live, share: Self.downloadShare)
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
                case .loading, .ready: .loading
                case .rendering, .joining, .recording: .rendering
                }
                self.live.update(phase: phase, fraction: self.progress.fraction, remaining: nil, force: true)
            }
        })
    }

    /// Espera a que la app vuelva a estar activa. True si ha tenido que esperar.
    @discardableResult
    private func waitUntilActive() async -> Bool {
        await RouteMapDownload.waitUntilActive(progress)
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
        // La capa fija, solo sus franjas con algo (no una imagen transparente de pantalla completa)
        if let fixed = overlay.fixed {
            let sx = rect.width / CGFloat(fixed.width), sy = rect.height / CGFloat(fixed.height)
            for band in staticBands {
                UIImage(cgImage: band.image).draw(in: CGRect(x: band.rect.minX * sx, y: band.rect.minY * sy,
                                                             width: band.rect.width * sx, height: band.rect.height * sy))
            }
        }
        if let counters = overlay.counters {
            // Centradas, bajo la marca (la imagen lleva un margen para la sombra)
            let s = layoutScale
            let size = CGSize(width: CGFloat(counters.width), height: CGFloat(counters.height))
            UIImage(cgImage: counters).draw(in: CGRect(x: ((rect.width - size.width) / 2).rounded(),
                                                       y: ((ReplayVideoOverlay.statsTop - ReplayVideoOverlay.statsMargin) * s).rounded(),
                                                       width: size.width, height: size.height))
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

    /// Lo de encima del mapa en este fotograma. La marca, la sombra de arriba y el crédito no cambian
    /// (se pintan una vez, y luego solo sus franjas con algo); las cifras se rehacen cuando cambia su
    /// texto, como mucho cada 3 fotogramas (10 veces por segundo de vídeo: no se nota, y es lo más caro
    /// de cada fotograma), y al llegar, con su valor exacto.
    private func overlayImage(for frame: ReplayFrame, index: Int) -> OverlayLayers {
        let fraction = min(1, max(0, frame.run / max(1, timeline.plan.length)))
        if staticLayer == nil {
            let renderer = ImageRenderer(content: ReplayVideoOverlay(plan: timeline.plan, fraction: 0, weatherMark: weatherMark, part: .fixed)
                .frame(width: Self.layoutWidth, height: layoutHeight)
                .environment(\.colorScheme, .dark))
            renderer.scale = layoutScale
            renderer.isOpaque = false
            staticLayer = renderer.cgImage
            staticBands = staticLayer.map(Self.bands) ?? []
        }
        let text = ReplayStatsRow.values(plan: timeline.plan, fraction: fraction)
        let due = overlayCache == nil || fraction >= 1 || index - countersIndex >= 3
        if overlayCache?.key != text.key, due {
            countersIndex = index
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

    /// Las franjas de una imagen con algo pintado (lo transparente no se mezcla en cada fotograma).
    private static func bands(of image: CGImage) -> [(image: CGImage, rect: CGRect)] {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return [(image, CGRect(x: 0, y: 0, width: width, height: height))] }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        // Filas con algo (de arriba abajo: la memoria del contexto va de arriba abajo)
        var rows = [Bool](repeating: false, count: height)
        for y in 0..<height {
            let row = bytes + y * context.bytesPerRow
            var x = 0
            while x < width {
                if row[x * 4 + 3] > 2 {
                    rows[y] = true
                    break
                }
                x += 2
            }
        }
        var result: [(image: CGImage, rect: CGRect)] = []
        var y = 0
        while y < height {
            guard rows[y] else { y += 1; continue }
            var end = y
            // Une los huecos pequeños
            var gap = 0
            var k = y
            while k < height, gap < 24 {
                if rows[k] { end = k; gap = 0 } else { gap += 1 }
                k += 1
            }
            let top = max(0, y - 2), bottom = min(height, end + 3)
            let rect = CGRect(x: 0, y: top, width: width, height: bottom - top)
            if let crop = image.cropping(to: rect) { result.append((crop, rect)) }
            y = bottom
        }
        return result
    }

    /// La marca oficial de Apple Weather (obligatoria si el vídeo muestra su tiempo), versión clara.
    static func loadWeatherMark() async -> UIImage? {
        guard let attribution = try? await WeatherService.shared.attribution,
              let (data, _) = try? await URLSession.shared.data(from: attribution.combinedMarkDarkURL) else { return nil }
        return UIImage(data: data)
    }
}

// MARK: - Descarga del mapa del vídeo

/// El mapa de la ruta para el vídeo (satélite y relieve a disco), en paralelo. Con la app fuera sigue
/// (iOS 26+: tarea continua; antes, el rato extra que da iOS); si se corta, se reintenta al volver (lo
/// ya descargado se queda). Si termina estando fuera, avisa: el resto necesita la app abierta.
@MainActor
enum RouteMapDownload {
    /// True si el mapa quedó entero. `share`: la parte de la barra de progreso que es la descarga.
    static func run(job: ReplayVideoRenderer.Job, points: [CLLocationCoordinate2D], progress: ReplayVideoProgress,
                    live: VideoExportLive, share: Double) async throws -> Bool {
        let work = BackgroundWork.begin(title: "Vídeo de \(job.title)", subtitle: "Descargando el mapa")
        var complete = false
        for _ in 0..<3 {
            complete = await MapPrefetcher.shared.prefetchRoute(activityId: job.activityId, points: points) { fraction in
                progress.fraction = fraction * share
                live.update(phase: .downloading, fraction: progress.fraction, remaining: nil)
                work.report(fraction)
            }
            try Task.checkCancellation()
            // Sin red, o cortada al salir sin tarea continua: al volver, otra vez
            if complete || UIApplication.shared.applicationState == .active { break }
            await waitUntilActive(progress)
        }
        work.end(success: complete)
        progress.fraction = share
        if UIApplication.shared.applicationState != .active {
            live.update(phase: .mapReady, fraction: progress.fraction, remaining: nil, force: true)
            VideoNotices.mapReady(title: job.title)
        }
        return complete
    }

    /// Espera a que la app vuelva a estar activa. True si ha tenido que esperar.
    @discardableResult
    static func waitUntilActive(_ progress: ReplayVideoProgress) async -> Bool {
        guard UIApplication.shared.applicationState != .active else { return false }
        progress.isPaused = true
        while UIApplication.shared.applicationState != .active {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        progress.isPaused = false
        return true
    }
}

/// Lo que va encima del mapa en el vídeo, limpio: la marca de Sarrio y las cifras grandes centradas
/// arriba (como en el vuelo), una sombra muy suave detrás y el crédito del tiempo (obligatorio).
/// Se pinta a imágenes (fotograma a fotograma) o en directo sobre el mapa (`LiveVideoOverlay`).
struct ReplayVideoOverlay: View {
    enum Part { case fixed, counters }
    let plan: ReplayPlan
    let fraction: Double
    let weatherMark: UIImage?
    var part: Part = .fixed

    /// Medidas de la maqueta (390 pt de ancho): la marca a 54 pt de arriba (bajo la isla) y las
    /// cifras debajo; la imagen de las cifras lleva `statsMargin` alrededor para su sombra.
    static let markTop: CGFloat = 54
    static let statsTop: CGFloat = markTop + 36 + 8
    static let statsMargin: CGFloat = 14

    var body: some View {
        switch part {
        case .counters:
            ReplayStatsRow(plan: plan, fraction: fraction)
                .padding(Self.statsMargin)
                .fixedSize()
        case .fixed:
            fixed
        }
    }

    private var fixed: some View {
        VStack(spacing: 0) {
            SarrioWatermark(height: 34)
                .frame(height: 36)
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
        .padding(.top, Self.markTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.38), .black.opacity(0.12), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 260)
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
    /// Manteniendo pulsado el vídeo: cuánto ha tardado cada parte (para afinar)
    @State private var showTimings = false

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
                    .onLongPressGesture { withAnimation(Theme.Motion.spring) { showTimings.toggle() } }
                if showTimings {
                    Text(center.progress?.timings ?? "Ya estaba hecho: al momento")
                        .font(.sarrio(12, .medium).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                doneActions(url)
            } else if let errorMessage = center.errorMessage {
                Spacer()
                EmptyStateView(icon: "exclamationmark.triangle", title: "No se pudo crear el vídeo", message: errorMessage)
                Spacer()
            } else if let interruption = center.interruption {
                // La grabación en directo se paró o se cortó: el vuelo sigue cargado, se repite enseguida
                Spacer()
                EmptyStateView(icon: "record.circle", title: "Sin grabar", message: "\(interruption) El vuelo ya está cargado: se vuelve a grabar al momento.")
                Spacer()
                Button { center.retryRecording() } label: {
                    Label("Volver a grabar", systemImage: "record.circle")
                }
                .buttonStyle(.primary)
            } else if let renderer = center.renderer {
                // El mapa del vídeo dibujándose, en pequeño: así se ve cómo avanza
                ReplayVideoMapHost(renderer: renderer)
                    .aspectRatio(renderer.mapSize.width / max(1, renderer.mapSize.height), contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                    .elevation(.high)
                    .frame(maxHeight: .infinity)
                if let notice = center.notice {
                    Text(notice)
                        .font(.sarrio(13, .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ReplayVideoProgressPanel(progress: renderer.progress)
            } else if let recorder = center.recorder {
                // En directo: el vuelo se carga sin verse y luego se graba a pantalla completa
                LivePreparationCard(progress: recorder.progress)
                    .aspectRatio(aspect, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                    .elevation(.high)
                    .frame(maxHeight: .infinity)
                ReplayVideoProgressPanel(progress: recorder.progress, live: true)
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

/// Mientras se prepara la grabación en directo: el vuelo se carga sin verse (se grabará a pantalla
/// completa), así que aquí solo su aro y qué falta.
private struct LivePreparationCard: View {
    let progress: ReplayVideoProgress

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.16), Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: Theme.Spacing.m) {
                if progress.stage == .ready {
                    Image(systemName: "record.circle")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(Theme.Colors.accent)
                } else {
                    ProgressRing(fraction: progress.fraction)
                        .frame(width: 46, height: 46)
                }
                Text(progress.stage == .ready ? "Listo para grabar el vuelo" : "Preparando el vuelo…")
                    .font(.sarrio(15, .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
            }
            .padding(Theme.Spacing.l)
        }
    }
}

/// Porcentaje grande, barra fina, qué está pasando y qué se puede hacer mientras.
private struct ReplayVideoProgressPanel: View {
    let progress: ReplayVideoProgress
    /// En directo (se graba mientras se ve) o fotograma a fotograma
    var live = false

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
        case .loading: return live ? "Cargando el vuelo…" : "Cargando el mapa…"
        case .joining: return "Terminando…"
        case .ready: return "Listo para grabar"
        case .recording: return "Grabando…"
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
        let after = live ? "Después se graba el vuelo en directo, con Sarrio abierto: lo que dura el vuelo, menos de un minuto." : "El vídeo se dibuja después, con Sarrio abierto."
        if progress.stage == .downloading {
            if #available(iOS 26.0, *) {
                return "Descargando el mapa de la ruta. Puedes salir de Sarrio o bloquear el móvil: la descarga sigue y te avisamos cuando esté listo. \(after)"
            }
            return "Descargando el mapa de la ruta. Si sales de Sarrio sigue unos segundos y, si no le da tiempo, continúa al volver. \(after)"
        }
        if live {
            if progress.stage == .ready {
                return "iOS te pedirá permiso para grabar la pantalla: el vuelo se graba en directo mientras lo ves, en lo que dura (menos de un minuto). Toca la pantalla para pararlo."
            }
            return "Cargando el mapa de todo el vuelo para grabarlo sin esperas. Puedes minimizar esta pantalla (⌄) y seguir usando Sarrio: te avisamos para grabar."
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


// MARK: - Codificador

/// Cómo se codifica el vídeo (fotograma a fotograma y en directo): H.264 a 30 fps, color BT.709.
enum VideoEncoding {
    static let framesPerSecond: Int32 = 30

    static func settings(size: CGSize) -> [String: Any] {
        let fps = Int(framesPerSecond)
        let pixels = size.width * size.height
        return [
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
    }

    /// Full HD con la proporción de la pantalla, en píxeles pares (como pide el codificador).
    static func size(screen: CGSize, scale screenScale: CGFloat, maxWidth: CGFloat = 1_080) -> (pixels: CGSize, scale: CGFloat) {
        let scale = min(max(1, screenScale), maxWidth / max(1, screen.width))
        let width = (screen.width * scale / 2).rounded(.down) * 2
        let height = (screen.height * scale / 2).rounded(.down) * 2
        return (CGSize(width: max(2, width), height: max(2, height)), scale)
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
    /// Cerrado o cancelado: ya no admite fotogramas (añadir uno lanzaría una excepción de AVFoundation)
    private var closed = false
    var errorText: String? { writer.error?.localizedDescription }

    init(size: CGSize, firstIndex: Int, director: ReplayDirector) throws {
        self.firstIndex = firstIndex
        directorAtStart = director
        url = FileManager.default.temporaryDirectory.appendingPathComponent("sarrio-part-\(UUID().uuidString).mp4")
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: VideoEncoding.settings(size: size))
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

    /// Espera a que el codificador admita otro fotograma (hasta unos 4 s). False si el tramo ya no
    /// escribe (cerrado, cancelado o con error) o no llega a estar listo. Añadir un fotograma sin que
    /// esté listo lanza una excepción de AVFoundation que cierra la app: siempre se pasa por aquí.
    private func waitUntilReady() async throws -> Bool {
        var waits = 0
        while !closed, writer.status == .writing, !input.isReadyForMoreMediaData {
            waits += 1
            guard waits < 1000 else { return false }
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        return !closed && writer.status == .writing && input.isReadyForMoreMediaData
    }

    /// Un búfer libre para el siguiente fotograma; nil si el codificador ya no escribe.
    func makeBuffer() async throws -> CVPixelBuffer? {
        guard try await waitUntilReady(), let pool = adaptor.pixelBufferPool else { return nil }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        return created
    }

    /// Añade el fotograma `index` del vídeo (en el tramo, desde su principio) en cuanto el codificador
    /// lo admite. False si el tramo ya no escribe.
    func append(_ buffer: CVPixelBuffer, at index: Int) async throws -> Bool {
        guard try await waitUntilReady() else { return false }
        let ok = adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index - firstIndex), timescale: ReplayVideoRenderer.framesPerSecond))
        if ok { count += 1 }
        return ok
    }

    /// Cierra el archivo con la duración exacta de sus fotogramas. True si quedó bien (o vacío).
    func finish() async -> Bool {
        guard writer.status == .writing, !closed else { return writer.status == .completed }
        closed = true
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
        closed = true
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
