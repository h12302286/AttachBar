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
    var conversations: () -> [Conversation] = { [] }
    /// Diagnose: nichts speichern, niemanden benachrichtigen.
    var dryRun = false

    private let assistant: AssistantController
    private var scanned: [String: Date] = [:]     // Signatur der Unterhaltung -> geprüft am
    private var timer: Timer?
    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AttachBar")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("appointments.json")
    }()

    init(assistant: AssistantController) {
        self.assistant = assistant
        if let d = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([AppointmentSuggestion].self, from: d) {
            items = list.filter { $0.createdAt > Date().addingTimeInterval(-30 * 86400) }
        }
        // Neue Regeln (Einladungen mit Meet-/Zoom-/Teams-Link): einmal alles neu prüfen
        let version = 2
        if UserDefaults.standard.integer(forKey: "appointmentDetectVersion") < version {
            UserDefaults.standard.removeObject(forKey: "appointmentScanned")
            UserDefaults.standard.set(version, forKey: "appointmentDetectVersion")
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
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { _ = await self.scan() }
            }
        }
        Task { try? await Task.sleep(for: .seconds(60)); await scan() }
    }

    /// Unterhaltungen mit neuen Nachrichten prüfen (Vorfilter ohne Modell, dann höchstens 6 Modellaufrufe).
    @discardableResult
    func scan(force: Bool = false, now: Date = Date(), days: Double = 3, max: Int = 6) async -> [AppointmentSuggestion] {
        guard !scanning, assistant.settings.appointmentDetect || force, assistant.calendar.isAuthorized,
              let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else { return [] }
        scanning = true
        defer { scanning = false }
        let convs = conversations().filter { !$0.muted }
        let todo = AppointmentDetect.candidates(convs, now: now, days: days)
            .filter { force || scanned[AppointmentDetect.signature($0)] == nil }
            .sorted { ($0.messages.last?.date ?? .distantPast) > ($1.messages.last?.date ?? .distantPast) }
            .prefix(max)
        guard !todo.isEmpty else { return [] }
        let events = assistant.calendar.meetings(from: now.addingTimeInterval(-86400), to: now.addingTimeInterval(180 * 86400))
        var found: [AppointmentSuggestion] = []
        for c in todo {
            scanned[AppointmentDetect.signature(c)] = now
            do {
                let raw = try await llm.complete(system: AppointmentPrompt.system, user: AppointmentPrompt.user(c, now: now),
                                                 schema: AppointmentPrompt.schema, maxTokens: 600)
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
        save()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: file, options: .atomic) }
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
                .background(Color.primary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Text(item.whenText + (item.location.isEmpty ? "" : " · \(item.location)"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    Text("\(item.channel.label) with \(item.who)").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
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
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help(calendarName.isEmpty ? "Adds it to your default calendar" : "Adds it to “\(calendarName)”")
                Button(action: dismiss) {
                    Text("Dismiss").font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))
        .onHover { hover = $0 }
    }
}
