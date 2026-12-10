import Foundation
import CryptoKit
import NaturalLanguage

/// Ein Eintrag im Langzeitgedächtnis. Gespeichert werden verdichtete Aussagen, kein Bildschirm-Rohtext.
public struct MemoryItem: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case link       // Seite oder geteilter Link: Titel und Adresse
        case sent       // eigene abgeschickte Nachricht (Fakten und Stil der Person)
        case fact       // vom Modell auf dem Gerät erkannte Aussage ("Anna bietet Coffee Chat in KW 51 an")
        case accepted   // angenommener Vorschlag: so schreibt die Person
        case rejected   // abgelehnter Vorschlag: so nicht

        public var label: String {
            switch self {
            case .link: return "Link"
            case .sent: return "Sent"
            case .fact: return "Fact"
            case .accepted: return "Accepted"
            case .rejected: return "Rejected"
            }
        }
    }

    public var id: UUID
    public var kind: Kind
    public var text: String
    public var source: String
    public var url: String
    public var created: Date
    public var lastSeen: Date
    public var seenCount: Int
    public var used: Int
    /// Satz-Embedding (auf dem Gerät berechnet), als Float32-Bytes.
    public var vector: Data?

    public init(kind: Kind, text: String, source: String = "", url: String = "", at: Date = Date(), vector: Data? = nil) {
        id = UUID(); self.kind = kind; self.text = text; self.source = source; self.url = url
        created = at; lastSeen = at; seenCount = 1; used = 0; self.vector = vector
    }

    /// Gleiche Sache = gleicher Schlüssel (Link nach Adresse, sonst nach normalisiertem Text).
    public var key: String {
        if kind == .link, !url.isEmpty { return "link:" + url.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        let norm = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        return kind.rawValue + ":" + norm
    }
}

/// Das Gedächtnis einer Person: lokal, verschlüsselt, durchsuchbar nach Stichworten, Bedeutung und Aktualität.
public struct MemoryStore: Codable, Sendable {
    public private(set) var items: [MemoryItem] = []
    public var retentionDays: Int = 90
    public static let maxItems = 4000
    /// Fakten dürfen Links, eigene Nachrichten und Rückmeldungen nicht verdrängen.
    public static let maxFacts = 2000
    /// Merkmale je Fakt für den Dublettenvergleich (nur im Speicher, wird nicht gespeichert).
    private var features: [UUID: Features] = [:]
    enum CodingKeys: String, CodingKey { case items, retentionDays }

    struct Features {
        let numbers: Set<String>
        let keywords: Set<String>
        let vector: [Float]?
        init(_ i: MemoryItem) {
            numbers = Set(i.text.split(whereSeparator: { !$0.isNumber }).map(String.init))
            keywords = RecentActivity.keywords(i.text)
            vector = i.vector.map(MemoryStore.floats)
        }
    }
    private mutating func feature(_ i: Int) -> Features {
        if let f = features[items[i].id] { return f }
        let f = Features(items[i]); features[items[i].id] = f
        return f
    }

    public init(items: [MemoryItem] = [], retentionDays: Int = 90) {
        self.items = items
        self.retentionDays = retentionDays
    }

    // MARK: Schreiben

    /// Neu oder bekannt: Bekanntes wird aufgefrischt (zuletzt gesehen, wie oft).
    @discardableResult
    public mutating func upsert(_ item: MemoryItem) -> UUID {
        let k = item.key
        if let i = items.firstIndex(where: { $0.key == k }) {
            items[i].lastSeen = max(items[i].lastSeen, item.lastSeen)
            items[i].seenCount += 1
            if items[i].vector == nil { items[i].vector = item.vector }
            if items[i].kind == .link, item.text.count > items[i].text.count { items[i].text = item.text }
            return items[i].id
        }
        items.append(item)
        return item.id
    }

    /// Neuer Fakt: fällt weg, wenn er geheim oder inhaltsleer ist; sagt er fast dasselbe wie ein bekannter Fakt,
    /// wird der bekannte aufgefrischt (und der genauere Wortlaut behalten). Gibt zurück, ob etwas neu dazukam.
    @discardableResult
    public mutating func addFact(_ item: MemoryItem) -> Bool {
        guard item.kind == .fact, MemoryQuality.keep(item.text) else { return false }
        // Gleiche Quelle zuerst, dann die neuesten 600 Fakten überhaupt
        let candidates = items.indices.filter { items[$0].kind == .fact }
        let sameSource = candidates.filter { items[$0].source == item.source }
        let new = Features(item)
        for i in (sameSource + candidates.suffix(600)) where Self.nearDuplicate(feature(i), new) {
            items[i].lastSeen = max(items[i].lastSeen, item.lastSeen)
            items[i].seenCount += 1
            if MemoryQuality.detail(item.text) > MemoryQuality.detail(items[i].text) {
                items[i].text = item.text
                items[i].vector = item.vector ?? items[i].vector
                features[items[i].id] = nil
            }
            return false
        }
        upsert(item)
        return true
    }

    /// Entfernt Geheimnisse, inhaltsleere Fakten und Beinahe-Dubletten (auch aus älteren Versionen). Gibt die Zahl
    /// der entfernten Einträge zurück.
    @discardableResult
    public mutating func clean() -> Int {
        let before = items.count
        items.removeAll { ($0.kind == .fact || $0.kind == .sent) && MemoryQuality.isSecret($0.text) }
        let facts = items.filter { $0.kind == .fact }
        items.removeAll { $0.kind == .fact }
        features.removeAll()
        for f in facts { addFact(f) }
        items.sort { $0.created < $1.created }
        return before - items.count
    }

    public mutating func markUsed(_ ids: [UUID]) {
        for id in ids { if let i = items.firstIndex(where: { $0.id == id }) { items[i].used += 1 } }
    }

    public mutating func remove(_ id: UUID) { items.removeAll { $0.id == id } }
    public mutating func removeAll() { items.removeAll() }

    /// Altes vergessen. Was in angenommenen Vorschlägen half, bleibt doppelt so lange.
    public mutating func prune(now: Date = Date()) {
        let limit = TimeInterval(retentionDays) * 86400
        items.removeAll { item in
            let age = now.timeIntervalSince(item.lastSeen)
            let keep = item.used > 0 ? limit * 2 : (item.kind == .rejected ? min(limit, 30 * 86400) : limit)
            return age > keep
        }
        let factCount = items.filter { $0.kind == .fact }.count
        if factCount > Self.maxFacts {
            let drop = Set(items.filter { $0.kind == .fact }.map { ($0.id, value($0, now)) }
                .sorted { $0.1 < $1.1 }.prefix(factCount - Self.maxFacts).map(\.0))
            items.removeAll { drop.contains($0.id) }
        }
        if items.count > Self.maxItems {
            // Am wenigsten wertvolle zuerst: selten, ungenutzt, alt
            let ranked = items.map { ($0, value($0, now)) }.sorted { $0.1 > $1.1 }.map(\.0)
            items = ranked
            items.removeLast(items.count - Self.maxItems)
            items.sort { $0.created < $1.created }
        }
    }

    private func value(_ i: MemoryItem, _ now: Date) -> Double {
        let days = now.timeIntervalSince(i.lastSeen) / 86400
        return log(1 + Double(i.seenCount) + 3 * Double(i.used)) - days / 30
    }

    // MARK: Suchen

    public struct Hit: Sendable { public let item: MemoryItem; public let score: Double }

    /// Beste Treffer zum Satz: gemeinsame Stichworte, ähnliche Bedeutung (Embedding), Aktualität, Häufigkeit.
    /// `queryVector`: Embedding des Satzes in derselben Sprache wie die gespeicherten Vektoren (sonst nil).
    public func search(_ query: String, queryVector: [Float]? = nil, kinds: Set<MemoryItem.Kind> = [.link, .sent, .fact],
                       now: Date = Date(), limit: Int = 6) -> [Hit] {
        let words = Self.expand(RecentActivity.keywords(query))
        guard !words.isEmpty || queryVector != nil else { return [] }
        var hits: [Hit] = []
        for item in items where kinds.contains(item.kind) {
            let overlap = words.intersection(Self.expand(RecentActivity.keywords(item.text + " " + item.url))).count
            var semantic = 0.0
            if let q = queryVector, let v = item.vector.map(Self.floats), v.count == q.count {
                semantic = Double(Self.cosine(q, v))
            }
            // Ohne gemeinsames Stichwort nur bei klar ähnlicher Bedeutung
            guard overlap > 0 || semantic > 0.4 else { continue }
            let days = now.timeIntervalSince(item.lastSeen) / 86400
            let score = Double(overlap) * 1.0 + max(0, semantic - 0.2) * 2
                + 0.3 * log(1 + Double(item.seenCount) + 3 * Double(item.used)) + 0.5 * exp(-days / 14)
            hits.append(Hit(item: item, score: score))
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    /// Kontextblock fürs Modell, mit Alter und Quelle.
    public static func promptText(_ hits: [Hit], now: Date = Date(), budget: Int = 1400) -> String {
        var out: [String] = []
        var total = 0
        for h in hits {
            let i = h.item
            var line = "- \(i.kind.label), \(ago(now.timeIntervalSince(i.lastSeen)))"
            if i.seenCount > 2 { line += ", \(i.seenCount)× gesehen" }
            if !i.source.isEmpty { line += " · \(String(i.source.prefix(60)))" }
            line += ": \(String(i.text.prefix(300)))"
            if !i.url.isEmpty, !i.text.contains(i.url) { line += " · URL: \(String(i.url.prefix(200)))" }
            if total + line.count > budget { continue }
            out.append(line)
            total += line.count + 1
        }
        return out.joined(separator: "\n")
    }

    /// Frühere angenommene (und abgelehnte) Vorschläge in ähnlicher Lage, als Stil-Beispiele.
    public func examples(for text: String, app: String, limit: Int = 3) -> String {
        let words = RecentActivity.keywords(AssistantText.tail(text, limit: 120))
        let tailWords = Set(text.lowercased().split(separator: " ").suffix(3).map(String.init))
        let scored = items.filter { $0.kind == .accepted || $0.kind == .rejected }.map { i -> (MemoryItem, Int) in
            let parts = Set(i.text.lowercased().split(separator: " ").map(String.init))
            let s = words.intersection(RecentActivity.keywords(i.text)).count * 2 + tailWords.intersection(parts).count
                + (i.source == app ? 1 : 0)
            return (i, s)
        }.filter { $0.1 >= 2 }.sorted { $0.1 > $1.1 }.prefix(limit)
        return scored.map { "- \($0.0.kind == .accepted ? "angenommen" : "abgelehnt"): \($0.0.text)" }.joined(separator: "\n")
    }

    /// Gleichbedeutende Wörter für häufige Anliegen (de/en), damit "Termin buchen" den Calendly-Link findet.
    static let synonymGroups: [Set<String>] = [
        ["termin", "termine", "meeting", "calendly", "buchen", "book", "booking", "call", "slot", "verfügbar", "verfugbar", "cal.com", "kalender"],
        ["deck", "slides", "präsentation", "prasentation", "pitch", "pitchdeck", "presentation", "folien"],
        ["adresse", "address", "straße", "strasse", "anschrift", "büro", "buro", "office", "location", "standort"],
        ["nummer", "telefon", "telefonnummer", "phone", "handy", "mobil", "whatsapp"],
        ["lebenslauf", "resume", "curriculum", "vitae", "bewerbung"],
        ["linkedin", "profil", "profile"],
        ["rechnung", "invoice", "angebot", "quote"],
        ["vertrag", "contract", "termsheet", "term", "sheet"],
        ["memo", "notiz", "notes", "dokument", "document", "datei"],
    ]

    static func expand(_ words: Set<String>) -> Set<String> {
        var out = words
        for g in synonymGroups where !g.isDisjoint(with: words) { out.insert("≈" + (g.sorted().first ?? "")) }
        return out
    }

    static func ago(_ s: TimeInterval) -> String {
        let h = Int(s / 3600)
        if h < 1 { return "vor kurzem" }
        if h < 24 { return "vor \(h) Std." }
        let d = h / 24
        return d == 1 ? "gestern" : "vor \(d) Tagen"
    }

    /// Zwei Einträge sagen fast dasselbe: gleiche Sprache und sehr ähnliches Embedding, oder fast gleiche Stichworte.
    public static func nearDuplicate(_ a: MemoryItem, _ b: MemoryItem) -> Bool {
        nearDuplicate(Features(a), Features(b))
    }

    static func nearDuplicate(_ a: Features, _ b: Features) -> Bool {
        // Andere Zahlen (Datum, Uhrzeit, Betrag) heißt andere Aussage, auch bei gleichem Wortlaut
        guard a.numbers == b.numbers || a.numbers.isEmpty || b.numbers.isEmpty else { return false }
        let ka = a.keywords, kb = b.keywords
        if !ka.isEmpty, !kb.isEmpty {
            let shared = Double(ka.intersection(kb).count)
            // Fast gleiche Stichworte, oder der eine ist ganz im anderen enthalten ("Termin am Mi 16.12." ⊂ "… bestätigt")
            if shared / Double(ka.union(kb).count) >= 0.75 || shared / Double(min(ka.count, kb.count)) >= 0.9 && min(ka.count, kb.count) >= 3 {
                return true
            }
        }
        if let va = a.vector, let vb = b.vector, va.count == vb.count, cosine(va, vb) > 0.93 { return true }
        return false
    }

    // MARK: Vektoren

    public static func data(_ v: [Float]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }
    public static func floats(_ d: Data) -> [Float] {
        d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<min(a.count, b.count) { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 0
    }

    // MARK: Verschlüsselt speichern (AES-GCM, 256 Bit)

    public func sealed(key: SymmetricKey) throws -> Data {
        let json = try JSONEncoder().encode(self)
        guard let combined = try AES.GCM.seal(json, using: key).combined else { throw CocoaError(.coderInvalidValue) }
        return combined
    }

    public static func open(_ data: Data, key: SymmetricKey) throws -> MemoryStore {
        let box = try AES.GCM.SealedBox(combined: data)
        return try JSONDecoder().decode(MemoryStore.self, from: AES.GCM.open(box, using: key))
    }
}

/// Satz-Embeddings auf dem Gerät (NaturalLanguage), je Sprache. Deutsch und Englisch haben verschiedene Räume,
/// darum wird immer das Embedding der erkannten Sprache genommen und nur Gleiches verglichen.
public enum MemoryEmbedding {
    public static func language(_ text: String) -> NLLanguage {
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.german, .english]
        r.processString(text)
        return r.dominantLanguage ?? .german
    }

    /// Vektor der erkannten Sprache (Deutsch 640, Englisch 512 Werte: verschiedene Längen werden nie verglichen).
    /// Gemessen: schwaches Signal (verwandt ~0,2 bis 0,35, fremd ~0,05 bis 0,2), darum nur ein Bonus bei der Suche.
    public static func vector(_ text: String) -> [Float]? {
        guard let e = NLEmbedding.sentenceEmbedding(for: language(text)),
              let v = e.vector(for: String(text.prefix(500))) else { return nil }
        return v.map(Float.init)
    }
}

/// Macht aus dem Kurzzeitgedächtnis dauerhafte Einträge, ohne Modell: Links (Seiten, geteilte und kopierte
/// Adressen) und eigene gesendete Nachrichten. Private Fenster, Suchseiten und Anmeldeseiten werden übersprungen.
public enum MemoryBuilder {
    static let skipHosts = ["google.com/search", "bing.com/search", "duckduckgo.com/?", "accounts.google", "login.",
                            "signin", "auth.", "/oauth", "bank", "paypal.com", "localhost", "127.0.0.1"]
    static let privateMarks = ["private browsing", "privates surfen", "inkognito", "incognito"]

    public static func items(from e: RecentActivity.Entry) -> [MemoryItem] {
        let titleLower = e.title.lowercased()
        if privateMarks.contains(where: { titleLower.contains($0) }) { return [] }
        let source = e.title.isEmpty || e.title == e.app ? e.app : "\(e.app) · \(e.title)"
        var out: [MemoryItem] = []
        switch e.kind {
        case .seen:
            if isUseful(e.url) {
                out.append(MemoryItem(kind: .link, text: e.title.isEmpty ? e.url : e.title, source: e.app, url: e.url, at: e.at))
            }
            // In Chats und Mails geteilte Links (mit der Zeile, in der sie standen)
            for (url, line) in links(in: e.text) where isUseful(url) && url != e.url {
                out.append(MemoryItem(kind: .link, text: String(line.prefix(160)), source: source, url: url, at: e.at))
            }
        case .wrote:
            let t = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 8, !MemoryQuality.isSecret(t) { out.append(MemoryItem(kind: .sent, text: String(t.prefix(400)), source: source, at: e.at)) }
            for (url, _) in links(in: t) where isUseful(url) {
                out.append(MemoryItem(kind: .link, text: "selbst geschickt: " + String(t.prefix(120)), source: source, url: url, at: e.at))
            }
        case .copied:
            if isUseful(e.url) { out.append(MemoryItem(kind: .link, text: "kopiert", source: e.app, url: e.url, at: e.at)) }
        }
        return out
    }

    static func isUseful(_ url: String) -> Bool {
        let u = url.lowercased()
        guard u.hasPrefix("http"), u.count < 400 else { return false }
        return !skipHosts.contains { u.contains($0) }
    }

    /// URLs im Text mit der Zeile, in der sie stehen.
    static func links(in text: String) -> [(String, String)] {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var out: [(String, String)] = []
        for line in text.split(separator: "\n") {
            let s = String(line)
            for m in d.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                if let url = m.url?.absoluteString, url.hasPrefix("http") { out.append((url, s)) }
            }
        }
        return out
    }
}

/// Was ins Gedächtnis darf. Das Modell auf dem Gerät soll Geheimnisse weglassen, tut es aber nicht immer;
/// darum prüft der Code noch einmal, bevor etwas gespeichert wird.
public enum MemoryQuality {
    static let secretWords = ["passwort", "password", "kennwort", "passcode", "zugangscode", "zugangsdaten", "pin:", "pin-code",
                              "pin code", " tan", "iban", "bic:", "kontonummer", "kreditkarte", "credit card", "cvv", "cvc",
                              "api key", "api-key", "apikey", "token:", "secret", "einmalcode", "einmal-code", "bestätigungscode",
                              "verification code", "sicherheitscode", "security code", "login code", "anmeldecode", "2fa", "otp",
                              "recovery code", "wiederherstellungscode", "seed phrase", "private key"]

    /// Passwörter, Codes, Kontodaten.
    public static func isSecret(_ text: String) -> Bool {
        let t = " " + text.lowercased()
        if secretWords.contains(where: { t.contains($0) }) { return true }
        // IBAN und lange Ziffernfolgen (Konto- und Kartennummern)
        if text.range(of: "\\b[A-Z]{2}\\d{2}(?:\\s?[A-Z0-9]{4}){3,7}", options: .regularExpression) != nil { return true }
        if text.replacingOccurrences(of: " ", with: "").range(of: "\\d{12,}", options: .regularExpression) != nil { return true }
        return false
    }

    /// Bildschirm-Floskeln ohne Wissen ("Datei wurde gespeichert", "Keine weiteren Informationen").
    static let junk = ["keine weiteren informationen", "keine informationen", "nichts bleibendes", "datei wurde",
                       "wurde gespeichert", "zwischenspeicher", "für alle mit zugang", "link ist für alle", "freigegeben",
                       "bis zum update", "update-abschluss", "nicht verfügbar sein", "tägliche limit", "täglichen limit",
                       "einladung für teilnehmer erforderlich", "no further information", "not available", "gespeichert",
                       "wiederhergestellt", "heruntergeladen", "ordner:", "unread", "ungelesen", "neue nachricht erhalten",
                       "keine weiteren", "edit panel", "ist eine erweiterung"]

    public static func keep(_ text: String) -> Bool {
        let t = text.lowercased()
        let words = t.split(separator: " ").count
        guard words >= 3, words <= 30, !isSecret(text), !junk.contains(where: { t.contains($0) }) else { return false }
        return detail(text) > 0
    }

    /// Wie konkret: Zahlen/Daten, Links, Namen von Personen, Orten, Firmen. 0 heißt: nichts Greifbares.
    public static func detail(_ text: String) -> Int {
        var score = 0
        if text.contains(where: \.isNumber) { score += 1 }
        if text.contains("http") || text.range(of: "\\b[a-z0-9-]+\\.(com|de|io|ai|org|net|vc|at|ch|so|co)\\b", options: .regularExpression) != nil { score += 1 }
        score += names(in: text)
        return score
    }

    static func names(in text: String) -> Int {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var n = 0
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, _ in
            if tag == .personalName || tag == .placeName || tag == .organizationName { n += 1 }
            return true
        }
        // Eigennamen, die der Tagger nicht kennt: Wörter mit Großbuchstaben mitten im Wort oder Bindestrich-Namen
        // ("Tech Summit", "Jean-Paul", "nordlicht" fällt hier raus, steht aber meist mit Ort oder Datum)
        // Abkürzungen ("VC", "LMU", "TUM") zählen auch
        if n == 0, text.split(whereSeparator: { $0 == " " || $0 == "," }).dropFirst().contains(where: { w in
            (w.count > 2 && w.dropFirst().contains(where: \.isUppercase) && w.contains(where: \.isLowercase))
                || (2...6).contains(w.count) && w.allSatisfy(\.isUppercase)
        }) { n = 1 }
        return n
    }
}
