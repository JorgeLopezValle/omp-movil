import UIKit
import UserNotifications

/// Avisos locales de «ha terminado» y «necesita tu decisión» de los chats abiertos en la app.
/// Sin APNs: solo salen mientras la app vive (primer plano o los ~30 s que sigue sondeando al salir).
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Chats abiertos en esta ejecución (`LiveHost.id` o id de sesión RPC): solo de ellos se avisa.
    private var watched: Set<String> = []
    /// Chats en pantalla: de esos no se avisa mientras la app está activa.
    private var onScreen: Set<String> = []

    /// Pide permiso al arrancar; `-noNotifications YES` (pruebas de interfaz) lo evita.
    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        guard !UserDefaults.standard.bool(forKey: "noNotifications") else { return }
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func shown(_ key: String) {
        watched.insert(key)
        onScreen.insert(key)
    }

    func hidden(_ key: String) { onScreen.remove(key) }

    func post(key: String, title: String, body: String, url: String) {
        guard watched.contains(key),
              !onScreen.contains(key) || UIApplication.shared.applicationState != .active else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.threadIdentifier = key
        c.userInfo = ["url": url]
        // Mismo identificador por chat: un aviso nuevo sustituye al anterior.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "omp-\(key)", content: c, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Tocar el aviso abre su enlace `ompmovil://`, que recoge `onOpenURL` como cualquier otro.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let s = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: s) else { return }
        _ = await UIApplication.shared.open(url)
    }
}
