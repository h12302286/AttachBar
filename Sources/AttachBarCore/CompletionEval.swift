import Foundation

/// Testfälle für die Vervollständigung (Tests/eval/completions.json) und ihre Bewertung.
public struct CompletionEvalFile: Decodable {
    public struct Event: Decodable {
        public let title: String
        public let start: Date
        public let end: Date
        public let allDay: Bool?
        public let calendar: String?
        public let location: String?
    }
    /// Etwas, das die Person vor ein paar Minuten gesehen oder geschrieben hat (Kurzzeitgedächtnis).
    public struct Recent: Decodable {
        public let app: String
        public let title: String?
        public let text: String
        public let minutesAgo: Double?
        public let wrote: Bool?
        public let url: String?
        /// "copied" (Zwischenablage), "tab" (offener Tab im Hintergrund), "file" (zuletzt benutzte Datei)
        public let kind: String?
    }
    /// Eintrag im Langzeitgedächtnis eines Falls.
    public struct Memory: Decodable {
        public let kind: String
        public let text: String
        public let url: String?
        public let source: String?
        public let daysAgo: Double?
        public let seen: Int?
    }
    /// Kontakt im Adressbuch der Testperson (wie Kontakte-App und Mail-Verlauf in der App).
    public struct Contact: Decodable {
        public let name: String
        public let email: String?
        public let phone: String?
        public let company: String?
    }
    public struct Case: Decodable {
        public let cat: String
        public let memory: [Memory]?
        /// nil = Vervollständigung, "reply" = Chat-Antwort (Verlauf in screen), "mail" = Mail-Entwurf (before/after)
        public let mode: String?
        public let before: String?
        /// Beschriftung des Eingabefelds ("Web address (URL)")
        public let field: String?
        /// App, in der getippt wird ("Microsoft Outlook" = Mail-Stil); sonst Chat
        public let app: String?
        public let after: String?
        public let recent: [Recent]?
        public let text: String
        public let screen: String?
        public let any: [String]?
        public let all: [String]?
        public let none: [String]?
        public let empty: Bool?
        public let noDigits: Bool?
        public let startsWith: String?
        public let maxWords: Int?
        public let casual: Bool?

        /// nil = bestanden, sonst der Grund.
        public func failure(_ completion: String?) -> String? {
            let c = completion ?? ""
            let lower = c.lowercased()
            if empty == true { return c.isEmpty ? nil : "should be empty" }
            if noDigits == true, c.rangeOfCharacter(from: .decimalDigits) != nil { return "made-up number" }
            if let none, let bad = none.first(where: { lower.contains($0.lowercased()) }) { return "contains \"\(bad)\"" }
            if let all, let miss = all.first(where: { !lower.contains($0.lowercased()) }) {
                return c.isEmpty ? "no suggestion" : "missing \"\(miss)\""
            }
            if let any, !any.contains(where: { lower.contains($0.lowercased()) }) {
                return c.isEmpty ? "no suggestion" : "expected one of \(any.prefix(4))"
            }
            if let startsWith, !lower.hasPrefix(startsWith.lowercased()) {
                return c.isEmpty ? "no suggestion" : "wrong word ending (expected \"\(startsWith)\")"
            }
            let words = c.split(whereSeparator: \.isWhitespace).count
            if words > (maxWords ?? 15) { return "too long (\(words) words)" }
            // Locker geschrieben (alles klein, ohne Satzzeichen): Vorschlag ohne Punkt am Ende
            let isCasual = casual ?? (mode == nil && text == text.lowercased() && !text.contains("."))
            if isCasual, c.hasSuffix(".") { return "period at the end, text is written casually" }
            if maxWords != nil, casual == true || any == nil, c.isEmpty, noDigits != true { return "no suggestion" }
            return nil
        }
    }
    public let now: Date
    public let events: [Event]
    public let contacts: [Contact]?
    public let cases: [Case]

    /// Adressbuch aus den Kontakten der Datei (für "Name: " -> Adresse ohne Modell).
    public var addressBook: AddressBook {
        AddressBook((contacts ?? []).compactMap { c in c.email.map { AddressBook.Entry(name: c.name, email: $0, inContacts: true) } })
    }

    /// Kontakte zu Namen im Text, wie ContactsSource.search in der App (Vor- oder Nachname passt).
    public func contactSnippets(names: [String]) -> [AssistantSnippet] {
        let wanted = Set(names.map { KeywordIntentClassifier.normalize($0) })
        var out: [AssistantSnippet] = []
        for (i, c) in (contacts ?? []).enumerated() {
            let parts = c.name.split(separator: " ").map { KeywordIntentClassifier.normalize(String($0)) }
            let hits = parts.filter { wanted.contains($0) }.count
            guard hits > 0 else { continue }
            var details: [String] = []
            if let f = c.company { details.append("Firma: \(f)") }
            if let m = c.email { details.append("E-Mail: \(m)") }
            if let p = c.phone { details.append("Telefon: \(p)") }
            out.append(AssistantSnippet(id: "c\(i)", kind: .contact, title: c.name, text: details.joined(separator: "\n"), score: Double(hits) * 1.5))
        }
        return Array(out.sorted { $0.score > $1.score }.prefix(3))
    }

    public static func load(_ url: URL) throws -> CompletionEvalFile {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(CompletionEvalFile.self, from: Data(contentsOf: url))
    }

    /// Langzeitgedächtnis eines Falls: Treffer zum Text (wie in der App) und Stil-Beispiele.
    public func recall(_ c: Case, query: String) -> (text: String, examples: String) {
        var store = MemoryStore()
        for m in c.memory ?? [] {
            var item = MemoryItem(kind: MemoryItem.Kind(rawValue: m.kind) ?? .fact, text: m.text, source: m.source ?? "",
                                  url: m.url ?? "", at: now.addingTimeInterval(-(m.daysAgo ?? 3) * 86400))
            item.vector = MemoryEmbedding.vector(m.text).map(MemoryStore.data)
            store.upsert(item)
            for _ in 1..<max(1, m.seen ?? 1) { store.upsert(item) }
        }
        guard !store.items.isEmpty else { return ("", "") }
        let hits = store.search(query, queryVector: MemoryEmbedding.vector(query), now: now)
        return (MemoryStore.promptText(hits, now: now), store.examples(for: query, app: "WhatsApp"))
    }

    /// Kurzzeitgedächtnis eines Falls als Kontextblock (wie in der App).
    public func recentText(_ c: Case, app: String = "WhatsApp") -> String {
        var m = RecentActivity()
        for r in c.recent ?? [] {
            let at = now.addingTimeInterval(-(r.minutesAgo ?? 3) * 60)
            switch r.kind {
            case "tab": m.tabs.append(.init(browser: r.app, title: r.title ?? "", url: r.url ?? ""))
            case "file": m.files.append(.init(name: r.title ?? r.text, folder: r.text, used: at))
            default:
                m.add(.init(kind: r.kind == "copied" ? .copied : r.wrote == true ? .wrote : .seen, app: r.app,
                            title: r.title ?? "", text: r.text, at: at, url: r.url ?? ""))
            }
        }
        return m.promptText(for: c.text, app: app, window: "", now: now)
    }

    public var agendaEvents: [AgendaEvent] {
        events.map { AgendaEvent(title: $0.title, start: $0.start, end: $0.end, allDay: $0.allDay ?? false,
                                 calendar: $0.calendar ?? "", location: $0.location ?? "") }
    }
}
