import AttachBarCore
import Foundation

/// Notizen aus Gesprächen, verschlüsselt auf diesem Mac. Mitschriften liegen je Gespräch in einer eigenen Datei.
/// Ton wird nie gespeichert.
@MainActor
final class MeetingArchive: ObservableObject {
    static let shared = MeetingArchive()

    @Published private(set) var records: [MeetingRecord] = []
    /// Eigene Notizen je Termin, schon vor dem Gespräch.
    @Published private(set) var ownNotes: [String: String] = [:]
    private var loaded = false
    private var observer: NSObjectProtocol?
    private var saving: Task<Void, Never>?

    private init() {
        load()
        observer = NotificationCenter.default.addObserver(forName: Keychain.didUnlock, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
    }

    private func load() {
        guard !loaded else { return }
        let r = SealedStore.load([MeetingRecord].self, "meeting-records")
        if case .locked = r { return }
        if case .value(let list) = r { records = (records + list.filter { l in !records.contains { $0.id == l.id } }).sorted { $0.start > $1.start } }
        if case .value(let n) = SealedStore.load([String: String].self, "meeting-own-notes") { ownNotes = n.merging(ownNotes) { $1 } }
        loaded = true
        prune()
    }

    /// Mitschriften nach der eingestellten Zeit löschen. Die Zusammenfassung bleibt.
    private func prune() {
        let days = AppSettings.shared.transcriptDays
        guard days > 0 else { return }
        for r in records where r.summary != nil && r.start < Date().addingTimeInterval(-Double(days) * 86400) { SealedStore.delete(Self.file(r.id)) }
    }

    func upsert(_ r: MeetingRecord) {
        if let i = records.firstIndex(where: { $0.id == r.id }) { records[i] = r } else { records.insert(r, at: 0) }
        if loaded { SealedStore.save(records, "meeting-records") }
    }

    func delete(_ id: String) {
        guard loaded else { return }
        records.removeAll { $0.id == id }
        SealedStore.delete(Self.file(id))
        SealedStore.save(records, "meeting-records")
    }

    func notes(for meetingID: String) -> String { ownNotes[meetingID] ?? "" }
    func setNotes(_ text: String, for meetingID: String) {
        guard !meetingID.isEmpty, ownNotes[meetingID] ?? "" != text else { return }
        ownNotes[meetingID] = text.isEmpty ? nil : text
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.loaded else { return }
            SealedStore.save(self.ownNotes, "meeting-own-notes")
        }
    }

    private static func file(_ id: String) -> String { "meeting-transcript-" + id }
    func saveTranscript(_ lines: [TranscriptLine], id: String) { SealedStore.save(lines, Self.file(id)) }
    func transcript(_ id: String) -> [TranscriptLine] {
        if case .value(let l) = SealedStore.load([TranscriptLine].self, Self.file(id)) { return l }
        return []
    }
}
