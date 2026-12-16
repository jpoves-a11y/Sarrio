import Foundation
import SarrioKit
import UserNotifications

/// Avisa con una notificación de las salidas que se han subido solas (de Polar, con la app en segundo
/// plano). Solo las recientes: si se pone al día un historial antiguo, no hace falta avisar.
enum OutingNotifier {
    static func post(_ outcomes: [ActivitySync.Outcome], now: Date = .now) {
        let fresh = outcomes
            .filter { $0.isNew && now.timeIntervalSince($0.activity.startAt) < 3 * 86_400 }
            .sorted { $0.activity.startAt < $1.activity.startAt }
        let outings = fresh.map {
            OutingNotice.Outing(
                sport: $0.activity.sport,
                distanceM: $0.activity.distanceM,
                elevGainM: $0.activity.elevGainM,
                peaks: $0.ascents.sorted { $0.summitedAt < $1.summitedAt }.map(\.peak.displayName)
            )
        }
        guard let notice = OutingNotice(outings: outings) else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.userInfo = ["open": "summits"]
        // Mismo id para las mismas salidas: si dos sincronizaciones coinciden, no se repite
        let id = "outing-" + fresh.map(\.activity.id).joined(separator: "-")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
