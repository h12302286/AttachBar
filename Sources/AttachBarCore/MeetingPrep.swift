import Foundation

/// Meeting-Vorbereitung: Vor einem Termin sammelt AttachBar, was dazu auf dem Mac liegt (Mails und Chats mit den
/// Teilnehmenden, Dateien zum Thema, frühere Termine mit gleichem Titel, Gedächtnis), und schreibt daraus eine
/// kurze Vorbereitung: worum es geht, letzter Stand, offene Punkte, Themen und Fragen.

public struct MeetingInfo: Equatable, Sendable, Codable, Identifiable {
    public struct Person: Equatable, Sendable, Codable {
        public let name: String
        public let email: String
        public init(name: String, email: String) { self.name = name; self.email = email }
    }
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let location: String
    public let notes: String
    public let url: String
    public let calendar: String
    public let attendees: [Person]
    public let allDay: Bool
    /// Von einem selbst angelegt (man lädt ein, führt das Gespräch).
    public var organizedByMe = false

    public init(id: String, title: String, start: Date, end: Date, location: String = "", notes: String = "", url: String = "",
                calendar: String = "", attendees: [Person] = [], allDay: Bool = false) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.location = location
        self.notes = notes; self.url = url; self.calendar = calendar; self.attendees = attendees; self.allDay = allDay
    }

    /// Online-Link aus Ort, URL oder Notizen (Teams, Zoom, Meet, Webex).
    public var joinLink: URL? {
        let hay = [url, location, notes].joined(separator: " ")
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let hosts = ["teams.microsoft.com", "zoom.us", "meet.google.com", "webex.com", "whereby.com"]
        return d.matches(in: hay, range: NSRange(hay.startIndex..., in: hay)).compactMap(\.url)
            .first { u in hosts.contains { (u.host ?? "").hasSuffix($0) } }
    }
}

public struct MeetingBrief: Equatable, Sendable, Codable {
    public struct Point: Equatable, Sendable, Codable {
        public let text: String
        public let source: String
        public init(text: String, source: String = "") { self.text = text; self.source = source }
    }
    public var summary: String
    public var status: [Point]
    public var open: [Point]
    public var topics: [Point]
    public var questions: [String]
    public var sources: [String]
    public var generatedAt: Date

    public init(summary: String, status: [Point] = [], open: [Point] = [], topics: [Point] = [], questions: [String] = [],
                sources: [String] = [], generatedAt: Date = Date()) {
        self.summary = summary; self.status = status; self.open = open; self.topics = topics
        self.questions = questions; self.sources = sources; self.generatedAt = generatedAt
    }

    /// Jede Sache nur einmal, dort wo sie am meisten hilft: erst Offenes, dann Themen, dann der Stand, zuletzt Fragen.
    /// Kleine Modelle schreiben denselben Satz sonst in jede Rubrik.
    public func withoutRepeats() -> MeetingBrief {
        var seen: [Set<String>] = []
        func isNew(_ text: String) -> Bool {
            let w = Self.content(text)
            guard !w.isEmpty else { return true }
            for s in seen {
                let shared = w.intersection(s).count, small = min(w.count, s.count)
                if shared == small && (small >= 2 || w == s) || (shared >= 2 && Double(shared) / Double(small) >= 0.6) { return false }
            }
            seen.append(w)
            return true
        }
        var b = self
        b.open = open.filter { isNew($0.text) }
        b.topics = topics.filter { isNew($0.text) }
        b.status = status.filter { isNew($0.text) }
        b.questions = questions.filter(isNew)
        return b
    }

    /// Wörter mit Inhalt, auf den Stamm gekürzt ("Papieranalyse", "E-Mail-Zugriff" → mail, zugri).
    static func content(_ text: String) -> Set<String> {
        let filler: Set<String> = ["anfrage", "diskussion", "frage", "fragen", "thema", "themen", "stand", "offen", "offene", "klären", "besprechen", "können", "kannst",
                                   "könnt", "welche", "welcher", "welches", "sollen", "sollte", "sollten", "werden", "wird", "wurde", "haben", "gibt", "noch", "bereits", "über",
                                   "nach", "oder", "eine", "einen", "einer", "nicht", "sind", "dich", "euch", "wann", "warum", "status", "discuss", "question", "about", "which",
                                   "should", "could", "would", "have", "with", "from", "that", "this", "will", "what", "when", "bereitstellen", "ausgewählt", "aktuelle", "aktueller"]
        // Schritt für Schritt: In einem Ausdruck gab der Compiler auf langsameren Rechnern auf
        var out: Set<String> = []
        for part in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = String(part)
            let long: Bool = word.count >= 4 || word.first?.isNumber == true
            guard long, !filler.contains(word), !ContentQuery.stopwords.contains(word) else { continue }
            out.insert(String(word.prefix(6)))
        }
        return out
    }

    /// Als Text zum Kopieren (Notizen, Mail an sich selbst).
    public func plainText(for m: MeetingInfo) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM, HH:mm"
        var out = ["\(m.title) · \(df.string(from: m.start))", "", summary]
        func section(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out += ["", title] + items.map { "- " + $0 }
        }
        section("Letzter Stand", status.map(\.text))
        section("Offene Punkte", open.map(\.text))
        section("Ansprechen", topics.map(\.text))
        section("Fragen", questions)
        return out.joined(separator: "\n")
    }
}

public enum MeetingPrep {
    /// Termine, die man nicht vorbereitet (Vorlesungen, Blocker, Privates).
    static let skipWords = ["vorlesung", "lecture", "übung", "tutorium", "seminar", "klausur", "prüfung", "mittag", "lunch",
                            "gym", "training", "sport", "fokus", "focus", "blocker", "blocked", "urlaub", "vacation",
                            "geburtstag", "birthday", "pendeln", "commute", "arzt", "doctor", "friseur", "reminder",
                            "erinnerung", "abflug", "flight", "zug ", "train ", "do not book", "nicht buchen"]
    /// Wörter, die auf ein Gespräch hindeuten.
    static let meetingWords = ["call", "sync", "meeting", "interview", "termin", "austausch", "pitch", "jour fixe", "intro",
                               "kennenlernen", "review", "standup", "stand-up", "1:1", "1on1", "workshop", "demo",
                               "besprechung", "abstimmung", "dealflow", "update", "catch up", "catch-up", "gespräch",
                               "onboarding", "kickoff", "kick-off", "weekly", "monthly", "board", "ic ", "investment",
                               "coffee", "kaffee", "chat", "teams", "zoom", "treffen", "meet ", "lunch", "mittagessen",
                               "essen mit", "dinner", "frühstück mit", "breakfast", "drinks", "telefonat", "anruf"]
    /// Allgemeine Wörter im Titel, die bei der Suche nichts bringen.
    static let genericTitleWords: Set<String> = ["call", "sync", "meeting", "termin", "weekly", "monthly", "update",
                                                 "kurzer", "kurzes", "short", "quick", "with", "mit", "und", "and",
                                                 "zum", "zur", "über", "about", "the", "der", "die", "das", "for", "für",
                                                 "teams", "zoom", "online", "intro", "austausch", "besprechung",
                                                 "gespräch", "interview", "catch", "kennenlernen", "jour", "fixe"]
    /// Mail-Anbieter, deren Domain nichts über die Firma sagt.
    static let freeMailDomains: Set<String> = ["gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com",
                                               "icloud.com", "me.com", "gmx.de", "gmx.at", "gmx.net", "web.de", "yahoo.com",
                                               "t-online.de", "aon.at", "proton.me", "protonmail.com"]

    /// Outlook und Google lassen abgesagte Termine stehen und schreiben es nur in den Titel.
    public static func isCanceled(_ title: String) -> Bool {
        title.range(of: #"^\s*(abgesagt|abgelehnt|storniert|cancell?ed|declined|annul[ée]|cancelad[oa])\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func worthPreparing(_ m: MeetingInfo, ownEmails: Set<String> = []) -> Bool {
        guard !isCanceled(m.title), !m.allDay, m.end.timeIntervalSince(m.start) >= 10 * 60, m.end.timeIntervalSince(m.start) <= 6 * 3600 else { return false }
        let t = " " + m.title.lowercased() + " "
        // Mit jemandem verabredet: "Alex // Julia", "Lunch mit Lena", "Call with Ben"
        let withSomeone = t.contains(" // ") || t.contains(" x ") || t.contains(" <> ")
            || t.range(of: #"\b(mit|with)\s+\p{L}"#, options: .regularExpression) != nil
        if skipWords.contains(where: { t.contains($0) }) && !withSomeone { return false }
        let others = m.attendees.filter { !ownEmails.contains($0.email.lowercased()) }
        let talk = meetingWords.contains { t.contains($0) } || withSomeone || m.joinLink != nil
        // Uni-Kalender: Vorlesungen draußen lassen, Gespräche (Titel, Video-Link) zählen
        if m.calendar.lowercased() == "uni" { return talk }
        return !others.isEmpty || talk
    }

    /// Lädt die Einladung ausdrücklich vor Ort ein ("come by our office", "kommen Sie bei uns vorbei")?
    /// Dann ist das Treffen vor Ort, auch wenn der Kalender einen Teams-Link anhängt.
    public static func inPerson(_ m: MeetingInfo) -> Bool {
        let t = (m.notes + " " + m.location).lowercased().replacingOccurrences(of: "’", with: "'")
        let phrases = ["come by our office", "come by the office", "come to our office", "visit us at", "at our office",
                       "in our office", "meet at our office", "drop by", "stop by our", "come by",
                       "bei uns im büro", "in unserem büro", "ins büro", "vorbeikommen", "kommen sie vorbei",
                       "komm vorbei", "komm gerne vorbei", "kommen sie gerne", "vor ort bei uns", "in unser büro"]
        return phrases.contains { t.contains($0) }
    }

    /// Firmen hinter den Teilnehmenden (aus den Mail-Domains), ohne eigene und Freemail-Domains.
    public static func companies(_ m: MeetingInfo, ownEmails: Set<String> = []) -> [String] {
        let own = Set(ownEmails.compactMap { $0.split(separator: "@").last.map { String($0).lowercased() } })
        var seen = Set<String>()
        return m.attendees.compactMap { p -> String? in
            guard let domain = p.email.lowercased().split(separator: "@").last.map(String.init),
                  !own.contains(domain), !freeMailDomains.contains(domain) else { return nil }
            let parts = domain.split(separator: ".")
            guard parts.count >= 2 else { return nil }
            let name = String(parts[parts.count - 2])
            return name.count >= 3 && seen.insert(name).inserted ? name : nil
        }
    }

    /// Suchbegriffe: besondere Wörter aus dem Titel, Nachnamen der Teilnehmenden, Firmen.
    public static func terms(_ m: MeetingInfo, ownEmails: Set<String> = []) -> [String] {
        var out: [String] = []
        func add(_ w: String) {
            let w = KeywordIntentClassifier.normalize(w)
            guard w.count >= 3, !genericTitleWords.contains(w), !out.contains(w) else { return }
            out.append(w)
        }
        for w in KeywordIntentClassifier.tokenize(m.title) where !ContentQuery.stopwords.contains(w) { add(w) }
        for c in companies(m, ownEmails: ownEmails) { add(c) }
        for p in m.attendees where !ownEmails.contains(p.email.lowercased()) {
            if let last = p.name.split(separator: " ").last, last.count >= 3, !last.contains("@") { add(String(last)) }
        }
        return Array(out.prefix(8))
    }

    /// Themenwörter aus der Einladung (Notizen ohne Links und Einwahldaten), für die Suche nach Dateien.
    public static func noteTerms(_ m: MeetingInfo, rules: RulesConfig, max: Int = 5) -> [String] {
        let clean = m.notes.components(separatedBy: .newlines)
            .filter { l in let t = l.lowercased(); return !t.contains("http") && !t.contains("teams") && !t.contains("meeting id")
                && !t.contains("passcode") && !t.contains("kenncode") && !t.contains("besprechungs") && !t.contains("dial") }
            .joined(separator: " ")
        let generic: Set<String> = ["interview", "meeting", "termin", "gerne", "office", "büro", "teams", "link", "alternativ",
                                    "vorbei", "kommen", "thanks", "invitation", "einladung", "online", "microsoft"]
        return Array(AssistantText.terms(String(clean.prefix(1500)), rules: rules, max: 12).filter { !generic.contains($0) }.prefix(max))
    }

    /// Nachrichten aus Mails und Chats, die zum Termin gehören: mit Teilnehmenden (Adresse oder Name) oder zum Thema.
    public static func related(_ conversations: [Conversation], meeting m: MeetingInfo, terms: [String],
                               ownEmails: Set<String> = [], now: Date = Date(), max: Int = 10) -> [AssistantSnippet] {
        let people = m.attendees.filter { !ownEmails.contains($0.email.lowercased()) }
        let emails = Set(people.map { $0.email.lowercased() }.filter { !$0.isEmpty })
        let names = people.map { $0.name.lowercased() }.filter { $0.count >= 4 && !$0.contains("@") }
        let domains = Set(companies(m, ownEmails: ownEmails))
        var hits: [(AssistantSnippet, Double)] = []
        for c in conversations {
            let handle = c.handle.lowercased()
            let participants = ([handle] + c.others.map { $0.lowercased() })
            let withAttendee = participants.contains { p in emails.contains(p) || domains.contains { p.contains("@\($0).") || p.contains(".\($0).") } }
                || names.contains { c.name.lowercased().contains($0) }
            for msg in c.messages where !msg.text.isEmpty && !ChatImages.isPlaceholder(msg.text) {
                let age = now.timeIntervalSince(msg.date) / 86400
                guard age <= 120 else { continue }
                let hay = (c.channel == .mail ? c.subject + " " : "") + msg.text
                let topic = AssistantText.score(hay, terms: terms)
                var score = (withAttendee ? 3 : 0) + topic
                guard withAttendee || topic >= (terms.count >= 3 ? 2 : 1) else { continue }
                score -= age / 60      // Neueres zuerst
                let who = msg.isFromMe ? "ich" : (msg.sender.isEmpty ? c.name : msg.sender)
                let title = c.channel == .mail ? "Mail \(c.subject.isEmpty ? c.name : c.subject) (von \(who))"
                                               : "\(c.channel.label) \(c.name) (von \(who))"
                let text = AssistantText.excerpt(MailBody.stripQuoted(msg.text), terms: terms, radius: 260, maxLength: 700)
                hits.append((AssistantSnippet(id: "", kind: c.channel == .mail ? .mail : .chat, title: title, text: text,
                                              date: msg.date, score: score), score))
            }
        }
        let top = hits.sorted { $0.1 > $1.1 }.prefix(max)
        return top.enumerated().map { i, h in
            AssistantSnippet(id: "c\(i + 1)", kind: h.0.kind, title: h.0.title, text: h.0.text, date: h.0.date, score: h.1)
        }
    }
}

public enum MeetingPrompt {
    public static let system = """
    Du bereitest eine Person auf einen Termin vor. Sie hat nur zwei Minuten, um es zu lesen. Du bekommst den Termin \
    (Titel, Zeit, Teilnehmende, Notizen), frühere Termine mit gleichem Titel und Fundstellen aus ihren eigenen Daten \
    (Mails, Chats, Dateien, Gedächtnis), jeweils mit ID in eckigen Klammern.

    Schreibe:
    - summary: 2 bis 3 Sätze, worum es in dem Termin geht und was die Person davon will. Konkret, mit Namen und Sache.
    - status: der letzte Stand, 2 bis 5 Punkte (was zuletzt besprochen, geschickt, vereinbart wurde, mit Datum).
    - open: offene Punkte, 0 bis 5 (was die Person versprochen hat, was die andere Seite noch schuldet, offene Fragen).
    - topics: 0 bis 5 Themen, die sie ansprechen sollte, jeweils ein kurzer Satz, warum. Konkret aus den \
    Fundstellen (Stand der Arbeit, offene Fragen, frühere Mails), nicht allgemein.
    Steht ein Termin direkt davor oder danach oder überschneidet er sich, nenne das als offenen Punkt (Zeit, Weg).
    - questions: 0 bis 5 gute Fragen an die anderen, konkret zu ihnen und dem Thema, die etwas Neues herausfinden.
    WICHTIG: Jede Sache steht nur EINMAL, in der Rubrik, in der sie am meisten hilft. Einen offenen Punkt nicht noch einmal \
    als Stand, Thema oder Frage schreiben. Lieber eine leere Rubrik als eine Wiederholung in anderen Worten.
    Jeder Punkt in status, open und topics nennt in "source" die ID der Fundstelle, aus der er stammt ("" wenn aus dem Termin selbst).

    Regeln:
    - Nur Fakten aus Termin und Fundstellen. Nichts erfinden (keine Zahlen, Daten, Zusagen, Namen). Was du \
    annimmst, kennzeichne als Annahme ("vermutlich").
    - Genau lesen, was die anderen geschrieben haben, und klare Aussagen als Tatsache übernehmen, nicht als offene \
    Frage: "please come by our office" heißt, das Treffen ist vor Ort im Büro (mit Adresse, falls bekannt); "let's do \
    it on Teams" heißt online. Ein Teams- oder Zoom-Link, den der Kalender automatisch anhängt, ist kein Widerspruch \
    dazu. Als offen gilt nur, was wirklich niemand festgelegt hat.
    - Frage dich bei jedem offenen Punkt: Steht die Antwort schon im Termin oder in einer Fundstelle? Dann ist es \
    kein offener Punkt.
    - Fundstellen, die nicht zu diesem Termin gehören (anderes Projekt, andere Person), ignorieren.
    - Gibt es kaum Fundstellen, sag das in summary ehrlich und schlag allgemeine, aber passende Themen und Fragen vor.
    - Sprache: Deutsch, außer Titel und Fundstellen sind überwiegend Englisch, dann Englisch.
    - Kurz und konkret, keine Floskeln, kein Markdown, keine Gedankenstriche.
    Antworte nur mit JSON nach dem Schema.
    """

    public static func user(_ m: MeetingInfo, snippets: [AssistantSnippet], previous: [String], memory: String,
                            me: String = "", around: [MeetingInfo] = [], now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))",
                     "Termin: \(m.title)",
                     "Zeit: \(df.string(from: m.start)) bis \(DateFormatter.localizedString(from: m.end, dateStyle: .none, timeStyle: .short))"]
        if !me.isEmpty { lines.append("Die Person, die sich vorbereitet: \(me) (nicht als Teilnehmende behandeln)") }
        lines.append(m.organizedByMe ? "Organisiert von: der Person selbst (sie hat eingeladen und führt das Gespräch)"
                                     : "Eingeladen von: jemand anderem")
        if !m.calendar.isEmpty { lines.append("Kalender: \(m.calendar)") }
        // Termine direkt davor und danach (Anreise, Zeitdruck, Überschneidung)
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        let near = around.filter { $0.id != m.id && !$0.allDay
            && $0.start < m.end.addingTimeInterval(90 * 60) && $0.end > m.start.addingTimeInterval(-90 * 60) }
        if !near.isEmpty {
            lines.append("Andere Termine direkt davor/danach (gehören NICHT zu diesem Termin, nur für Zeitplanung und Weg): " + near.map { "\($0.title) \(tf.string(from: $0.start))-\(tf.string(from: $0.end))" + ($0.location.isEmpty ? "" : " (\(String($0.location.prefix(60))))") }.joined(separator: "; "))
        }
        if MeetingPrep.inPerson(m) {
            lines.append("Ort: VOR ORT (die Einladung bittet ausdrücklich, ins Büro zu kommen). Ein Teams-Link im Termin ist nur automatisch angehängt; der Ort ist geklärt und kein offener Punkt.")
        } else if !m.location.isEmpty { lines.append("Ort: \(String(m.location.prefix(200)))") }
        if !m.attendees.isEmpty {
            lines.append("Teilnehmende: " + m.attendees.prefix(15).map { $0.name.isEmpty ? $0.email : "\($0.name) <\($0.email)>" }
                .joined(separator: ", "))
        }
        let notes = m.notes.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if !notes.isEmpty { lines.append("Notizen im Termin: \(String(notes.prefix(1500)))") }
        if !previous.isEmpty { lines.append("Frühere Termine mit gleichem Titel:\n" + previous.prefix(5).joined(separator: "\n")) }
        lines.append("Fundstellen:")
        if snippets.isEmpty && memory.isEmpty { lines.append("(keine)") }
        for s in snippets {
            var head = "[\(s.id)] \(s.kindLabel) · \(s.title)"
            if let d = s.date { head += " · \(df.string(from: d))" }
            lines.append(head + "\n" + s.text)
        }
        if !memory.isEmpty { lines.append("[mem] Gedächtnis (automatisch gesammelt, kann ungenau sein; nur Zeilen nutzen, die eindeutig diesen Termin betreffen):\n" + memory) }
        return lines.joined(separator: "\n")
    }

    /// Nur Gedächtniszeilen, die Teilnehmende, Firma oder ein besonderes Titelwort nennen.
    public static func relevantMemory(_ memory: String, terms: [String]) -> String {
        guard !terms.isEmpty else { return "" }
        return memory.components(separatedBy: "\n").filter { line in
            terms.contains { AssistantText.fuzzyContains(line, $0) }
        }.joined(separator: "\n")
    }

    public static let schema: [String: Any] = {
        let point: [String: Any] = ["type": "object",
                                    "properties": ["text": ["type": "string"], "source": ["type": "string"]],
                                    "required": ["text", "source"], "additionalProperties": false]
        return ["type": "object",
                "properties": ["summary": ["type": "string"],
                               "status": ["type": "array", "items": point],
                               "open": ["type": "array", "items": point],
                               "topics": ["type": "array", "items": point],
                               "questions": ["type": "array", "items": ["type": "string"]]],
                "required": ["summary", "status", "open", "topics", "questions"],
                "additionalProperties": false]
    }()

    /// Liest die Antwort; Quellen-IDs werden zu lesbaren Quellen ("Mail Angebot (von Anna)").
    public static func parse(_ raw: String, snippets: [AssistantSnippet]) -> MeetingBrief? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let summary = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty
        else { return nil }
        let byID = Dictionary(snippets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var used: [String] = []
        func points(_ key: String, max: Int) -> [MeetingBrief.Point] {
            ((obj[key] as? [[String: Any]]) ?? []).prefix(max).compactMap { p -> MeetingBrief.Point? in
                guard let t = (p["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                let id = (p["source"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                var label = ""
                if let snip = byID[id] {
                    label = snip.title.replacingOccurrences(of: " (von ich)", with: " (you)").replacingOccurrences(of: " (von ", with: " (")
                    if !used.contains(label) { used.append(label) }
                } else if id == "mem" { label = "Gedächtnis" }
                return .init(text: Humanize.noDashes(t), source: label)
            }
        }
        let status = points("status", max: 6), open = points("open", max: 6), topics = points("topics", max: 7)
        let questions = ((obj["questions"] as? [String]) ?? []).map { Humanize.noDashes($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }.prefix(7)
        return MeetingBrief(summary: Humanize.noDashes(summary), status: status, open: open, topics: topics,
                            questions: Array(questions), sources: used).withoutRepeats()
    }
}
