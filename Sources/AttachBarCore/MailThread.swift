import Foundation

/// Der zitierte Verlauf unter einer Antwort, Mail für Mail: wer hat was geschrieben? Als ein Block gelesen, hielt das
/// Modell alte Mails für die neueste und verwechselte, wer etwas zugesagt hatte.
public enum MailThread {
    public struct Part: Equatable, Sendable {
        public var name = "", email = "", date: Date?, subject = "", to = "", body = ""
    }

    private static let keys: [String: String] = ["from": "from", "von": "from", "de": "from", "sent": "date", "gesendet": "date", "date": "date", "datum": "date",
                                                 "to": "to", "an": "to", "cc": "cc", "subject": "subject", "betreff": "subject", "bcc": "cc", "reply-to": "cc", "antwort an": "cc"]

    private static func header(_ line: String) -> (key: String, value: String)? {
        let l = line.replacingOccurrences(of: "*", with: "")
        guard let c = l.firstIndex(of: ":"), let k = keys[l[..<c].trimmingCharacters(in: .whitespaces).lowercased()] else { return nil }
        return (k, l[l.index(after: c)...].trimmingCharacters(in: .whitespaces))
    }

    /// Neueste Mail zuerst, so wie sie zitiert ist.
    public static func parse(_ after: String) -> [Part] {
        let lines = after.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\u{a0}", with: " ").components(separatedBy: "\n").map { l -> String in
            var t = l.trimmingCharacters(in: .whitespaces)
            while t.hasPrefix(">") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
            return t
        }
        var out: [Part] = [], body: [String] = [], i = 0
        func close() {
            if !out.isEmpty { out[out.count - 1].body = MailBody.withoutFooter(body.joined(separator: "\n")) }
            body = []
        }
        while i < lines.count {
            let l = lines[i]
            // "From: … / Sent: … / To: … / Subject: …"
            if let h = header(l), h.key == "from", !h.value.isEmpty, lines[(i + 1)..<min(lines.count, i + 6)].contains(where: { header($0).map { $0.key != "from" } ?? false }) {
                close()
                var p = Part()
                (p.name, p.email) = person(h.value)
                i += 1
                while i < lines.count {
                    if let n = header(lines[i]) {
                        switch n.key {
                        case "date": p.date = date(n.value)
                        case "subject": p.subject = n.value
                        case "to": p.to = n.value
                        case "from": break
                        default: break
                        }
                        if n.key == "from" { break }
                    } else if lines[i].isEmpty || !lines[i].contains("@") && !lines[i].hasSuffix(";") { break }   // lange Empfängerlisten laufen über mehrere Zeilen
                    i += 1
                }
                out.append(p)
                continue
            }
            // "Am 3. Dezember schrieb Lena Brandt <lena@…>:" (auch auf zwei Zeilen)
            let low = l.lowercased()
            if low.hasPrefix("am ") || low.hasPrefix("on "), l.contains(where: \.isNumber) {
                let two = i + 1 < lines.count ? l + " " + lines[i + 1] : l
                if let (s, n) = [(l, 1), (two, 2)].first(where: { $0.0.lowercased().range(of: #"(schrieb\b.*:|wrote:)$"#, options: .regularExpression) != nil }) {
                    close()
                    var p = Part()
                    let t = s.replacingOccurrences(of: #"(?i)\s*wrote:$"#, with: "", options: .regularExpression)
                    if let r = t.range(of: #"(?i)\bschrieb\b"#, options: .regularExpression) {
                        (p.name, p.email) = person(String(t[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " :")))
                        p.date = date(String(t[..<r.lowerBound]))
                    } else {
                        // Der Name steht hinter der Uhrzeit: "On Mon, Dec 7, 2026 at 3:14 PM Lena Brandt <…>"
                        let tail = t.range(of: #"\d{1,2}[:.]\d{2}(\s?[AaPp]\.?[Mm]\.?)?,?\s*"#, options: [.regularExpression, .backwards]).map { String(t[$0.upperBound...]) } ?? t.components(separatedBy: ",").last ?? ""
                        (p.name, p.email) = person(tail)
                        p.date = date(t)
                    }
                    out.append(p)
                    i += n
                    continue
                }
            }
            if !(low.contains("original message") || low.contains("ursprüngliche nachricht") || low.hasPrefix("______")) { body.append(l) }
            i += 1
        }
        close()
        return out.filter { !$0.body.isEmpty }
    }

    /// "Brandt, Lena <lena@…>" -> ("Lena Brandt", "lena@…")
    static func person(_ s: String) -> (String, String) {
        let email = s.range(of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, options: .regularExpression).map { String(s[$0]).lowercased() } ?? ""
        var n = s.components(separatedBy: CharacterSet(charactersIn: "<[(")).first?.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) ?? ""
        if n.contains("@") { n = "" }
        let p = n.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if p.count == 2, !p[0].isEmpty, !p[1].isEmpty { n = p[1] + " " + p[0] }
        return (n, email)
    }

    static func date(_ s: String) -> Date? {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        return d.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))?.date
    }

    /// Verlauf als Nachrichten (älteste zuerst). Fehlt ein Datum, liegt die Mail kurz vor der nächstneueren.
    public static func messages(_ parts: [Part], myAddresses: Set<String>, myName: String, now: Date = Date()) -> [InboxMessage] {
        var at = now, out: [InboxMessage] = []
        for (i, p) in parts.enumerated() {
            let d = p.date.flatMap { $0 <= at ? $0 : nil } ?? (i == 0 ? at : at.addingTimeInterval(-60))
            at = d
            let me = myAddresses.contains(p.email) || (!p.name.isEmpty && p.name.lowercased() == myName.lowercased())
            out.append(InboxMessage(id: "quote\(i)", sender: me ? "" : (p.name.isEmpty ? p.email : p.name), text: String(p.body.prefix(4000)), date: d, isFromMe: me))
        }
        return out.reversed()
    }

    /// Unterhaltung nur aus dem Zitat unter dem Cursor (die Mail ist nicht geladen oder nicht die neueste).
    public static func conversation(_ after: String, myAddresses: Set<String>, myName: String, now: Date = Date()) -> Conversation? {
        let parts = parse(after)
        guard let first = parts.first, first.body.count >= 20, !myAddresses.contains(first.email),
              first.name.lowercased() != myName.lowercased() || first.name.isEmpty, !(first.name + first.email).isEmpty else { return nil }
        let name = first.name.isEmpty ? first.email : first.name
        // Kennung aus dem Inhalt: dieselbe Mail bekommt dieselben, schon geschriebenen Vorschläge
        let id = "quote|" + first.email + "|" + String(first.body.unicodeScalars.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1.value) }, radix: 36)
        return Conversation(channel: .mail, chatID: id, name: name, isGroup: false, handle: first.email,
                            messages: Array(messages(parts, myAddresses: myAddresses, myName: myName, now: now).suffix(8)), subject: first.subject)
    }

    /// Für Anfragen ohne Unterhaltung: die neueste Mail zuerst, der Rest klar als Verlauf gekennzeichnet.
    public static func labeled(_ after: String) -> String? {
        let p = parse(after)
        guard let first = p.first else { return nil }
        var s = "Von \(first.name.isEmpty ? first.email : first.name):\n" + String(first.body.prefix(2200))
        if p.count > 1 {
            s += "\n\nFrüher im Verlauf (nur Zusammenhang, nicht beantworten):"
            for q in p.dropFirst().prefix(3) { s += "\n\(q.name.isEmpty ? q.email : q.name): \(String(q.body.replacingOccurrences(of: "\n", with: " ").prefix(400)))" }
        }
        return s
    }
}

/// Eigene Mails als Vorbild: welche passen zu dieser Antwort?
public enum MailStyle {
    /// Bis zu drei eigene Mails: gleiche Sprache und Anrede, thematisch am nächsten, sonst die neuesten.
    public static func examples(_ own: [String], question: String, language: String?, address: ToneProfile.Address?, count: Int = 3) -> [String] {
        let terms = Set(KeywordIntentClassifier.tokenize(question).filter { $0.count >= 5 })
        let scored = own.enumerated().compactMap { i, m -> (Double, Int, String)? in
            guard m.split(whereSeparator: \.isWhitespace).count >= 5 else { return nil }
            if let language, let l = InboxPrompt.language(of: m), l != language { return nil }
            if let address, address != .unknown {
                let a = ToneSignals.address(m)
                if a != .none, (a == .sie) != (address == .sie) { return nil }
            }
            let hits = Set(KeywordIntentClassifier.tokenize(m)).intersection(terms).count
            return (Double(min(hits, 5)) + Double(i) / Double(max(1, own.count)), i, m)
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(count).sorted { $0.1 < $1.1 }.map { String($0.2.prefix(700)) }
    }
}

public extension MailBody {
    /// Eigene Mail ohne Signatur: bis zur Grußformel und dem Namen. Sonst zählen Adresse, Telefonnummer und
    /// Rechtshinweise als eigener Stil.
    static func withoutSignature(_ text: String, name: String) -> String {
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let parts = Set(name.lowercased().split(separator: " ").map(String.init))
        func isName(_ l: String) -> Bool {
            let w = l.lowercased().split { !$0.isLetter }.map(String.init)
            return !w.isEmpty && w.count <= 4 && parts.contains(w[0])
        }
        let end = lines.indices.dropFirst().first { i in
            let l = lines[i].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!"))
            return l.count <= 45 && ToneSignals.signOffStarts.contains { l == $0 || l.hasPrefix($0 + " ") || l.hasPrefix($0 + ",") }
        }
        if let end {
            var keep = end
            if let n = lines.indices.first(where: { $0 > end && !lines[$0].isEmpty }), n <= end + 3, isName(lines[n]) { keep = n }
            return lines[...keep].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let n = lines.indices.dropFirst().first(where: { isName(lines[$0]) && lines[$0].count <= 40 }) { return lines[...n].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fremde Mail ohne Rechtshinweise und "Gesendet von …".
    static func withoutFooter(_ text: String) -> String {
        let marks = ["diese e-mail enthält vertrauliche", "this email and any attachments", "this e-mail and any attachments", "sent from my ", "von meinem iphone gesendet", "gesendet von ", "get outlook for ", "outlook für "]
        var out: [String] = []
        for l in text.components(separatedBy: "\n") {
            if marks.contains(where: { l.lowercased().hasPrefix($0) }) { continue }
            if l.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(l)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
