import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

// MARK: - El vídeo en curso, fuera de cualquier pantalla

/// El vídeo 3D que se está creando (uno a la vez). No depende de la pantalla que lo pidió: vive en su
/// propia ventana, por encima de todo, y se puede minimizar a una tarjeta flotante para seguir usando
/// Sarrio mientras se crea. El mapa del vídeo siempre está en pantalla (Mapbox solo dibuja lo que se
/// ve): en grande en la pantalla del vídeo o en pequeño en la tarjeta.
@MainActor
@Observable
final class VideoExportCenter {
    private(set) var job: ReplayVideoRenderer.Job?
    private(set) var renderer: ReplayVideoRenderer?
    private(set) var url: URL?
    private(set) var errorMessage: String?
    /// En grande (la pantalla del vídeo) o minimizado (la tarjeta flotante)
    private(set) var expanded = true
    var saved = false
    private var task: Task<Void, Never>?
    private var window: VideoExportWindow?

    var isWorking: Bool { renderer != nil && url == nil && errorMessage == nil }

    /// Empieza el vídeo; si ya hay uno en curso, lo muestra (uno a la vez).
    func start(_ job: ReplayVideoRenderer.Job) {
        if self.job != nil {
            expand()
            return
        }
        self.job = job
        url = nil
        errorMessage = nil
        saved = false
        expanded = true
        // El mismo vídeo ya hecho (misma salida, mismo mapa y tiempo): al momento
        if let cached = VideoCache.copy(for: job) {
            url = cached
            showWindow()
            return
        }
        let renderer = ReplayVideoRenderer(job: job)
        self.renderer = renderer
        showWindow()
        task = Task { [weak self] in
            do {
                let made = try await renderer.render()
                VideoCache.store(made, for: job)
                guard let self else { return }
                withAnimation(Theme.Motion.spring) { self.url = made }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                // Si no se está mirando (minimizado), un aviso
                if !self.expanded { VideoNotices.videoReady(title: job.title) }
            } catch is CancellationError {
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func minimize() {
        expanded = false
        layoutWindow(animated: true)
    }

    func expand() {
        guard job != nil else { return }
        expanded = true
        layoutWindow(animated: true)
    }

    /// Cancela o cierra: se borra el archivo temporal y se quita la ventana.
    func close() {
        task?.cancel()
        task = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        job = nil
        renderer = nil
        url = nil
        errorMessage = nil
        saved = false
        window?.isHidden = true
        window = nil
    }

    // MARK: Ventana

    private func showWindow() {
        guard window == nil else { layoutWindow(animated: false); return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let window = VideoExportWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 10)
        window.backgroundColor = .clear
        let root = UIHostingController(rootView: VideoExportOverlay().environment(self))
        root.view.backgroundColor = .clear
        window.rootViewController = root
        // Claro u oscuro, como el resto de la app
        switch Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        case .light: window.overrideUserInterfaceStyle = .light
        case .dark: window.overrideUserInterfaceStyle = .dark
        case .system: window.overrideUserInterfaceStyle = .unspecified
        }
        self.window = window
        layoutWindow(animated: false)
        window.isHidden = false
    }

    /// Pantalla completa, o solo el hueco de la tarjeta (el resto de toques llega a la app de debajo).
    private func layoutWindow(animated: Bool) {
        guard let window, let screen = window.windowScene?.screen else { return }
        let bounds = screen.bounds
        let target: CGRect
        if expanded {
            target = bounds
        } else {
            let main = window.windowScene?.windows.first { $0 !== window && $0.isKeyWindow }
            let bottom = (main?.safeAreaInsets.bottom ?? 34) + 49 // la barra de pestañas
            let size = VideoExportMiniCard.size
            let margin = VideoExportMiniCard.shadowRoom
            target = CGRect(x: bounds.width - size.width - 16 - margin,
                            y: bounds.height - bottom - size.height - 12 - margin,
                            width: size.width + margin * 2, height: size.height + margin * 2)
        }
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0, options: [], animations: {
                window.frame = target
                window.layoutIfNeeded()
            })
        } else {
            window.frame = target
        }
    }
}

/// La ventana del vídeo: por encima de las pantallas de la app (también de las que se presentan).
final class VideoExportWindow: UIWindow {}

// MARK: - Vídeos ya hechos

/// Los vídeos terminados, por si se vuelve a compartir la misma salida con lo mismo: sale al momento.
/// Se guardan los 5 últimos en Caches (iOS los puede borrar si necesita sitio). Copiar en el iPhone
/// (APFS) es instantáneo: no duplica el archivo.
enum VideoCache {
    private static let keep = 5
    private static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("sarrio-videos", isDirectory: true)
    }

    /// Lo que hace distinto un vídeo: la salida y su ruta, el aspecto del mapa, el tiempo, los picos,
    /// la pantalla y la versión de la app (que puede cambiar cómo se pinta).
    static func key(for job: ReplayVideoRenderer.Job) -> String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let parts = [
            job.activityId, "\(Int(job.plan.length))-\(job.plan.points.count)", MapLook.current.rawValue,
            MapLook.contours ? "curvas" : "", MapLook.trees3D ? "arboles" : "",
            job.weather.hasWeather ? "tiempo\(job.weather.hours.count)" : "", "\(job.summits.count)-\(job.surroundings.count)",
            "\(Int(job.screenSize.width))x\(Int(job.screenSize.height))@\(job.screenScale)", "build\(build)",
        ]
        // Un nombre de archivo corto y seguro (FNV-1a)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.joined(separator: "|").utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return String(hash, radix: 16)
    }

    /// Una copia del vídeo guardado para enseñarlo (la pantalla del vídeo borra la suya al cerrar), o nil.
    static func copy(for job: ReplayVideoRenderer.Job) -> URL? {
        let saved = directory.appendingPathComponent("\(key(for: job)).mp4")
        guard FileManager.default.fileExists(atPath: saved.path) else { return nil }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("sarrio-\(UUID().uuidString).mp4")
        guard (try? FileManager.default.copyItem(at: saved, to: copy)) != nil else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: saved.path)
        return copy
    }

    /// Guarda una copia del vídeo recién hecho (y se queda solo con los últimos).
    static func store(_ url: URL, for job: ReplayVideoRenderer.Job) {
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let saved = directory.appendingPathComponent("\(key(for: job)).mp4")
        try? files.removeItem(at: saved)
        guard (try? files.copyItem(at: url, to: saved)) != nil else { return }
        let all = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ file: URL) -> Date {
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        for old in all.sorted(by: { date($0) > date($1) }).dropFirst(keep) { try? files.removeItem(at: old) }
    }
}

/// Lo que se ve en la ventana: la pantalla del vídeo o la tarjeta minimizada.
private struct VideoExportOverlay: View {
    @Environment(VideoExportCenter.self) private var center

    var body: some View {
        Group {
            if center.expanded {
                ReplayVideoScreen()
                    .transition(.opacity)
            } else {
                VideoExportMiniCard()
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.spring, value: center.expanded)
    }
}

/// La tarjeta flotante mientras se crea el vídeo: el mapa dibujándose en directo y el porcentaje.
/// Al tocarla vuelve a la pantalla del vídeo.
struct VideoExportMiniCard: View {
    static let size = CGSize(width: 108, height: 190)
    /// Aire alrededor de la tarjeta dentro de su ventana, para que se vea la sombra
    static let shadowRoom: CGFloat = 14
    @Environment(VideoExportCenter.self) private var center

    var body: some View {
        Button { center.expand() } label: {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let renderer = center.renderer, center.url == nil, center.errorMessage == nil {
                        ReplayVideoMapHost(renderer: renderer)
                    } else if center.url != nil {
                        Image(systemName: "checkmark")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(Theme.Colors.accent)
                    } else {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.white)
                    }
                }
                .frame(height: Self.size.height - 46)
                .clipped()
                HStack(spacing: 6) {
                    if let renderer = center.renderer, center.isWorking {
                        MiniRing(fraction: renderer.progress.fraction, paused: renderer.progress.isPaused)
                            .frame(width: 18, height: 18)
                        Text("\(Int((renderer.progress.fraction * 100).rounded(.down))) %")
                            .font(.sarrio(14, .bold).monospacedDigit())
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .minimumScaleFactor(0.7)
                    } else {
                        Text(center.url != nil ? "Vídeo listo" : "Sin vídeo")
                            .font(.sarrio(13, .semibold))
                            .foregroundStyle(center.url != nil ? Theme.Colors.accent : Theme.Colors.textSecondary)
                            .minimumScaleFactor(0.7)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Theme.Colors.page)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.separator, lineWidth: 0.5))
            .elevation(.high)
        }
        .buttonStyle(.pressableCard)
        .accessibilityLabel(center.url != nil ? "Vídeo listo. Abrir" : "Creando el vídeo. Abrir")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MiniRing: View {
    let fraction: Double
    let paused: Bool

    var body: some View {
        ZStack {
            Circle().stroke(Theme.Colors.separator, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(1, max(0.02, fraction)))
                .stroke(paused ? Theme.Colors.textSecondary : Theme.Colors.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .butt))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: fraction)
        }
    }
}

// MARK: - Seguir con la app fuera (solo lo que no usa la GPU)

/// Mantiene viva una tarea con la app fuera o el móvil bloqueado. En iPhone, iOS no deja dibujar el
/// mapa en segundo plano (la GPU de fondo solo existe en iPad), pero sí descargar: en iOS 26+ con una
/// tarea continua (iOS enseña su progreso y no la corta mientras avance); antes, con el rato extra que
/// da iOS al salir de la app.
@MainActor
final class BackgroundWork {
    private var backgroundID = UIBackgroundTaskIdentifier.invalid
    private let continued = ContinuedTaskBox()

    static func begin(title: String, subtitle: String) -> BackgroundWork {
        let work = BackgroundWork()
        let box = work.continued
        work.backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Sarrio: \(subtitle)") { [weak work] in
            MainActor.assumeIsolated { work?.endBackgroundTime() }
        }
        if #available(iOS 26.0, *) {
            Self.submitContinued(title: title, subtitle: subtitle, box: box)
        }
        return work
    }

    /// Cuánto lleva (0…1): iOS cancela la tarea continua si deja de avanzar.
    func report(_ fraction: Double, subtitle: String? = nil) {
        continued.report(fraction, title: nil, subtitle: subtitle)
    }

    func end(success: Bool) {
        continued.complete(success: success)
        endBackgroundTime()
    }

    private func endBackgroundTime() {
        if backgroundID != .invalid { UIApplication.shared.endBackgroundTask(backgroundID) }
        backgroundID = .invalid
    }

    /// `nonisolated`: iOS lanza la tarea en su propia cola, no en el hilo principal (si el cierre
    /// heredara el actor principal, Swift 6 abortaría la app al comprobarlo).
    @available(iOS 26.0, *)
    nonisolated private static func submitContinued(title: String, subtitle: String, box: ContinuedTaskBox) {
        guard let bundle = Bundle.main.bundleIdentifier else { return }
        // Un identificador por tarea, registrado justo antes de pedirla (con un comodín iOS no siempre
        // encuentra el registro)
        let identifier = "\(bundle).video.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { @Sendable task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            task.progress.totalUnitCount = 100
            task.expirationHandler = { @Sendable in box.expire() }
            box.attach(task)
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Ahora o nunca: si iOS no puede empezarla ya, se sigue igual con la app abierta
        request.strategy = .fail
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// La tarea continua de iOS 26 (llega desde otro hilo): su progreso y su final.
final class ContinuedTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: AnyObject?
    private var finished: Bool?
    private var lastFraction = 0.0

    func attach(_ task: AnyObject) {
        lock.lock()
        // Si la descarga ya terminó antes de que iOS lanzara la tarea, se cierra enseguida
        if let finished {
            lock.unlock()
            if #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask { t.setTaskCompleted(success: finished) }
            return
        }
        self.task = task
        let fraction = lastFraction
        lock.unlock()
        apply(fraction, title: nil, subtitle: nil, to: task)
    }

    func report(_ fraction: Double, title: String?, subtitle: String?) {
        lock.lock()
        lastFraction = fraction
        let task = self.task
        lock.unlock()
        if let task { apply(fraction, title: title, subtitle: subtitle, to: task) }
    }

    func complete(success: Bool) {
        lock.lock()
        finished = success
        let task = self.task
        self.task = nil
        lock.unlock()
        if #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask { t.setTaskCompleted(success: success) }
    }

    func expire() {
        complete(success: false)
    }

    private func apply(_ fraction: Double, title: String?, subtitle: String?, to task: AnyObject) {
        guard #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask else { return }
        t.progress.completedUnitCount = Int64((min(1, max(0, fraction)) * 100).rounded())
        if let subtitle { t.updateTitle(title ?? t.title, subtitle: subtitle) }
    }
}

// MARK: - Avisos

/// Avisos locales del vídeo (si la app está fuera o la pantalla del vídeo minimizada).
enum VideoNotices {
    /// El mapa se ha descargado con la app fuera: el vídeo se dibuja al volver.
    static func mapReady(title: String) {
        post(id: "sarrio-video-map", title: "El mapa de tu vídeo está listo",
             body: "Vuelve a Sarrio para terminar el vídeo de \(title): se crea con la app abierta.")
    }

    static func videoReady(title: String) {
        post(id: "sarrio-video-ready", title: "Tu vídeo está listo", body: "El vídeo de \(title) ya se puede guardar y compartir.")
    }

    private static func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["open": "video"]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil), withCompletionHandler: nil)
    }
}
