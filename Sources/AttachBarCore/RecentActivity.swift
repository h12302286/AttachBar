import Foundation

/// Kurzzeitgedächtnis: was die Person in den letzten Minuten gesehen (Fenster, Seiten, Chats) und selbst
/// geschickt hat. Lebt nur im Arbeitsspeicher, wird nach `maxAge` vergessen und beim Sperren gelöscht.
/// Damit versteht die Vervollständigung Bezüge wie "mein Limit ist bei", "das Hotel in Köln ist vom"
/// oder "hab Jonas gesagt, dass wir uns bis", auch wenn die Quelle gerade nicht auf dem Bildschirm ist.
public struct RecentActivity: Sendable {
    public enum Kind: String, Sendable { case seen, wrote, copied }

    /// Offener Browser-Tab (auch im Hintergrund) und zuletzt benutzte Datei: nur Titel/Adresse bzw. Name/Ort.
    public struct Tab: Equatable, Sendable {
        public let browser: String, title: String, url: String
        public init(browser: String, title: String, url: String) { self.browser = browser; self.title = title; self.url = url }
    }
    public struct FileItem: Equatable, Sendable {
        public let name: String, folder: String, used: Date
        public init(name: String, folder: String, used: Date) { self.name = name; self.folder = folder; self.used = used }
    }
    public var tabs: [Tab] = []
    public var files: [FileItem] = []

    public struct Entry: Equatable, Sendable {
        public let kind: Kind
        public let app: String
        public let title: String
        public var text: String
        public var at: Date
        /// Adresse der Seite (Browser-Tabs), sonst leer.
        public var url: String

        public init(kind: Kind, app: String, title: String, text: String, at: Date, url: String = "") {
            self.kind = kind; self.app = app; self.title = title; self.text = text; self.at = at; self.url = url
        }
    }

    public private(set) var entries: [Entry] = []
    public let maxAge: TimeInterval
    public let maxEntries: Int

    public init(maxAge: TimeInterval = 20 * 60, maxEntries: Int = 40) {
        self.maxAge = maxAge
        self.maxEntries = maxEntries
    }

    /// Gleiches Fenster (App + Titel) wird aktualisiert statt doppelt gespeichert.
    public mutating func add(_ e: Entry) {
        let text = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 || e.kind == .seen && !e.title.isEmpty else { return }
        if e.kind == .copied { entries.removeAll { $0.kind == .copied && $0.text == text } }
        var e = e
        e.text = String(text.prefix(e.kind == .seen ? 3000 : 1000))
        if e.kind == .seen, let i = entries.firstIndex(where: { $0.kind == .seen && $0.app == e.app && $0.title == e.title }) {
            entries.remove(at: i)
        }
        if e.kind == .wrote, entries.last.map({ $0.kind == .wrote && $0.text == e.text }) == true { return }
        entries.append(e)
        prune(now: e.at)
    }

    public mutating func prune(now: Date = Date()) {
        entries.removeAll { now.timeIntervalSince($0.at) > maxAge }
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
    }

    public mutating func clear() { entries.removeAll(); tabs.removeAll(); files.removeAll() }

    /// Kontextblock für das Modell: zuerst, was inhaltlich zum Satz passt, dann das Neueste. Das aktuelle
    /// Fenster fehlt (steht schon unter "Bildschirm"). Ausgabe chronologisch, mit "vor X Min.".
    public func promptText(for text: String, app: String, window: String, now: Date = Date(), limit: Int = 2400) -> String {
        let live = entries.filter { now.timeIntervalSince($0.at) <= maxAge && !($0.kind == .seen && $0.app == app && $0.title == window) }
        guard !live.isEmpty || !tabs.isEmpty || !files.isEmpty else { return "" }
        let words = Self.keywords(AssistantText.tail(text, limit: 400))
        func relevance(_ e: Entry) -> Int {
            let hay = Self.keywords(e.title + " " + e.text + " " + e.url)
            return words.intersection(hay).count
        }
        // Nur wenn der Satz nach etwas zum Einfügen klingt ("hier der Link:", "anbei", "schick dir")
        let tail = String(text.suffix(80)).lowercased()
        let wantsPaste = text.hasSuffix(":") || ["link", "hier", "anbei", "url", "here", "schick", "send", "adresse", "nummer"]
            .contains { tail.contains($0) }
        let ranked = live.enumerated().sorted { a, b in
            let ra = relevance(a.element), rb = relevance(b.element)
            return ra != rb ? ra > rb : a.offset > b.offset
        }
        var picked: [(Int, String)] = []
        var total = 0
        var unrelated = 0
        for (i, e) in ranked {
            let r = relevance(e)
            // Unpassendes nur als kurze Spur (die neuesten paar), damit es nicht in fremde Sätze rutscht
            // Frisch Kopiertes ist fast immer gemeint ("hier der Link:"), auch ohne gemeinsame Wörter
            let freshCopy = e.kind == .copied && now.timeIntervalSince(e.at) < 600 && wantsPaste
            if r == 0 && !freshCopy { unrelated += 1; if unrelated > 4 { continue } }
            let budget = r > 0 ? 900 : (freshCopy ? 400 : e.kind == .wrote ? 160 : 0)
            let body = budget == 0 ? "" : Self.excerpt(e.text, words: words, budget: budget)
            let head = "- vor \(Self.ago(now.timeIntervalSince(e.at))) · " +
                (e.kind == .wrote ? "selbst geschrieben in \(e.app)" : e.kind == .copied ? "in die Zwischenablage kopiert (\(e.app))" : e.app) +
                (e.title.isEmpty ? "" : " · \(String(e.title.prefix(90)))") +
                (e.url.isEmpty ? "" : " · URL: \(String(e.url.prefix(200)))")
            let line = head + (body.isEmpty ? "" : ": " + body)
            if total + line.count > limit { continue }
            picked.append((i, line))
            total += line.count + 1
        }
        var out = picked.sorted { $0.0 < $1.0 }.map(\.1)
        // Passende offene Tabs und zuletzt benutzte Dateien (nur bei gemeinsamen Wörtern)
        let seenURLs = Set(entries.map(\.url))
        let tabHits = tabs.filter { !seenURLs.contains($0.url) && !words.isDisjoint(with: Self.keywords($0.title + " " + $0.url)) }.prefix(4)
        for t in tabHits { out.append("- offener Tab in \(t.browser) · \(String(t.title.prefix(90))) · URL: \(String(t.url.prefix(200)))") }
        let fileHits = files.filter { !words.isDisjoint(with: Self.keywords($0.name.replacingOccurrences(of: "_", with: " "))) }.prefix(4)
        for f in fileHits { out.append("- zuletzt benutzte Datei vor \(Self.ago(now.timeIntervalSince(f.used))): \(f.name) (in \(f.folder))") }
        return out.joined(separator: "\n")
    }

    /// Gibt es etwas, das inhaltlich zum Satz passt (dann lohnt das stärkere Modell)?
    public func hasRelevant(for text: String, app: String, window: String, now: Date = Date()) -> Bool {
        let words = Self.keywords(AssistantText.tail(text, limit: 400))
        guard !words.isEmpty else { return false }
        if tabs.contains(where: { !words.isDisjoint(with: Self.keywords($0.title + " " + $0.url)) }) { return true }
        return entries.contains { e in
            now.timeIntervalSince(e.at) <= maxAge && !(e.kind == .seen && e.app == app && e.title == window)
                && !words.isDisjoint(with: Self.keywords(e.title + " " + e.text + " " + e.url))
        }
    }

    /// Ausschnitt rund um die passenden Zeilen (je eine Zeile davor und danach), sonst der Anfang.
    static func excerpt(_ text: String, words: Set<String>, budget: Int) -> String {
        let lines = text.split(separator: "\n").map(String.init)
        var keep = IndexSet()
        for (i, l) in lines.enumerated() where !keywords(l).isDisjoint(with: words) {
            keep.insert(integersIn: max(0, i - 1)...min(lines.count - 1, i + 2))
        }
        let chosen = keep.isEmpty ? lines : keep.map { lines[$0] }
        let joined = chosen.joined(separator: " / ")
        return joined.count > budget ? String(joined.prefix(budget)) + "…" : joined
    }

    public static func keywords(_ s: String) -> Set<String> {
        let stop: Set<String> = ["habe", "haben", "aktuell", "gerade", "schon", "noch", "dass", "wird", "werden",
                                 "sind", "eine", "einen", "einem", "einer", "nicht", "auch", "dann", "mein", "meine",
                                 "meinen", "deine", "dein", "sein", "seine", "with", "that", "this", "from", "have",
                                 "your", "will", "what", "jetzt", "heute", "liegt", "gesagt", "gesehen", "bitte"]
        var out = Set<String>()
        // Domains als Wort: "lu.ma/abc", "https://luma.com/x" -> "luma"
        for tok in s.lowercased().split(whereSeparator: \.isWhitespace) where tok.contains(".") && tok.contains(where: \.isLetter) {
            var host = tok.components(separatedBy: "://").last ?? String(tok)
            host = host.components(separatedBy: "/").first ?? host
            if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
            let labels = host.split(separator: ".")
            guard labels.count >= 2, labels.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }) else { continue }
            let joined = labels.joined()
            if joined.count >= 4 { out.insert(joined) }
            for l in labels.dropLast() where l.count >= 4 { out.insert(String(l)) }
        }
        for w in s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where w.count >= 4 && !stop.contains(String(w)) {
            out.insert(String(w))
            if w.count > 5 { out.insert(String(w.prefix(5))) }
            if let c = concepts[String(w)] { out.insert(c) }
        }
        return out
    }

    /// Wörter für dieselbe Sache in verschiedenen Mails und Sprachen ("Lieferung" im Satz, "Zustellung" in der
    /// Versandmail; "Rechnungsnummer" und "Invoice"). Nur Alltagsbegriffe, nach denen man oft einen Wert einsetzt.
    static let concepts: [String: String] = {
        let groups: [String: [String]] = [
            "#versand": ["lieferung", "liefertermin", "lieferdatum", "zustellung", "zugestellt", "geliefert", "versand", "versandt",
                         "versendet", "sendung", "sendungsnummer", "sendungsverfolgung", "paket", "delivery", "delivered", "shipped",
                         "shipping", "shipment", "tracking", "package", "parcel"],
            "#rechnung": ["rechnung", "rechnungsnummer", "rechnungsbetrag", "invoice", "betrag", "zahlbar", "faellig", "payment"],
            "#flug": ["flug", "abflug", "flight", "departure", "boarding", "gate", "terminal", "flugnummer"],
            "#zug": ["zug", "bahn", "fahrkarte", "gleis", "train", "platform", "abfahrt", "fahrt"],
            "#unterkunft": ["hotel", "unterkunft", "zimmer", "booking", "reservation", "reservierung", "airbnb"],
            "#preis": ["preis", "kosten", "gesamtpreis", "angebot", "netto", "brutto", "price", "pricing", "quote", "cost", "total"],
            "#bestellung": ["bestellung", "bestellnummer", "auftrag", "order", "purchase"],
        ]
        var out: [String: String] = [:]
        for (tag, words) in groups { for w in words { out[w] = tag } }
        return out
    }()

    static func ago(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        if m < 1 { return "<1 Min." }
        if m < 60 { return "\(m) Min." }
        if m < 48 * 60 { return "\(m / 60) Std." }
        return "\(m / 1440) Tagen"
    }
}
