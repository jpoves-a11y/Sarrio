import ActivityKit
import CoreLocation
import Foundation
import Observation
import SarrioKit
import UIKit
import UserNotifications

/// Seguir una ruta por hacer con el iPhone: el GPS, dónde vas sobre la ruta, lo que queda, los avisos
/// (desvío, cima cerca, llegada), la grabación de la salida y la Live Activity. Vive en
/// `AppServices`, así que sigue aunque cierres la pantalla de navegación o bloquees el iPhone.
@MainActor
@Observable
final class RouteNavigationSession {
    enum Phase: Equatable { case idle, navigating, paused, finished }

    struct NextSummit: Equatable {
        var peak: PeakRef
        var distance: Double
    }

    private(set) var phase: Phase = .idle
    private(set) var route: PlannedRoute?
    private(set) var points: [TrackPoint] = []
    private(set) var state = NavigationState()
    private(set) var location: CLLocation?
    private(set) var nextSummit: NextSummit?
    private(set) var recording: RouteRecording?
    /// Puesta de sol del día en la ruta (para avisar si llegarías de noche).
    private(set) var sunset: Date?
    /// La pantalla de navegación está abierta.
    var isPresented = false
    /// Pantalla oscura con lo esencial, sin mapa, y el bloqueo automático de iOS activado.
    private(set) var batterySaver = false
    /// Batería por debajo del 20 %: se propone el modo ahorro (una vez).
    var lowBatteryWarning = false
    /// Una salida grabada que quedó sin guardar (iOS cerró la app a mitad).
    var pendingRecovery: RouteRecording?
    var errorMessage: String?

    @ObservationIgnored let tracker = LocationTracker()
    @ObservationIgnored private var navigator: RouteNavigator?
    @ObservationIgnored private var announcedSummits: Set<Int64> = []
    @ObservationIgnored private var wasOffRoute = false
    @ObservationIgnored private var warnedLowBattery = false
    @ObservationIgnored private var pauseStarted: Date?
    @ObservationIgnored private var lastSaved = Date.distantPast
    @ObservationIgnored private let live = RouteNavigationLive()

    init() {
        pendingRecovery = Self.loadRecording()
    }

    var isActive: Bool { phase == .navigating || phase == .paused }

    /// Hora estimada de llegada al final.
    var arrival: Date { Date().addingTimeInterval(state.timeRemaining) }

    /// Llegarías con menos de media hora de luz (o ya de noche).
    var arrivesAfterDark: Bool {
        guard let sunset else { return false }
        return arrival > sunset.addingTimeInterval(-30 * 60)
    }

    // MARK: - Empezar y terminar

    func start(route: PlannedRoute, points: [TrackPoint]) async {
        guard !isActive, points.count >= 2 else { return }
        guard await tracker.requestPermission() else {
            errorMessage = "Para seguir la ruta, Sarrio necesita tu ubicación. Actívala en Ajustes › Sarrio › Ubicación."
            return
        }
        self.route = route
        self.points = points
        let navigator = RouteNavigator(points: points)
        self.navigator = navigator
        state = navigator.state
        location = nil
        nextSummit = nil
        recording = RouteRecording(routeId: route.id, title: route.displayTitle, sport: route.sport)
        announcedSummits = []
        wasOffRoute = false
        warnedLowBattery = false
        pauseStarted = nil
        batterySaver = false
        sunset = points.first.flatMap { SunPosition.sunset(at: GeoPoint(lat: $0.latitude, lon: $0.longitude), on: .now) }
        phase = .navigating
        isPresented = true
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        tracker.start { [weak self] location in self?.handle(location) }
        live.start(title: route.displayTitle, state: liveState)
    }

    func pause() {
        guard phase == .navigating else { return }
        phase = .paused
        pauseStarted = .now
        live.update(liveState, force: true)
    }

    func resume() {
        guard phase == .paused else { return }
        if let pauseStarted { recording?.pausedDuration += Date().timeIntervalSince(pauseStarted) }
        pauseStarted = nil
        phase = .navigating
        live.update(liveState, force: true)
    }

    /// Termina: para el GPS y deja la grabación lista para guardar (también en disco, por si acaso).
    func finish() {
        guard isActive else { return }
        if phase == .paused { resume() }
        tracker.stop()
        phase = .finished
        live.end(liveState)
        UIApplication.shared.isIdleTimerDisabled = false
        if let recording { Self.saveRecording(recording) }
    }

    /// La salida ya se ha guardado (o se ha descartado): se olvida.
    func close() {
        if isActive { tracker.stop(); live.end(liveState) }
        Self.removeRecording()
        recording = nil
        pendingRecovery = nil
        phase = .idle
        route = nil
        navigator = nil
        isPresented = false
        batterySaver = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func setBatterySaver(_ on: Bool) {
        batterySaver = on
        // En modo ahorro, iOS puede apagar la pantalla; el GPS sigue en segundo plano
        UIApplication.shared.isIdleTimerDisabled = isActive && !on
    }

    // MARK: - Lecturas del GPS

    private func handle(_ location: CLLocation) {
        guard isActive, var navigator else { return }
        self.location = location
        let previous = state
        state = navigator.update(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            time: location.timestamp
        )
        self.navigator = navigator

        if phase == .navigating {
            recording?.add(
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                elevation: location.verticalAccuracy >= 0 ? location.altitude : nil,
                accuracy: location.horizontalAccuracy,
                time: location.timestamp
            )
        }

        if let route {
            nextSummit = navigator.upcoming(route.peaks, location: { GeoPoint(lat: $0.lat, lon: $0.lon) })
                .map { NextSummit(peak: $0.item, distance: $0.distance) }
            if let next = nextSummit, next.distance <= 200, !announcedSummits.contains(next.peak.id) {
                announcedSummits.insert(next.peak.id)
                alert(.summitNear(next.peak.displayName))
            }
        }

        var force = false
        if state.offRoute != wasOffRoute {
            wasOffRoute = state.offRoute
            alert(state.offRoute ? .offRoute(state.distanceToRoute) : .backOnRoute)
            force = true
        }
        if state.arrived && !previous.arrived {
            alert(.arrived)
            force = true
        }

        let battery = UIDevice.current.batteryLevel
        if battery >= 0, battery < 0.2, !batterySaver, !warnedLowBattery {
            warnedLowBattery = true
            lowBatteryWarning = true
        }

        // La grabación, a disco cada 30 s (si iOS cierra la app, no se pierde)
        if let recording, Date().timeIntervalSince(lastSaved) > 30 {
            lastSaved = .now
            Self.saveRecording(recording)
        }
        live.update(liveState, force: force)
    }

    // MARK: - Avisos

    private enum Event {
        case offRoute(Double), backOnRoute, summitNear(String), arrived

        var title: String {
            switch self {
            case .offRoute: "Te has salido de la ruta"
            case .backOnRoute: "De vuelta en la ruta"
            case let .summitNear(name): "\(name), ahí arriba"
            case .arrived: "Has llegado"
            }
        }

        var body: String {
            switch self {
            case let .offRoute(distance): "Estás a \(Int(distance.rounded())) m del camino. Vuelve a la ruta."
            case .backOnRoute: "Sigues por el buen camino."
            case .summitNear: "Te quedan menos de 200 m para la cima."
            case .arrived: "Abre Sarrio para guardar tu salida."
            }
        }
    }

    /// Vibración y, si la app no está a la vista, una notificación.
    private func alert(_ event: Event) {
        let haptics = UINotificationFeedbackGenerator()
        switch event {
        case .offRoute: haptics.notificationOccurred(.warning)
        case .backOnRoute, .summitNear, .arrived: haptics.notificationOccurred(.success)
        }
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = .default
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: "sarrio-nav-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Live Activity

    private var liveState: RouteNavigationAttributes.ContentState {
        RouteNavigationAttributes.ContentState(
            remaining: state.distanceRemaining,
            gainRemaining: state.gainRemaining,
            arrival: arrival,
            nextSummit: nextSummit?.peak.displayName,
            nextSummitDistance: nextSummit?.distance,
            offRoute: state.offRoute,
            paused: phase == .paused,
            arrived: state.arrived,
            fraction: state.fraction
        )
    }

    // MARK: - Grabación en disco

    private static var recordingURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "PlannedRoutes", directoryHint: .isDirectory)
            .appending(path: "recording.json")
    }

    private static func saveRecording(_ recording: RouteRecording) {
        guard let url = recordingURL, let data = try? JSONEncoder().encode(recording) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private static func loadRecording() -> RouteRecording? {
        guard let url = recordingURL, let data = try? Data(contentsOf: url),
              let recording = try? JSONDecoder().decode(RouteRecording.self, from: data), recording.points.count >= 2
        else { return nil }
        return recording
    }

    private static func removeRecording() {
        if let url = recordingURL { try? FileManager.default.removeItem(at: url) }
    }
}

/// La Live Activity de la navegación. Se guarda solo su identificador (la Activity no se puede pasar
/// entre hilos) y se actualiza como mucho cada 15 s, salvo cambios importantes (desvío, llegada).
@MainActor
final class RouteNavigationLive {
    private typealias LiveActivity = ActivityKit.Activity<RouteNavigationAttributes>
    private var activityID: String?
    private var lastSent = Date.distantPast

    func start(title: String, state: RouteNavigationAttributes.ContentState) {
        guard activityID == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activityID = (try? LiveActivity.request(attributes: RouteNavigationAttributes(title: title), content: .init(state: state, staleDate: nil)))?.id
        lastSent = .now
    }

    func update(_ state: RouteNavigationAttributes.ContentState, force: Bool = false) {
        guard let id = activityID, force || Date().timeIntervalSince(lastSent) >= 15 else { return }
        lastSent = .now
        Task.detached {
            if let activity = LiveActivity.activities.first(where: { $0.id == id }) {
                await activity.update(.init(state: state, staleDate: nil))
            }
        }
    }

    func end(_ state: RouteNavigationAttributes.ContentState) {
        guard let id = activityID else { return }
        activityID = nil
        Task.detached {
            guard let activity = LiveActivity.activities.first(where: { $0.id == id }) else { return }
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(5 * 60)))
        }
    }
}
