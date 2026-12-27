import AppKit
import AttachBarCore
import UserNotifications

/// Echte macOS-Mitteilungen für erkannte Termine. Die WhatsApp-Nachricht an sich selbst löst nirgends einen Hinweis
/// aus (WhatsApp meldet eigene Nachrichten nie), darum kam ein erkannter Termin bisher unbemerkt an.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    var onAdd: (String) -> Bool = { _ in false }
    var onDismiss: (String) -> Void = { _ in }
    var onOpen: () -> Void = {}
    /// Einen Fehler beim Eintragen aus der Mitteilung heraus zeigen (kein Fenster offen).
    var lastError: () -> String? = { nil }

    private static let category = "appointment"
    private static let seenKey = "appointmentsNotified"

    /// Ohne App-Paket (Diagnose über die nackte Binärdatei) stürzt `UNUserNotificationCenter.current()` ab.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundlePath.hasSuffix(".app") && Bundle.main.bundleIdentifier != nil ? .current() : nil
    }

    func start() {
        guard let center else { return }
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [
                UNNotificationAction(identifier: "add", title: "Add to calendar"),
                UNNotificationAction(identifier: "dismiss", title: "Dismiss", options: .destructive),
            ], intentIdentifiers: []),
        ])
    }

    /// Fragt einmal nach dem Recht (macOS zeigt den Dialog nur beim ersten Mal).
    @discardableResult
    func requestAccess() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    enum Access: String { case granted, denied, notAsked, unavailable }
    func access() async -> Access {
        guard let center else { return .unavailable }
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return .granted
        case .denied: return .denied
        default: return .notAsked
        }
    }

    private var busy = false

    /// Je Termin höchstens eine Mitteilung, auch nach einem Neustart.
    func appointments(_ list: [AppointmentSuggestion]) async {
        guard let center, !busy else { return }
        busy = true
        defer { busy = false }
        var seen = UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []
        let new = list.filter { !seen.contains($0.id) }
        guard !new.isEmpty, await requestAccess() else { return }
        // Viele auf einmal (erster Lauf nach dem Einrichten): eine Mitteilung statt zehn
        if new.count > 3 {
            let c = UNMutableNotificationContent()
            c.title = "\(new.count) appointments found in your chats and mails"
            c.body = "Click to look through them and add them to your calendar."
            c.sound = .default
            if (try? await center.add(UNNotificationRequest(identifier: "appointments", content: c, trigger: nil))) != nil {
                UserDefaults.standard.set(Array((seen + new.map(\.id)).suffix(200)), forKey: Self.seenKey)
            }
            return
        }
        for a in new {
            let c = UNMutableNotificationContent()
            c.title = "New appointment: \(a.title)"
            c.body = a.whenText + (a.location.isEmpty ? "" : " · \(a.location)") + "\n\(a.channel.label) with \(a.who). Add it to your calendar?"
            c.sound = .default
            c.categoryIdentifier = Self.category
            c.userInfo = ["id": a.id]
            do {
                try await center.add(UNNotificationRequest(identifier: "appointment-" + a.id, content: c, trigger: nil))
                seen.append(a.id)
            } catch {
                NSLog("AttachBar notification failed: %@", error.localizedDescription)
            }
        }
        UserDefaults.standard.set(Array(seen.suffix(200)), forKey: Self.seenKey)
    }

    /// Termin erledigt (eingetragen, verworfen): Mitteilung wegräumen.
    func remove(_ id: String) { center?.removeDeliveredNotifications(withIdentifiers: ["appointment-" + id]) }

    // AttachBar ist eine Menüleisten-App ohne "vorne": Mitteilungen immer zeigen
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.content.userInfo["id"] as? String ?? ""
        let action = response.actionIdentifier
        await handle(action: action, id: id)
    }

    private func handle(action: String, id: String) async {
        switch action {
        case "add":
            if !onAdd(id) { await failed(lastError() ?? "The appointment is no longer open.") }
        case "dismiss": onDismiss(id)
        case UNNotificationDefaultActionIdentifier: onOpen()
        default: break
        }
    }

    private func failed(_ text: String) async {
        let c = UNMutableNotificationContent()
        c.title = "Couldn't add the appointment"
        c.body = text
        try? await center?.add(UNNotificationRequest(identifier: "appointment-error", content: c, trigger: nil))
    }
}
