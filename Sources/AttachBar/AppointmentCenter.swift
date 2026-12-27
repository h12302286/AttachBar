import AppKit
import AttachBarCore
import SwiftUI

/// Findet in Chats und Mails ausgemachte Termine und schlägt sie für den Kalender vor. Eingetragen wird nur nach
/// Bestätigung (in der Nachrichten-Zentrale oder per "ja" im WhatsApp-Chat mit dir selbst).
@MainActor
final class AppointmentController: ObservableObject {
    @Published private(set) var items: [AppointmentSuggestion] = []
    @Published private(set) var scanning = false
    @Published var lastError: String?
    /// Neue Vorschläge (für die WhatsApp-Assistentin).
    var onNew: ([AppointmentSuggestion]) -> Void = { _ in }
    /// Noch offene Vorschläge (jede Minute, auch schon gemeldete).
    var onPending: ([AppointmentSuggestion]) -> Void = { _ in }
    var conversations: () -> [Conversation] = { [] }
    /// Diagnose: nichts speichern, niemanden benachrichtigen.
    var dryRun = false

    private let assistant: AssistantController
    private var scanned: [String: Date] = [:]     // Signatur der Unterhaltung -> geprüft am
    /// Mit gesperrtem Schlüsselbund prüft nur das kleine Modell. Das zählt nicht als erledigt: Danach liest das gewählte Modell noch einmal.
    private var scannedLocked: Set<String> = []
    private var timer: Timer?
    /// Erst speichern, wenn das Gespeicherte gelesen ist (Schlüsselbund kann nach einem Update gesperrt sein).
    private var storeLoaded = false
    private var unlockObserver: NSObjectProtocol?

    private func loadStore() {
        guard !storeLoaded else { return }
        switch SealedStore.load([AppointmentSuggestion].self, "appointments") {
        case .locked: return
        case .none: break
        case .value(let list):
            let recent = list.filter { $0.createdAt > Date().addingTimeInterval(-30 * 86400) }
            items = recent + items.filter { new in !recent.contains { $0.id == new.id } }
        }
        storeLoaded = true
    }

    init(assistant: AssistantController) {
        self.assistant = assistant
        loadStore()
        unlockObserver = NotificationCenter.default.addObserver(forName: Keychain.didUnlock, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadStore() }
        }
        // Neue Regeln (Einladungen mit Meet-/Zoom-/Teams-Link): einmal alles neu prüfen
        // 3: Vorschläge müssen im Chat belegt sein
        let version = 3
        if UserDefaults.standard.integer(forKey: "appointmentDetectVersion") < version {
            UserDefaults.standard.removeObject(forKey: "appointmentScanned")
            UserDefaults.standard.set(version, forKey: "appointmentDetectVersion")
            UserDefaults.standard.set(true, forKey: "appointmentRecheck")
        }
        scanned = (UserDefaults.standard.dictionary(forKey: "appointmentScanned") as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// Offene Vorschläge, ohne die, die inzwischen im Kalender stehen (z. B. weil die echte Einladung angenommen wurde).
    var pending: [AppointmentSuggestion] {
        let open = items.filter { $0.status == .pending && $0.end > Date() }
        guard !open.isEmpty else { return [] }
        let events = assistant.calendar.meetings(from: Date().addingTimeInterval(-86400), to: Date().addingTimeInterval(200 * 86400))
        return open.filter { !AppointmentDetect.alreadyInCalendar($0, events: events) }.sorted { $0.start < $1.start }
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.announcePending()
                Task { _ = await self.scan() }
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(30))
            announcePending()
            await scan()
        }
    }

    /// Schon erkannt, aber noch nicht gemeldet: nachholen. Jede Minute, weil der Schlüsselbund nach einem Update gesperrt
    /// oder das Recht für Mitteilungen noch offen sein kann. Der `Notifier` meldet jeden Termin nur einmal.
    private func announcePending() {
        let open = pending
        if !open.isEmpty { onPending(open) }
    }

    /// Unterhaltungen mit neuen Nachrichten prüfen (Vorfilter ohne Modell, dann höchstens 6 Modellaufrufe).
    @discardableResult
    func scan(force: Bool = false, now: Date = Date(), days: Double = 3, max: Int = 6) async -> [AppointmentSuggestion] {
        guard !scanning, assistant.settings.appointmentDetect || force, assistant.calendar.isAuthorized,
              let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else { return [] }
        scanning = true
        defer { scanning = false }
        let convs = conversations().filter { !$0.muted }
        recheck(convs)
        let locked = Keychain.isLocked
        let todo = AppointmentDetect.candidates(convs, now: now, days: days)
            .filter { force || (scanned[AppointmentDetect.signature($0)] == nil && !(locked && scannedLocked.contains(AppointmentDetect.signature($0)))) }
            .sorted { ($0.messages.last?.date ?? .distantPast) > ($1.messages.last?.date ?? .distantPast) }
            .prefix(max)
        guard !todo.isEmpty else { return [] }
        let events = assistant.calendar.meetings(from: now.addingTimeInterval(-86400), to: now.addingTimeInterval(180 * 86400))
        var found: [AppointmentSuggestion] = []
        for c in todo {
            if locked { scannedLocked.insert(AppointmentDetect.signature(c)) } else { scanned[AppointmentDetect.signature(c)] = now }
            do {
                let raw = try await ModelPriority.$current.withValue(.background) {
                    try await llm.complete(system: AppointmentPrompt.system, user: AppointmentPrompt.user(c, now: now),
                                           schema: AppointmentPrompt.schema, maxTokens: 600)
                }
                for a in AppointmentPrompt.parse(raw, conversation: c, now: now)
                // Neueste Unterhaltung zuerst: bei doppelten Einladungen gewinnt die neueste
                where !AppointmentDetect.alreadyInCalendar(a, events: events)
                    && !items.contains(where: { $0.id == a.id || AppointmentDetect.same($0, a) })
                    && !found.contains(where: { AppointmentDetect.same($0, a) }) {
                    found.append(a)
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
        if scanned.count > 500 { scanned = scanned.filter { $0.value > now.addingTimeInterval(-14 * 86400) } }
        if !dryRun { UserDefaults.standard.set(scanned.mapValues { $0.timeIntervalSince1970 }, forKey: "appointmentScanned") }
        guard !found.isEmpty else { return [] }
        if dryRun { return found }
        items.append(contentsOf: found)
        save()
        onNew(found)
        return found
    }

    /// Einmal nach dem Update: offene Vorschläge, die im Chat nicht belegt sind, verschwinden (das kleine Modell hatte
    /// Beispiele aus seiner Anweisung als Termine gemeldet).
    private func recheck(_ convs: [Conversation]) {
        guard !dryRun, storeLoaded, !convs.isEmpty, UserDefaults.standard.bool(forKey: "appointmentRecheck") else { return }
        UserDefaults.standard.set(false, forKey: "appointmentRecheck")
        let before = items
        items = items.compactMap { a in
            guard a.status == .pending, let c = convs.first(where: { $0.id == a.conversationID }) else { return a }
            if let ok = AppointmentEvidence.checked(a, in: c, limit: 200) { return ok }
            Notifier.shared.remove(a.id)
            return nil
        }
        if items != before { save() }
    }

    func add(_ a: AppointmentSuggestion) -> Bool {
        let notes = "Ausgemacht in \(a.channel.label) mit \(a.who)" + (a.quote.isEmpty ? "" : ": „\(a.quote)“") + "\n(Eingetragen von AttachBar)"
        do {
            _ = try assistant.calendar.addEvent(title: a.title, start: a.start, end: a.end, location: a.location, notes: notes)
            set(a.id, .added)
            lastError = nil
            return true
        } catch {
            lastError = "Couldn't add to calendar: \(error.localizedDescription)"
            return false
        }
    }

    func dismiss(_ a: AppointmentSuggestion) { set(a.id, .dismissed) }

    func update(_ a: AppointmentSuggestion) {
        guard let i = items.firstIndex(where: { $0.id == a.id }) else { return }
        items[i] = a
        save()
    }

    private func set(_ id: String, _ status: AppointmentSuggestion.Status) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].status = status
        Notifier.shared.remove(id)
        save()
    }

    private func save() {
        if storeLoaded { SealedStore.save(items, "appointments") }
    }
}

/// Karte in der Nachrichten-Zentrale: ein erkannter Termin mit Eintragen und Verwerfen.
struct AppointmentCard: View {
    let item: AppointmentSuggestion
    let calendarName: String
    let add: () -> Void
    let dismiss: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 0) {
                    Text(item.start.formatted(.dateTime.month(.abbreviated)).uppercased())
                        .font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 2)
                        .background(Color.red)
                    Text(item.start.formatted(.dateTime.day()))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity).padding(.vertical, 2)
                }
                .frame(width: 36)
                .background(Look.tint.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Text(item.whenText + (item.location.isEmpty ? "" : " · \(item.location)"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    Text("\(item.channel.label) with \(item.who)").font(.system(size: 11)).foregroundStyle(Look.faint).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if !item.quote.isEmpty {
                Text("„\(item.quote)“").font(.system(size: 11.5)).italic().foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 8) {
                Button(action: add) {
                    Label("Add to calendar", systemImage: "calendar.badge.plus").font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Look.accent))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help(calendarName.isEmpty ? "Adds it to your default calendar" : "Adds it to “\(calendarName)”")
                Button(action: dismiss) {
                    Text("Dismiss").font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Look.tint.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.tint.opacity(hover ? 0.08 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.violet.opacity(0.35), lineWidth: 1))
        .onHover { hover = $0 }
    }
}
