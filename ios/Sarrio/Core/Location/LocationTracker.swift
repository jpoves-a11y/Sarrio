import CoreLocation
import Foundation
import Observation

/// El GPS mientras sigues una ruta. Usa las lecturas de navegación de iOS 17
/// (`CLLocationUpdate.liveUpdates`) y una sesión de segundo plano (`CLBackgroundActivitySession`),
/// así que sigue funcionando con la pantalla bloqueada o en otra app (con el indicador azul de iOS).
/// Solo pide el permiso «mientras se usa la app».
@MainActor
@Observable
final class LocationTracker: NSObject {
    private(set) var authorization: CLAuthorizationStatus
    private(set) var isRunning = false

    @ObservationIgnored private let manager: CLLocationManager
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var background: CLBackgroundActivitySession?
    @ObservationIgnored private var authorizationWaiters: [CheckedContinuation<CLAuthorizationStatus, Never>] = []

    override init() {
        let manager = CLLocationManager()
        self.manager = manager
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    var isAuthorized: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    /// Pide permiso si hace falta. Devuelve si se puede usar el GPS.
    func requestPermission() async -> Bool {
        if isAuthorized { return true }
        guard authorization == .notDetermined else { return false }
        let status = await withCheckedContinuation { continuation in
            authorizationWaiters.append(continuation)
            manager.requestWhenInUseAuthorization()
        }
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    /// Empieza a leer posiciones; `onLocation` llega en el hilo principal.
    func start(onLocation: @escaping @MainActor (CLLocation) -> Void) {
        guard !isRunning else { return }
        isRunning = true
        background = CLBackgroundActivitySession()
        updates = Task { @MainActor in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                    if Task.isCancelled { break }
                    if let location = update.location { onLocation(location) }
                }
            } catch {
                // Se ha cortado (permiso retirado): se para
            }
        }
    }

    func stop() {
        updates?.cancel()
        updates = nil
        background?.invalidate()
        background = nil
        isRunning = false
    }
}

extension LocationTracker: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            guard status != .notDetermined else { return }
            let waiters = self.authorizationWaiters
            self.authorizationWaiters = []
            for waiter in waiters { waiter.resume(returning: status) }
        }
    }
}
