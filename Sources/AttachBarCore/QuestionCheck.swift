import Foundation

/// Fragen, die man gerade in einen Chat tippt ("Kannst du mir den Link zum Deck schicken?"): Steht die Antwort
/// vielleicht schon auf dem eigenen Mac (Mail, Datei, Gedächtnis, andere Chats)? Nur echte Informationsfragen
/// zählen, kein Smalltalk ("wie gehts?", "kommst du morgen?").
public enum QuestionCheck {
    /// Wonach gefragt wird: Dinge, die man nachschlagen kann.
    static let thingWords = [
        // Deutsch
        "link", "url", "datei", "dokument", "präsentation", "deck", "pdf", "folien", "slides", "excel", "tabelle",
        "adresse", "nummer", "telefonnummer", "handynummer", "mail", "e-mail", "email", "mailadresse", "kontakt",
        "termin", "datum", "uhrzeit", "deadline", "frist", "abgabe", "raum", "ort", "zoom", "teams-link", "meeting-link",
        "rechnung", "angebot", "vertrag", "preis", "kosten", "betrag", "iban", "budget", "zahlen", "umsatz",
        "protokoll", "notizen", "unterlagen", "agenda", "einladung", "ticket", "buchung", "bestätigung", "code",
        "name", "namen", "website", "webseite", "seite", "dropbox", "drive", "ordner", "foto", "fotos", "bild",
        "meeting", "besprechung", "call", "sync", "jour", "workshop", "interview", "vorlesung", "klausur", "prüfung",
        "sitzung", "telko", "webinar", "event", "veranstaltung", "abgabetermin",
        // Englisch
        "file", "document", "presentation", "sheet", "spreadsheet", "address", "number", "phone", "contact", "date",
        "time", "room", "location", "invoice", "offer", "contract", "price", "cost", "amount", "notes", "minutes",
        "invite", "invitation", "booking", "confirmation", "website", "folder", "photo", "picture", "recording",
        "standup", "stand-up", "session", "lecture", "exam", "appointment",
    ]
    /// Bitten und Fragewörter, die nach einer Information fragen.
    static let askPatterns = [
        "schick mir", "schickst du mir", "kannst du mir", "könntest du mir", "kannst du mal", "hast du", "hättest du",
        "weißt du", "wo finde", "wo ist", "wo war", "wo liegt", "wann ist", "wann war", "wann genau", "um wie viel uhr",
        "wie viel", "wie hoch", "wie lautet", "wie heißt", "welche", "welcher", "welches", "was war", "was ist der",
        "was ist die", "was ist das", "gibt es", "teilst du", "leitest du", "schickst du",
        "can you send", "could you send", "can you share", "could you share", "do you have", "do you know",
        "where is", "where can i", "when is", "when was", "what time", "what's the", "what is the", "which",
        "how much", "how many", "send me", "share the", "forward me",
    ]
    /// Smalltalk und Verabredungen: hier gibt es nichts nachzuschlagen.
    static let socialPatterns = [
        "wie geht", "wie gehts", "wie läufts", "alles gut", "alles klar", "kommst du", "bist du", "hast du lust",
        "lust auf", "hast du zeit", "hast du heute zeit", "hast du morgen zeit", "wie war", "wie fandest", "magst du",
        "willst du", "sollen wir", "wollen wir", "gehts dir", "na?", "und du?", "oder?", "echt?", "wirklich?", "sicher?",
        "how are you", "how's it going", "what's up", "are you coming", "do you want", "wanna", "shall we", "you ok",
        "how was", "really?", "right?",
    ]

    /// Die Frage am Ende des Textes, wenn es eine Informationsfrage ist; sonst nil.
    /// Fragewörter am Satzanfang: dann ist es eine Frage, auch bevor das "?" getippt ist.
    /// Nur echte W-Fragewörter: "Hast du den Link geschickt" ohne "?" kann auch eine Feststellung werden.
    static let questionStarts = ["wann", "wo", "wohin", "woher", "welche", "welcher", "welches", "welchen", "wie", "was",
                                 "wer", "wieviel", "when", "where", "which", "what", "who", "how"]

    /// Die Frage am Ende des Textes (ohne "?"), wenn es eine Informationsfrage ist; sonst nil.
    /// Mit "?" am Ende oder, noch ohne "?", wenn der letzte Satz mit einem Fragewort beginnt.
    public static func question(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let marked = trimmed.hasSuffix("?")
        // Letzter Satz (bis zum vorigen Satzende), höchstens 300 Zeichen
        var start = trimmed.startIndex
        for i in trimmed.indices.dropLast() where ".!?\n".contains(trimmed[i]) { start = trimmed.index(after: i) }
        let q = String(trimmed[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count <= 300, !q.isEmpty else { return nil }
        if !marked {
            // Ohne "?": nur mit Fragewort vorne und nicht mitten im Wort ("Wann haben wir unser nächstes Meeting")
            let first = q.lowercased().split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
            guard questionStarts.contains(first), trimmed.last?.isLetter == true || trimmed.last?.isNumber == true else { return nil }
        }
        return isInfoRequest(q) ? q : nil
    }

    public static func isInfoRequest(_ q: String) -> Bool {
        let lower = " " + q.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" })
        guard words.count >= 4 else { return false }
        if socialPatterns.contains(where: { lower.contains($0) }) { return false }
        let first = words.first.map(String.init) ?? ""
        let asks = askPatterns.contains { lower.contains($0) }
            || ["wann", "wo", "welche", "welcher", "welches", "welchen", "when", "where", "which", "what"].contains(first)
        let thing = words.contains { w in thingWords.contains(String(w)) || thingWords.contains { $0.count >= 5 && w.hasPrefix($0) } }
        // Eine Bitte um eine Sache ("kannst du mir den Link schicken?") oder eine W-Frage nach einer Sache
        // ("wann ist die Abgabe?"). Nur ein Fragewort ohne Sache reicht nicht ("welche meinst du?").
        return asks && thing
    }
}

/// Prompt: Lässt sich die Frage mit den Fundstellen vom eigenen Mac beantworten?
public enum QuestionPrompt {
    public static let system = """
    Eine Person tippt gerade eine Frage an jemand anderen in einen Chat. Prüfe, ob die Antwort schon in ihren \
    eigenen Daten steht (Fundstellen unten: Mails, Dateien, Kalender, frühere Chats, Gedächtnis). Dann muss sie \
    nicht fragen.

    Regeln:
    - Nur wenn eine Fundstelle die Frage wirklich beantwortet: answerable true, answer ist die Antwort selbst \
    (der Link, die Zahl, das Datum, der Dateiname), kurz, in der Sprache der Frage. source ist die ID der Fundstelle.
    - Passt nichts genau (nur ähnliches Thema, anderer Termin, anderes Dokument), answerable false. Lieber nichts \
    als etwas Falsches. Erfinde nie Links, Zahlen oder Daten.
    - Termine (Kalender-Fundstellen): Fragt die Person nach dem nächsten Termin, nimm den frühesten, der noch \
    nicht vorbei ist (siehe "Jetzt"), und nenne Wochentag, Datum und Uhrzeit ("Morgen, Mittwoch 16.12., 13:15 Uhr"). \
    Heute oder morgen ausdrücklich so nennen.
    - note: ein kurzer Satz, wo es steht ("In der Mail von Anna vom 3.12.", "In deinem Kalender").
    Antworte nur mit JSON: {"answerable":true,"answer":"…","source":"m1","note":"…"}
    """

    public static func user(question: String, chat: String, snippets: [AssistantSnippet], memory: String, screen: String = "",
                            now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))", "Chat mit: \(chat.isEmpty ? "(unbekannt)" : chat)",
                     "Frage, die die Person gerade tippt:\n<<<\(question)>>>"]
        if !screen.isEmpty { lines.append("Chat auf dem Bildschirm (Ende, damit klar ist, worauf sich die Frage bezieht):\n<<<\(screen)>>>") }
        lines.append("Fundstellen:")
        if snippets.isEmpty && memory.isEmpty { lines.append("(keine)") }
        for s in snippets {
            var head = "[\(s.id)] \(s.kindLabel) · \(s.title)"
            if let d = s.date { head += " · \(df.string(from: d))" }
            lines.append(head + "\n" + s.text)
        }
        if !memory.isEmpty { lines.append("[mem] Gedächtnis:\n" + memory) }
        return lines.joined(separator: "\n")
    }

    public struct Answer: Equatable, Sendable {
        public let answer: String
        public let sourceID: String?
        public let note: String
    }

    public static func parse(_ raw: String) -> Answer? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["answerable"] as? Bool == true,
              let answer = (obj["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !answer.isEmpty, answer.count <= 600 else { return nil }
        return Answer(answer: answer, sourceID: obj["source"] as? String,
                      note: ((obj["note"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "answerable": ["type": "boolean"],
            "answer": ["type": "string"],
            "source": ["type": "string"],
            "note": ["type": "string"],
        ],
        "required": ["answerable", "answer", "source", "note"],
        "additionalProperties": false,
    ]

    /// Links in der Antwort müssen wörtlich in den Fundstellen stehen (sonst erfunden).
    public static func isGrounded(_ answer: String, evidence: String) -> Bool {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return true }
        let ev = evidence.lowercased()
        for m in d.matches(in: answer, range: NSRange(answer.startIndex..., in: answer)) {
            guard let r = Range(m.range, in: answer) else { continue }
            var link = answer[r].lowercased()
            for prefix in ["https://", "http://", "www."] where link.hasPrefix(prefix) { link.removeFirst(prefix.count) }
            while let last = link.last, ".,)/".contains(last) { link.removeLast() }
            if !ev.contains(link) { return false }
        }
        return true
    }

    /// Ein Link in der Antwort (zum Öffnen).
    public static func link(in text: String) -> URL? {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return d.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
    }
}

/// Sucht in den eigenen Daten nach Stellen, die eine Frage beantworten könnten (ohne Modell, testbar).
public enum QuestionSearch {
    /// Suchbegriffe der Frage ohne die allgemeinen Wörter ("link", "datei", "schicken"): die tragen nichts zur Suche bei.
    public static func terms(_ question: String, rules: RulesConfig) -> (specific: [String], wantsLink: Bool) {
        let all = AssistantText.terms(question, rules: rules, max: 8)
        let generic: Set<String> = ["link", "links", "schicken", "schickst", "senden", "sendest", "kannst", "könntest",
                                    "hättest", "nochmal", "mal", "bitte", "please", "send", "share", "could", "would",
                                    "the", "datei", "file", "dokument", "document", "nummer", "number", "adresse", "address",
                                    "weißt", "know", "have", "hast", "gibt", "teilen", "teilst", "leitest", "forward"]
        let lower = question.lowercased()
        let wantsLink = ["link", "url", "zoom", "teams", "website", "webseite", "seite", "drive", "dropbox", "sharepoint"]
            .contains { lower.contains($0) }
        return (all.filter { !generic.contains($0) }, wantsLink)
    }

    /// Fragt die Frage nach einem Zeitpunkt oder Termin ("wann", "nächstes Meeting")?
    public static func asksWhen(_ q: String) -> Bool {
        let l = q.lowercased()
        return ["wann", "when", "nächste", "next", "termin", "meeting", "uhrzeit", "what time", "um wie viel",
                "datum", "date", "call", "sync", "besprechung", "interview", "klausur", "prüfung", "deadline", "abgabe"]
            .contains { l.contains($0) }
    }

    /// Kalendertermine, deren Titel (oder Ort, Teilnehmende) die Begriffe enthält: die nächsten zuerst, dazu der
    /// letzte vergangene. Allgemeine Wörter ("Meeting", "nächstes") zählen nur, wenn sonst nichts übrig bleibt.
    public static func events(_ meetings: [MeetingInfo], terms: [String], now: Date = Date(), max: Int = 4) -> [AssistantSnippet] {
        let generic: Set<String> = ["meeting", "meetings", "termin", "termine", "call", "treffen", "nächste", "nächstes",
                                    "nächsten", "naechste", "next", "unser", "unsere", "unseren", "unserem", "haben", "wir",
                                    "denn", "eigentlich", "nochmal"]
        let specific = terms.filter { !generic.contains($0.lowercased()) }
        let use = specific.isEmpty ? terms : specific
        guard !use.isEmpty else { return [] }
        let hits = meetings.filter { m in
            let hay = m.title + " " + m.attendees.map(\.name).joined(separator: " ")
            return use.contains { AssistantText.fuzzyContains(hay, $0) }
        }
        let upcoming = hits.filter { $0.end > now }.sorted { $0.start < $1.start }.prefix(max - 1)
        let past = hits.filter { $0.end <= now }.sorted { $0.start > $1.start }.prefix(1)
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        return (Array(upcoming) + Array(past)).enumerated().map { i, m in
            var text = "\(m.end <= now ? "War" : "Findet statt") am \(df.string(from: m.start)) bis \(tf.string(from: m.end)) Uhr."
            if !m.location.isEmpty { text += " Ort: \(String(m.location.prefix(120)))." }
            if !m.attendees.isEmpty {
                text += " Mit: " + m.attendees.prefix(5).map { $0.name.isEmpty ? $0.email : $0.name }.joined(separator: ", ") + "."
            }
            return AssistantSnippet(id: "k\(i + 1)", kind: .event, title: m.title, text: text, date: m.start, score: 10)
        }
    }

    /// Nachrichten aus Chats und Mails, die die Begriffe enthalten. Links zählen mehr, wenn nach einem Link gefragt ist.
    /// `skipChat`: der Chat, in dem gerade gefragt wird (die Frage selbst soll sich nicht finden).
    public static func messages(_ conversations: [Conversation], terms: [String], wantsLink: Bool,
                                skipChat: String = "", max: Int = 4) -> [AssistantSnippet] {
        guard !terms.isEmpty else { return [] }
        let need: Double = terms.count >= 3 ? 2 : 1
        var hits: [(AssistantSnippet, Double)] = []
        for c in conversations {
            let skip = !skipChat.isEmpty && c.channel != .mail && c.name.lowercased() == skipChat.lowercased()
            for m in c.messages where !m.text.isEmpty && !ChatImages.isPlaceholder(m.text) {
                let hay = (c.channel == .mail ? c.subject + " " : "") + m.text
                var score = AssistantText.score(hay, terms: terms)
                guard score >= need else { continue }
                let hasLink = QuestionPrompt.link(in: m.text) != nil
                if wantsLink { score += hasLink ? 1.5 : -0.5 }
                if skip { score -= 1 }
                let who = m.isFromMe ? "ich" : (m.sender.isEmpty ? c.name : m.sender)
                let title = c.channel == .mail ? "\(c.subject.isEmpty ? c.name : c.subject) (von \(who))"
                                               : "\(c.channel.label) \(c.name) (von \(who))"
                let text = hasLink && m.text.count <= 600 ? m.text : AssistantText.excerpt(m.text, terms: terms, radius: 180, maxLength: 500)
                hits.append((AssistantSnippet(id: "", kind: c.channel == .mail ? .mail : .chat, title: title, text: text,
                                              date: m.date, score: score), score))
            }
        }
        // Beste zuerst, bei Gleichstand die neueste
        let top = hits.sorted { ($0.1, $0.0.date ?? .distantPast) > ($1.1, $1.0.date ?? .distantPast) }.prefix(max)
        return top.enumerated().map { i, h in
            AssistantSnippet(id: (h.0.kind == .mail ? "c" : "w") + "\(i + 1)", kind: h.0.kind, title: h.0.title,
                             text: h.0.text, date: h.0.date, score: h.1)
        }
    }

    /// Gemerkte Links (eigene, benutzte, gesehene), deren Titel oder Adresse die Begriffe enthält.
    public static func links(_ candidates: [LinkSuggest.Candidate], terms: [String], max: Int = 3) -> [AssistantSnippet] {
        guard !terms.isEmpty else { return [] }
        var seen = Set<String>()
        let scored = candidates.compactMap { c -> (LinkSuggest.Candidate, Double)? in
            guard seen.insert(c.url).inserted else { return nil }
            let hay = c.title + " " + (c.url.removingPercentEncoding ?? c.url).replacingOccurrences(of: "[/_.\\-?=&]", with: " ", options: .regularExpression)
            let s = AssistantText.score(hay, terms: terms)
            return s >= 1 ? (c, s) : nil
        }.sorted { ($0.1, $0.0.last ?? .distantPast) > ($1.1, $1.0.last ?? .distantPast) }
        return scored.prefix(max).enumerated().map { i, h in
            AssistantSnippet(id: "l\(i + 1)", kind: .link, title: h.0.title.isEmpty ? "Link" : h.0.title,
                             text: h.0.url, date: h.0.last, score: h.1)
        }
    }
}
