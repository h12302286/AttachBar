import Foundation

/// Wer hat welche E-Mail-Adresse? Aus Kontakten, Mail-Verlauf und dem, was gerade auf dem Bildschirm steht.
/// Schreibt man "Niklas Hartung: " oder "die Mail von Jan ist ", ergänzt AttachBar die Adresse sofort, ohne Modell.
public struct AddressBook: Sendable {
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var email: String
        /// Wie oft man an diese Adresse geschrieben hat (zählt am meisten).
        public var sent: Int
        /// Wie oft von dieser Adresse etwas kam.
        public var received: Int
        public var inContacts: Bool
        public var last: Date?

        public init(name: String, email: String, sent: Int = 0, received: Int = 0, inContacts: Bool = false, last: Date? = nil) {
            self.name = name; self.email = email; self.sent = sent; self.received = received
            self.inContacts = inContacts; self.last = last
        }

        var weight: Double {
            Double(sent) * 3 + Double(received) + (inContacts ? 4 : 0)
        }
    }

    public private(set) var entries: [Entry] = []
    private var byToken: [String: [Int]] = [:]

    public init(_ list: [Entry] = []) {
        // Gleiche Adresse aus mehreren Quellen zusammenführen, längsten echten Namen behalten
        var merged: [String: Entry] = [:]
        for var e in list {
            e.email = e.email.trimmingCharacters(in: .whitespaces).lowercased()
            guard Self.isPersonal(e.email) else { continue }
            e.name = Self.cleanName(e.name, email: e.email)
            if var old = merged[e.email] {
                old.sent += e.sent; old.received += e.received; old.inContacts = old.inContacts || e.inContacts
                if let d = e.last, d > (old.last ?? .distantPast) { old.last = d }
                if Self.tokens(e.name).count > Self.tokens(old.name).count { old.name = e.name }
                merged[e.email] = old
            } else {
                merged[e.email] = e
            }
        }
        entries = merged.values.sorted { $0.weight > $1.weight }
        for (i, e) in entries.enumerated() {
            for t in Set(Self.nameTokens(e)) { byToken[t, default: []].append(i) }
        }
    }

    public func merging(_ more: [Entry]) -> AddressBook {
        more.isEmpty ? self : AddressBook(entries + more)
    }

    // MARK: Namen

    static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "ß", with: "ss")
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    static func tokens(_ s: String) -> [String] {
        normalize(s).split { !$0.isLetter }.map(String.init).filter { $0.count >= 2 }
    }

    /// "Hartung, Niklas" -> "Niklas Hartung"; Klammern, Anführungszeichen und Adressen raus.
    static func cleanName(_ raw: String, email: String) -> String {
        var s = raw.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
        s = s.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]|<[^>]*>"#, with: " ", options: .regularExpression)
        if s.contains("@") { s = "" }
        let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, !parts[0].contains(" "), !parts[1].isEmpty { s = parts[1] + " " + parts[0] }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Namensteile eines Eintrags; ohne Namen aus der Adresse ("niklas.hartung@" -> niklas, hartung).
    static func nameTokens(_ e: Entry) -> [String] {
        let t = tokens(e.name)
        if !t.isEmpty { return t }
        let local = String(e.email.split(separator: "@").first ?? "")
        let parts = local.split { !$0.isLetter }.map { normalize(String($0)) }.filter { $0.count >= 2 }
        // "info@", "team@": das ist kein Name. Ein einzelnes Wort zählt nur, wenn man selbst schon hingeschrieben hat.
        if parts.count == 1, roleLocals.contains(parts[0]) || e.sent == 0 { return [] }
        return parts.filter { !roleLocals.contains($0) }
    }

    static let roleLocals: Set<String> = [
        "info", "team", "office", "hello", "hallo", "hi", "contact", "kontakt", "mail", "email", "admin", "service",
        "sales", "hr", "jobs", "job", "career", "careers", "press", "presse", "events", "event", "booking", "bookings",
        "reservations", "invoice", "invoices", "rechnung", "accounting", "finance", "legal", "privacy", "security",
        "help", "hilfe", "feedback", "orders", "order", "shop", "store", "studio", "welcome", "partners", "investors",
    ]

    /// Keine Absender wie noreply, Newsletter oder Systemadressen.
    static func isPersonal(_ email: String) -> Bool {
        let parts = email.split(separator: "@")
        guard parts.count == 2, parts[1].contains("."), !email.contains(" ") else { return false }
        let local = parts[0].lowercased()
        let bad = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "mailer-daemon", "postmaster",
                   "bounce", "notification", "notifications", "newsletter", "news", "marketing", "updates", "alerts",
                   "calendar-notification", "invitations", "unsubscribe", "billing", "receipts", "support"]
        if bad.contains(where: { local == $0 || local.hasPrefix($0 + "-") || local.hasPrefix($0 + "+") || local.hasPrefix($0 + ".") }) { return false }
        if local.hasPrefix("noreply") || local.hasPrefix("no-reply") || local.contains("bounce") { return false }
        // Lange Zufallsfolgen (Tracking-Adressen)
        if local.filter(\.isNumber).count >= 8 || local.count > 40 { return false }
        return true
    }

    // MARK: Nachschlagen

    /// Bester Eintrag für einen Namen ("Jan", "Becker", "Niklas Hartung"). Nur wenn eindeutig genug.
    public func lookup(_ name: String, typed: String = "") -> Entry? {
        let q = Self.tokens(name)
        guard !q.isEmpty else { return nil }
        let p = typed.lowercased()
        var hits: [(e: Entry, score: Double)] = []
        let pool = byToken[q[0]] ?? []
        for i in pool {
            let e = entries[i]
            let t = Self.nameTokens(e)
            guard q.allSatisfy(t.contains) else { continue }
            if !p.isEmpty, !e.email.hasPrefix(p) { continue }
            // Ganzer Name genannt zählt mehr als nur Vorname
            let full = Double(q.count) / Double(max(t.count, 1))
            hits.append((e, full * 10 + log(1 + e.weight)))
        }
        hits.sort { $0.score > $1.score }
        guard let best = hits.first else { return nil }
        // Mehrere verschiedene Menschen mit gleichem Namen: nur, wenn einer klar häufiger vorkommt
        if let second = hits.dropFirst().first(where: { Self.nameTokens($0.e) != Self.nameTokens(best.e) }),
           best.score - second.score < 1.0 {
            return nil
        }
        return best.e
    }

    // MARK: Vervollständigung

    struct Ask { let name: String; let typed: String; let opener: String; let needsSpace: Bool }

    private static let namePart = #"\p{Lu}[\p{L}'’\-]+(?:\s+(?:(?:von|van|de|der|den|zu|da|di|le|la)\s+)?\p{Lu}[\p{L}'’\-]+){0,3}"#
    private static let partial = #"([A-Za-z0-9._%+\-]*(?:@[A-Za-z0-9.\-]*)?)"#

    /// Steht am Ende der Zeile eine Stelle, an die eine Adresse gehört?
    static func ask(_ text: String) -> Ask? {
        let line = String(text.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        guard line.count <= 200 else { return nil }
        // 1) Liste: "Niklas Hartung: ", "Jan Becker - ", "Jan (", "Jan <"
        let list = "(" + namePart + #")\s*([:\-–(<])(\s*)"# + partial + "$"
        if let m = match(list, line) {
            let opener = m[1] == "(" || m[1] == "<" ? m[1] : ""
            return Ask(name: m[0], typed: m[3], opener: opener, needsSpace: m[2].isEmpty && m[3].isEmpty && opener.isEmpty)
        }
        // 2) Satz: "die Mail von Jan ist ", "email of Niklas is ", "Niklas' E-Mail-Adresse lautet "
        let mailWord = #"(?:e-?mail(?:-?adresse)?|mail(?:adresse)?|adresse|address|email address)"#
        let verb = #"(?:\s+(?:ist|is|lautet|wäre|would be|:))?"#
        let of = "(?i:" + mailWord + #"\s+(?:von|of|for|für|from))\s+("# + namePart + ")" + verb + #"(\s*)"# + partial + "$"
        if let m = match(of, line) {
            return Ask(name: m[0], typed: m[2], opener: "", needsSpace: m[1].isEmpty && m[2].isEmpty)
        }
        let poss = "(" + namePart + #")(?:'s|’s|s'|'|’)?\s+(?i:"# + mailWord + ")" + verb + #"(\s*)"# + partial + "$"
        if let m = match(poss, line) {
            return Ask(name: m[0], typed: m[2], opener: "", needsSpace: m[1].isEmpty && m[2].isEmpty)
        }
        let reach = "(" + namePart + #")\s+(?i:(?:erreichst du|erreichen sie|erreichbar|is reachable|you can reach (?:him|her|them))\s+(?:unter|at|via))"# + #"(\s*)"# + partial + "$"
        if let m = match(reach, line) {
            return Ask(name: m[0], typed: m[2], opener: "", needsSpace: m[1].isEmpty && m[2].isEmpty)
        }
        return nil
    }

    private static func match(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }

    /// Der Rest der Adresse, der hinter den Cursor gehört, oder nil.
    public func completion(for text: String) -> (text: String, entry: Entry)? {
        guard let a = Self.ask(text) else { return nil }
        // Von hinten kürzer werden: "Emails Niklas Hartung" -> "Niklas Hartung" -> "Hartung"
        let words = a.name.split(whereSeparator: \.isWhitespace).map(String.init)
        var entry: Entry?
        for start in 0..<words.count {
            if let e = lookup(words[start...].joined(separator: " "), typed: a.typed) { entry = e; break }
        }
        guard let e = entry, e.email.count > a.typed.count else { return nil }
        var rest = String(e.email.dropFirst(a.typed.count))
        if a.opener == "(" { rest += ")" }
        if a.opener == "<" { rest += ">" }
        if a.needsSpace { rest = " " + rest }
        return (rest, e)
    }

    /// Kontakt-Schnipsel für das Modell: Namen im Text, die eine bekannte Adresse haben.
    public func snippets(names: [String]) -> [AssistantSnippet] {
        var out: [AssistantSnippet] = []
        var seen = Set<String>()
        for n in names {
            guard let e = lookup(n), seen.insert(e.email).inserted else { continue }
            out.append(AssistantSnippet(id: "a" + e.email, kind: .contact, title: e.name.isEmpty ? n : e.name,
                                        text: "E-Mail: \(e.email)", score: 1.2))
            if out.count >= 4 { break }
        }
        return out
    }

    // MARK: Aus Text lernen

    /// "Sabine <sabine@eventwerk.example>", "Von: Max Muster <max@x.de>", "Niklas Hartung: niklas@novalytics.example"
    public static func scan(_ text: String) -> [Entry] {
        guard text.contains("@") else { return [] }
        var out: [Entry] = []
        let patterns = [
            #"([\p{L}][\p{L}'’.\- ]{1,60}?)\s*<([A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,})>"#,
            "(" + namePart + #")\s*[:\-–]\s*([A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,})"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let nr = Range(m.range(at: 1), in: text), let er = Range(m.range(at: 2), in: text) else { continue }
                // Nur die großgeschriebenen Wörter direkt vor der Adresse ("schreib an Max Muster <…>" -> "Max Muster")
                var words: [Substring] = []
                for w in String(text[nr]).split(whereSeparator: \.isWhitespace).reversed() {
                    guard let f = w.first, f.isUppercase || ["von", "van", "de", "der", "zu"].contains(w.lowercased()),
                          words.count < 4, !w.hasSuffix(":"), !w.hasSuffix(","), !["From", "To", "Cc", "Von", "An", "Reply-To"].contains(String(w)) else { break }
                    words.insert(w, at: 0)
                }
                let name = words.joined(separator: " ")
                out.append(Entry(name: name.trimmingCharacters(in: .whitespaces), email: String(text[er]), received: 1))
            }
        }
        return out
    }
}
