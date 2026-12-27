import Foundation

/// Termine, die man in einem Chat oder einer Mail ausgemacht hat ("Passt, Donnerstag 14 Uhr im Café"): AttachBar
/// schlägt sie für den Kalender vor, eingetragen wird erst nach Bestätigung.
public struct AppointmentSuggestion: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case pending, added, dismissed }

    public let id: String
    public let conversationID: String
    public let channel: Channel
    /// Mit wem (Chat- oder Absendername).
    public let who: String
    public var title: String
    public var start: Date
    public var end: Date
    public var location: String
    /// Kurzes Zitat, aus dem der Termin stammt.
    public var quote: String
    public var status: Status
    public let createdAt: Date

    public init(conversationID: String, channel: Channel, who: String, title: String, start: Date, end: Date,
                location: String, quote: String, status: Status = .pending, createdAt: Date = Date()) {
        // Gleicher Chat, gleicher Beginn: derselbe Termin (auch wenn das Modell den Titel anders formuliert)
        self.id = conversationID + "|" + String(Int(start.timeIntervalSince1970 / 60))
        self.conversationID = conversationID; self.channel = channel; self.who = who; self.title = title
        self.start = start; self.end = end; self.location = location; self.quote = quote
        self.status = status; self.createdAt = createdAt
    }

    /// "Do 17.12., 14:00 bis 15:00"
    public var whenText: String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d.M., HH:mm"
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        return df.string(from: start) + " bis " + tf.string(from: end)
    }
}

public enum AppointmentDetect {
    static let agreeWords = ["passt", "perfekt", "abgemacht", "gerne", "gern", "super", "klingt gut", "machen wir",
                             "bis dann", "bis morgen", "bis später", "bestätigt", "bestätige", "geht klar", "top",
                             "ok", "okay", "alles klar", "dann so", "sehr gut", "freu mich", "freue mich", "einverstanden",
                             "sounds good", "works for me", "that works", "perfect", "great", "see you", "confirmed",
                             "deal", "sure", "fine", "looking forward"]
    static let timePattern = try! NSRegularExpression(
        pattern: #"\b([01]?\d|2[0-3])([:.][0-5]\d)?\s?(uhr|h\b|am\b|pm\b)|\b([01]?\d|2[0-3])[:.][0-5]\d\b|\b(um|gegen|ab)\s([01]?\d|2[0-3])\b(?![.,%])|\b([01]?\d|2[0-3])\s(15|30|45)\b"#,
        options: [.caseInsensitive])
    static let dayWords = ["heute", "morgen", "übermorgen", "montag", "dienstag", "mittwoch", "donnerstag", "freitag",
                           "samstag", "sonntag", "nächste woche", "today", "tomorrow", "monday", "tuesday", "wednesday",
                           "thursday", "friday", "saturday", "sunday", "next week"]

    public static func mentionsTime(_ text: String) -> Bool {
        let r = NSRange(text.startIndex..., in: text)
        return timePattern.firstMatch(in: text, range: r) != nil
    }

    public static func mentionsDay(_ text: String) -> Bool {
        let l = text.lowercased()
        return dayWords.contains { l.contains($0) }
            || l.range(of: #"\b\d{1,2}\.\s?\d{1,2}\.?"#, options: .regularExpression) != nil
    }

    /// Einladung mit festem Termin: Video-Link oder Kalendereinladung. Die gilt ohne Zusage als ausgemacht.
    static let inviteMarkers = ["meet.google.com", "zoom.us/j", "zoom.us/my", "teams.microsoft.com/l/meetup-join",
                                "teams.live.com/meet", "webex.com/meet", "whereby.com", "calendar.google.com/calendar/event",
                                "join with google meet", "google meet joining info", "mit google meet teilnehmen",
                                "invitation from google calendar", "einladung von google kalender", "invitation:", "einladung:",
                                "updated invitation", "aktualisierte einladung", "join zoom meeting", "microsoft teams meeting",
                                "microsoft teams-besprechung"]

    public static func isInvite(_ text: String) -> Bool {
        let l = text.lowercased()
        return inviteMarkers.contains { l.contains($0) }
    }

    static func agrees(_ text: String) -> Bool {
        let l = " " + text.lowercased() + " "
        return agreeWords.contains { w in
            l.range(of: "(^|[^a-zäöüß])" + NSRegularExpression.escapedPattern(for: w) + "($|[^a-zäöüß])",
                    options: .regularExpression) != nil
        }
    }

    /// Unterhaltungen, in denen in den letzten Tagen vermutlich ein Termin ausgemacht wurde: eine Uhrzeit und ein Tag
    /// wurden genannt, und danach hat jemand zugestimmt. Billiger Vorfilter vor dem Modell.
    public static func candidates(_ convs: [Conversation], now: Date = Date(), days: Double = 3) -> [Conversation] {
        let since = now.addingTimeInterval(-days * 86400)
        return convs.filter { c in
            let recent = c.messages.filter { $0.date >= since && !$0.text.isEmpty }
            // Einladung (Meet-/Zoom-/Teams-Link, Kalendereinladung) mit Uhrzeit: fester Termin, auch ohne Zusage
            if recent.contains(where: { !$0.isFromMe && isInvite($0.text) && mentionsTime($0.text) }) { return true }
            // Uhrzeit in einer Nachricht, der Tag darf auch kurz davor genannt sein ("Donnerstag?" "Ja, 14 Uhr")
            guard let idx = recent.indices.first(where: { i in
                mentionsTime(recent[i].text)
                    && (c.channel == .mail || recent[max(recent.startIndex, i - 3)...i].contains { mentionsDay($0.text) })
            }) else { return false }
            // Mail: Einladungen mit Uhrzeit und Bestätigung in derselben Mail sind häufig
            let rest = recent[idx...]
            return rest.contains { agrees($0.text) } && (rest.count >= 2 || c.channel == .mail)
        }
    }

    /// Derselbe Termin aus zwei Quellen (Einladung und aktualisierte Einladung, Mail und Chat)?
    public static func same(_ a: AppointmentSuggestion, _ b: AppointmentSuggestion) -> Bool {
        guard abs(a.start.timeIntervalSince(b.start)) <= 5 * 60 else { return false }
        if a.title.lowercased() == b.title.lowercased() { return true }
        return !a.location.isEmpty && a.location == b.location
    }

    /// Kennung des Stands einer Unterhaltung: nur neu prüfen, wenn etwas dazukam.
    public static func signature(_ c: Conversation) -> String { c.id + "|" + (c.messages.last?.id ?? "") }

    /// Steht der Termin schon im Kalender? Gleicher Beginn (±20 Min.) oder ähnlicher Titel am selben Tag.
    public static func alreadyInCalendar(_ s: AppointmentSuggestion, events: [MeetingInfo]) -> Bool {
        let words = Set(s.title.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 4 })
        let who = s.who.lowercased().split(separator: " ").first.map(String.init) ?? ""
        return events.contains { e in
            if abs(e.start.timeIntervalSince(s.start)) <= 20 * 60 { return true }
            guard Calendar.current.isDate(e.start, inSameDayAs: s.start) else { return false }
            let t = e.title.lowercased()
            return words.contains { t.contains($0) } || (who.count >= 3 && t.contains(who))
        }
    }
}

public enum AppointmentPrompt {
    public static let system = """
    Du liest einen Chat oder eine Mail einer Person ("ich" = ihre eigenen Nachrichten). Finde Termine, die BEIDE Seiten \
    fest ausgemacht haben: ein konkreter Tag und eine Uhrzeit, und die andere Seite hat zugestimmt (oder die Person \
    selbst hat einem Vorschlag zugestimmt). Nur Termine in der Zukunft (siehe "Jetzt").

    Einladungen zählen als fest ausgemacht, auch ohne Antwort: eine Kalendereinladung oder eine Nachricht mit \
    festem Tag, Uhrzeit und Video-Link (Google Meet, Zoom, Teams). Bei aktualisierten Einladungen nur die neueste Zeit.

    Nicht aufnehmen: bloße Vorschläge ohne Zusage, abgesagte oder verschobene Termine (dann nur den neuen, falls \
    zugesagt), Fristen ("bis Freitag schicken"), Öffnungszeiten, Termine, die schon vorbei sind.

    Felder:
    - title: kurz und konkret, wie man ihn in den Kalender schreibt ("Kaffee mit Lena", "Call mit Ben zu Projekt B"). \
    Ohne Datum im Titel.
    - date: JJJJ-MM-TT. Relative Angaben ("morgen", "Donnerstag") vom Datum der Nachricht aus rechnen, in der sie \
    stehen, nicht von "Jetzt".
    - start: HH:MM (24 h). end: HH:MM, nur wenn genannt, sonst "".
    - location: Ort. Bei Videocalls der Link selbst, falls er im Text steht (z. B. https://meet.google.com/abc-defg-hij), \
    sonst "Google Meet"/"Teams"/"Zoom"/"Telefon". Sonst "". Nie Wörter wie "Kalendereinladung" oder "Einladung" als Ort.
    - quote: die Stelle, in der zugesagt wurde, wörtlich, höchstens 100 Zeichen.
    Keine Gedankenstriche. Antworte nur mit JSON: {"appointments":[{"title":"…","date":"…","start":"…","end":"…",\
    "location":"…","quote":"…"}]}. Kein fester Termin: {"appointments":[]}.
    """

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "appointments": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string"], "date": ["type": "string"], "start": ["type": "string"],
                        "end": ["type": "string"], "location": ["type": "string"], "quote": ["type": "string"],
                    ],
                    "required": ["title", "date", "start", "end", "location", "quote"],
                ],
            ],
        ],
        "required": ["appointments"],
    ]

    public static func user(_ c: Conversation, now: Date = Date(), limit: Int = 20) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))",
                     "\(c.channel.label) mit: \(c.name)" + (c.subject.isEmpty ? "" : " · Betreff: \(c.subject)"),
                     "Nachrichten (älteste zuerst):"]
        for m in c.messages.suffix(limit) where !m.text.isEmpty {
            let who = m.isFromMe ? "ich" : (m.sender.isEmpty ? c.name : m.sender)
            lines.append("[\(df.string(from: m.date))] \(who): \(String(m.text.prefix(c.channel == .mail ? 1500 : 400)))")
        }
        return lines.joined(separator: "\n")
    }

    public static func parse(_ raw: String, conversation c: Conversation, now: Date = Date()) -> [AppointmentSuggestion] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["appointments"] as? [[String: Any]] else { return [] }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return list.compactMap { a in
            let title = Humanize.noDashes((a["title"] as? String ?? "").trimmingCharacters(in: .whitespaces))
            let date = (a["date"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let startS = (a["start"] as? String ?? "").replacingOccurrences(of: ".", with: ":")
            guard !title.isEmpty, let start = df.date(from: date + " " + startS) else { return nil }
            var end = start.addingTimeInterval(3600)
            let endS = (a["end"] as? String ?? "").replacingOccurrences(of: ".", with: ":")
            if !endS.isEmpty, let e = df.date(from: date + " " + endS), e > start, e < start.addingTimeInterval(12 * 3600) { end = e }
            let found = AppointmentSuggestion(conversationID: c.id, channel: c.channel, who: c.name, title: title,
                                         start: start, end: end,
                                         location: (a["location"] as? String ?? "").trimmingCharacters(in: .whitespaces),
                                         quote: String((a["quote"] as? String ?? "").prefix(140)))
            // Erst prüfen, dann die Zukunft: Die Prüfung berichtigt einen falsch gerechneten Tag
            guard let ok = AppointmentEvidence.checked(found, in: c), ok.start > now.addingTimeInterval(-3600), ok.start < now.addingTimeInterval(180 * 86400) else { return nil }
            return ok
        }
    }
}
