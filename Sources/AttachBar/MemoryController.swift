import AppKit
import CryptoKit
import AttachBarCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Langzeitgedächtnis der App: liegt verschlüsselt (AES-GCM) in ~/Library/Application Support/AttachBar/memory.sealed,
/// verlässt den Mac nie als Ganzes. Für eine Anfrage gehen nur die wenigen passenden Einträge an das Modell.
///
/// Befüllt wird es aus dem Kurzzeitgedächtnis (Links, eigene Nachrichten) und aus Rückmeldungen (⇥ angenommen,
/// esc abgelehnt). Ist Apples Sprachmodell auf dem Gerät bereit, erkennt es zusätzlich Fakten in gelesenen Seiten.
@MainActor
final class MemoryController: ObservableObject {
    private let settings = AppSettings.shared
    @Published private(set) var store = MemoryStore()
    @Published private(set) var onDeviceModel = "checking…"
    private var ingested = Set<String>()
    private var factQueue: [RecentActivity.Entry] = []
    private var factsBusy = false
    /// Je Fenster (App + Titel): schon gelesene Zeilen und wann zuletzt. Nur Neues geht ans Modell.
    private var readLines: [String: Set<Int>] = [:]
    private var lastExtract: [String: Date] = [:]
    private var factsToday = (day: Date.distantPast, count: 0)
    static let maxFactsPerDay = 150
    /// Hier steht nichts, was man sich merken sollte.
    static let skipApps: Set<String> = ["System Settings", "Systemeinstellungen", "Passwords", "Passwörter", "Keychain Access",
                                        "Schlüsselbundverwaltung", "1Password", "Bitwarden", "AttachBar", "Terminal", "Activity Monitor", "Finder"]
    private var saveTask: Task<Void, Never>?
    private var timer: Timer?
    private var unlockObserver: NSObjectProtocol?

    private static var fileURL: URL { AppSettings.supportDir.appendingPathComponent("memory.sealed") }

    var isOn: Bool { settings.assistantEnabled && settings.assistantUseMemory && !settings.isPaused }

    // MARK: Laden und Speichern

    func start(activity: ActivityWatcher) {
        load()
        unlockObserver = NotificationCenter.default.addObserver(forName: Keychain.didUnlock, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
        onDeviceModel = Self.onDeviceStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self, weak activity] _ in
            MainActor.assumeIsolated {
                guard let self, let activity else { return }
                self.ingest(activity.memory.entries)
            }
        }
        timer?.tolerance = 10
    }

    /// Diagnose: Anzahl je Art (keine Inhalte).
    static func stats() -> String {
        guard let data = try? Data(contentsOf: fileURL) else { return "no file" }
        guard let b64 = Keychain.get("memory-key"), let k = Data(base64Encoded: b64),
              let s = try? MemoryStore.open(data, key: SymmetricKey(data: k)) else { return "nicht lesbar" }
        let counts = Dictionary(grouping: s.items, by: \.kind).mapValues(\.count)
        let withVector = s.items.filter { $0.vector != nil }.count
        return "\(s.items.count) entries (" + MemoryItem.Kind.allCases.map { "\($0.label) \(counts[$0] ?? 0)" }.joined(separator: ", ")
            + "), \(withVector) with embedding, Apple model: \(onDeviceStatus())"
    }

    /// Diagnose: Qualität der Fakten (Quellen, Beinahe-Dubletten, Stichprobe). Nur lokal im Terminal.
    static func audit(sample: Int = 30) -> String {
        guard let data = try? Data(contentsOf: fileURL), let b64 = Keychain.get("memory-key"), let k = Data(base64Encoded: b64),
              let s = try? MemoryStore.open(data, key: SymmetricKey(data: k)) else { return "nicht lesbar" }
        let facts = s.items.filter { $0.kind == .fact }
        var cleaned = s
        let removed = cleaned.clean()
        let secrets = s.items.filter { ($0.kind == .fact || $0.kind == .sent) && MemoryQuality.isSecret($0.text) }.count
        var out = ["Fakten: \(facts.count), nach dem Aufräumen: \(cleaned.items.filter { $0.kind == .fact }.count) "
                   + "(\(removed) Einträge weg, davon \(secrets) mit Passwort, Code oder Kontodaten)"]
        let bySource = Dictionary(grouping: facts, by: \.source).mapValues(\.count).sorted { $0.value > $1.value }
        out.append("Quellen: \(bySource.count), Top 10:")
        for (src, n) in bySource.prefix(10) { out.append("  \(n)× \(src.prefix(70))") }
        // Beinahe-Dubletten: gleiche Quelle, Embedding-Ähnlichkeit oder viele gemeinsame Wörter
        var dup = 0
        var examples: [(String, String)] = []
        for (_, group) in Dictionary(grouping: facts, by: \.source) {
            let g = Array(group.prefix(200))
            var counted = Set<Int>()
            for i in 0..<g.count where !counted.contains(i) {
                for j in (i + 1)..<max(i + 1, g.count) where !counted.contains(j) {
                    if MemoryStore.nearDuplicate(g[i], g[j]) {
                        counted.insert(j); dup += 1
                        if examples.count < 6 { examples.append((g[i].text, g[j].text)) }
                    }
                }
            }
        }
        out.append("Beinahe-Dubletten (gleiche Quelle): \(dup)")
        for (a, b) in examples { out.append("  ≈ \(a.prefix(110))\n    \(b.prefix(110))") }
        let lens = facts.map { $0.text.split(separator: " ").count }.sorted()
        if !lens.isEmpty { out.append("Wörter je Fakt: Median \(lens[lens.count / 2]), max \(lens.last!)") }
        let perDay = Dictionary(grouping: facts) { Calendar.current.startOfDay(for: $0.created) }.mapValues(\.count)
        out.append("Neu je Tag: " + perDay.sorted { $0.key < $1.key }.map { "\($0.key.formatted(.dateTime.day().month())) \($0.value)" }.joined(separator: ", "))
        out.append("Stichprobe:")
        let shown = CommandLine.arguments.contains("--after") ? cleaned.items.filter { $0.kind == .fact } : facts
        for f in shown.shuffled().prefix(sample) where !MemoryQuality.isSecret(f.text) { out.append("  - [\(f.source.prefix(40))] \(f.text)") }
        if CommandLine.arguments.contains("--dropped") {
            let kept = Set(cleaned.items.map(\.id))
            let gone = facts.filter { !kept.contains($0.id) }
            out.append("Entfernt: \(gone.filter { MemoryQuality.keep($0.text) }.count) Dubletten, \(gone.filter { !MemoryQuality.keep($0.text) }.count) gefiltert. Stichprobe:")
            for f in facts.filter({ !kept.contains($0.id) && !MemoryQuality.isSecret($0.text) }).shuffled().prefix(sample) {
                out.append("  x \(MemoryQuality.keep(f.text) ? "dup" : "filt") [\(f.source.prefix(30))] \(f.text)")
            }
        }
        return out.joined(separator: "\n")
    }

    /// Bis die Datei gelesen ist, wird nichts gespeichert (sonst würde ein leeres Gedächtnis die Datei überschreiben).
    private var loaded = false

    /// Entschlüsseln und Aufräumen (Geheimnisse, Floskeln, Dubletten) laufen im Hintergrund, damit der Start nicht hängt.
    private func load() {
        // Schlüsselbund gesperrt (nach einem Update): erst laden, wenn der Zugriff erlaubt ist
        guard !loaded, let key = SealedStore.key() else { return }
        guard let data = try? Data(contentsOf: Self.fileURL) else { loaded = true; return }
        let days = settings.memoryRetentionDays
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> (MemoryStore, Int)? in
                guard var s = try? MemoryStore.open(data, key: key) else { return nil }
                let removed = s.clean()
                s.retentionDays = days
                s.prune()
                return (s, removed)
            }.value
            guard let self else { return }
            guard let (cleaned, removed) = result else {
                // Nicht lesbar (Schlüssel fehlt oder Datei beschädigt): beiseitelegen statt überschreiben
                let aside = Self.fileURL.deletingPathExtension().appendingPathExtension("unreadable")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: Self.fileURL, to: aside)
                self.loaded = true
                return
            }
            // Was in der Zwischenzeit dazukam, bleibt erhalten
            var merged = cleaned
            for item in self.store.items {
                if item.kind == .fact { merged.addFact(item) } else { merged.upsert(item) }
            }
            self.store = merged
            self.loaded = true
            if removed > 0 || !self.store.items.isEmpty { self.saveNow() }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        guard loaded, let key = SealedStore.key(), let data = try? store.sealed(key: key) else { return }
        try? FileManager.default.createDirectory(at: AppSettings.supportDir, withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
    }

    // MARK: Befüllen

    /// Neue Einträge aus dem Kurzzeitgedächtnis übernehmen (jeden nur einmal).
    func ingest(_ entries: [RecentActivity.Entry]) {
        guard isOn else { return }
        var changed = false
        for e in entries {
            let sig = "\(e.kind.rawValue)|\(e.app)|\(e.title)|\(e.at.timeIntervalSince1970)"
            guard ingested.insert(sig).inserted else { continue }
            for var item in MemoryBuilder.items(from: e) {
                item.vector = MemoryEmbedding.vector(item.text).map(MemoryStore.data)
                store.upsert(item)
                changed = true
            }
            if e.kind == .seen, let fresh = newText(of: e) { 
                factQueue.removeAll { $0.app == e.app && $0.title == e.title }
                factQueue.append(fresh)
            }
        }
        if ingested.count > 5000 { ingested.removeAll() }
        if factQueue.count > 20 { factQueue.removeFirst(factQueue.count - 20) }
        if changed {
            store.retentionDays = settings.memoryRetentionDays
            store.prune()
            scheduleSave()
        }
        extractFacts()
    }

    /// Nur die Zeilen eines Fensters, die das Modell noch nicht gelesen hat, frühestens alle 5 Minuten je Fenster
    /// und erst ab 200 neuen Zeichen. So wird ein offenes Fenster nicht bei jedem Blick neu verdichtet.
    private func newText(of e: RecentActivity.Entry) -> RecentActivity.Entry? {
        guard !Self.skipApps.contains(e.app) else { return nil }
        let window = e.app + "|" + e.title
        if let last = lastExtract[window], e.at.timeIntervalSince(last) < 300 { return nil }
        var seen = readLines[window] ?? []
        let lines = e.text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 3 }
        let fresh = lines.filter { !seen.contains($0.hashValue) }
        let text = fresh.joined(separator: "\n")
        guard text.count >= 200 else { return nil }
        for l in fresh { seen.insert(l.hashValue) }
        readLines[window] = seen
        lastExtract[window] = e.at
        if readLines.count > 300 { readLines.removeAll(); lastExtract.removeAll() }
        return RecentActivity.Entry(kind: .seen, app: e.app, title: e.title, text: text, at: e.at, url: e.url)
    }

    /// Vorschlag mit ⇥ übernommen: so schreibt die Person. Genutzte Gedächtnis-Einträge zählen als nützlich.
    func recordAccepted(text: String, completion: String, app: String, usedIDs: [UUID]) {
        guard isOn else { return }
        let tail = String(text.suffix(80)).trimmingCharacters(in: .whitespaces)
        store.upsert(MemoryItem(kind: .accepted, text: "\(tail)⟨\(completion.prefix(200))⟩", source: app))
        let lower = completion.lowercased()
        store.markUsed(usedIDs.filter { id in
            guard let i = store.items.first(where: { $0.id == id }) else { return false }
            return (!i.url.isEmpty && lower.contains(i.url.lowercased()))
                || !RecentActivity.keywords(i.text).isDisjoint(with: RecentActivity.keywords(completion))
        })
        scheduleSave()
    }

    /// Mit esc verworfen: so nicht (bleibt höchstens 30 Tage).
    func recordRejected(text: String, completion: String, app: String) {
        guard isOn, completion.count > 2 else { return }
        let tail = String(text.suffix(80)).trimmingCharacters(in: .whitespaces)
        store.upsert(MemoryItem(kind: .rejected, text: "\(tail)⟨\(completion.prefix(200))⟩", source: app))
        scheduleSave()
    }

    // MARK: Suchen

    struct Recall {
        let text: String
        let examples: String
        let ids: [UUID]
        let lexicon: String
    }

    func recall(for text: String, screen: String = "", app: String) -> Recall {
        let ownLinks = OwnLinks.promptText(for: text)
        guard isOn, !store.items.isEmpty else { return Recall(text: ownLinks, examples: "", ids: [], lexicon: "") }
        let query = AssistantText.tail(text, limit: 300) + " " + String(screen.suffix(200))
        let hits = store.search(query, queryVector: MemoryEmbedding.vector(AssistantText.tail(text, limit: 300)))
        // Eigene Wörter (aus gesendeten Nachrichten) für das Vervollständigen von Wortenden
        let lexicon = store.items.filter { $0.kind == .sent }.suffix(300).map(\.text).joined(separator: " ")
        return Recall(text: [ownLinks, MemoryStore.promptText(hits)].filter { !$0.isEmpty }.joined(separator: "\n"), examples: store.examples(for: text, app: app),
                      ids: hits.map(\.item.id), lexicon: lexicon)
    }

    // MARK: Ansicht in den Einstellungen

    func remove(_ id: UUID) { store.remove(id); saveNow() }

    func forgetAll() {
        loaded = true
        store.removeAll()
        ingested.removeAll()
        factQueue.removeAll()
        try? FileManager.default.removeItem(at: Self.fileURL)
    }

    func setRetention(_ days: Int) {
        store.retentionDays = days
        store.prune()
        saveNow()
    }

    // MARK: Fakten mit Apples Modell auf dem Gerät

    static func onDeviceStatus() -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "ready"
            case .unavailable(let reason): return "not ready (\(reason))"
            }
        }
        #endif
        return "not available"
    }

    /// Eine Seite nach der anderen, im Hintergrund. Nur dauerhafte, nützliche Fakten; nichts Sensibles.
    private func extractFacts() {
        #if canImport(FoundationModels)
        let today = Calendar.current.startOfDay(for: Date())
        if factsToday.day != today { factsToday = (today, 0) }
        guard #available(macOS 26.0, *), isOn, settings.memoryFacts, !factsBusy, let entry = factQueue.first,
              factsToday.count < Self.maxFactsPerDay,
              case .available = SystemLanguageModel.default.availability else { return }
        factQueue.removeFirst()
        factsBusy = true
        let source = entry.title.isEmpty ? entry.app : "\(entry.app) · \(entry.title)"
        let text = String(entry.text.suffix(2500))
        Task { [weak self] in
            let facts = (try? await Self.facts(from: text, source: source)) ?? []
            guard let self else { return }
            self.factsBusy = false
            guard self.isOn else { return }
            var added = 0
            for f in facts.prefix(5) {
                var item = MemoryItem(kind: .fact, text: f, source: source, at: entry.at)
                item.vector = MemoryEmbedding.vector(f).map(MemoryStore.data)
                if self.store.addFact(item) { added += 1 }
            }
            self.factsToday.count += added
            if added > 0 { self.store.prune(); self.scheduleSave() }
            self.extractFacts()
        }
        #endif
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    static func facts(from text: String, source: String) async throws -> [String] {
        let session = LanguageModelSession(instructions: """
        Du verdichtest, was eine Person auf ihrem Bildschirm gesehen hat, zu Fakten für ihr persönliches Gedächtnis. \
        Nur Dinge, die in den nächsten Wochen beim Schreiben helfen: Absprachen, Termine, Fristen, Namen und Rollen von \
        Kontakten, Projekte, Firmen, Zahlen, Links. Jeder Fakt nennt mindestens einen Namen, ein Datum, eine Zahl oder \
        einen Link und sagt, worum es geht (nicht "Treffen geplant", sondern "Treffen mit Anna Weber am 22.12. um 14:30"). \
        Niemals: Passwörter, Codes, PINs, Zugangsdaten, Kontonummern, Gesundheits- oder Finanzdaten, Intimes, \
        Beleidigungen. Keine Bedienelemente oder Hinweise der App ("Datei gespeichert", "Link freigegeben"). \
        Daten ohne Jahr gehören zum nächsten passenden Datum ab heute. Schreibe jede Aussage eigenständig \
        verständlich, mit Namen statt "er/sie". Antworte mit 0 bis 5 Zeilen, jede beginnt mit "- " und hat \
        höchstens 20 Wörter. Steht nichts Bleibendes drin, antworte nur mit "-".
        """)
        let today = Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Locale(identifier: "de_DE")))
        let r = try await session.respond(to: "Heute: \(today)\nQuelle: \(source)\n\n\(text)")
        return r.content.split(separator: "\n").compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("- ") else { return nil }
            let fact = String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            // Das kleine Modell schreibt manchmal das Beispiel aus der Anweisung ab: nie speichern
            guard !fact.contains("Anna Weber"), !fact.contains("22.12. um 14:30") else { return nil }
            return fact.count >= 8 && fact.split(separator: " ").count <= 30 ? fact : nil
        }
    }
    #endif
}
