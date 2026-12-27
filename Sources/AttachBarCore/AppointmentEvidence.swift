import Foundation

/// Prüft jeden Termin aus dem Modell gegen die Unterhaltung. Modelle schreiben gern Beispiele oder Vermutungen ab:
/// Uhrzeit und Tag müssen dort wirklich stehen, sonst gibt es keinen Vorschlag. Titel, Ort und Zitat, die nicht
/// belegt sind, werden ersetzt oder geleert.
public enum AppointmentEvidence {
    public static func checked(_ a: AppointmentSuggestion, in c: Conversation, limit: Int = 20, calendar: Calendar = .current) -> AppointmentSuggestion? {
        let msgs = c.messages.filter { !$0.text.isEmpty }.suffix(limit).map { $0 }
        let at = calendar.component(.hour, from: a.start) * 60 + calendar.component(.minute, from: a.start)
        let hits = msgs.indices.filter { i in
            // Einladungen aus anderen Zeitzonen: Die Uhrzeit ist umgerechnet, nur der Tag lässt sich prüfen
            let zone = AppointmentDetect.isInvite(msgs[i].text) && matches(#"\b(GMT|UTC|EST|EDT|PST|PDT|CST|CDT|BST|ET|PT)\b"#, msgs[i].text)
            return zone || times(msgs[i].text).contains(at)
        }
        var a = a, hit = hits.last { i in
            let named = msgs[max(0, i - 5)...min(msgs.count - 1, i + 3)].filter { namesDay($0.text) }
            if named.isEmpty { return calendar.isDate(a.start, inSameDayAs: msgs[i].date) }
            return named.contains { supports($0.text, sent: $0.date, day: a.start, calendar) }
        }
        if hit == nil {
            // Uhrzeit stimmt, Tag nicht: Das kleine Modell verrechnet sich bei "morgen" und beim Jahreswechsel. Steht im
            // Text genau ein Tag, gilt der.
            for i in hits.reversed() {
                guard let m = msgs[max(0, i - 5)...i].last(where: { namesDay($0.text) }) else { continue }
                let found = days(m.text, sent: m.date, calendar)
                guard found.count == 1, let day = found.first, let start = calendar.date(bySettingHour: at / 60, minute: at % 60, second: 0, of: day) else { continue }
                a = AppointmentSuggestion(conversationID: a.conversationID, channel: a.channel, who: a.who, title: a.title, start: start,
                                          end: start.addingTimeInterval(a.end.timeIntervalSince(a.start)), location: a.location, quote: a.quote, status: a.status, createdAt: a.createdAt)
                hit = i
                break
            }
        }
        guard let hit else { return nil }

        var out = a
        if !quoted(a.quote, msgs) { out.quote = excerpt(msgs[hit].text) }
        let known = words(([c.name, c.subject, c.handle] + msgs.flatMap { [$0.sender, $0.text] }).joined(separator: " "))
        func isKnown(_ w: String) -> Bool { known.contains(w) || (w.count >= 5 && known.contains { $0.hasPrefix(w.prefix(4)) }) }
        // "Interview mit Petra Keller": Wer genannt wird, muss vorkommen
        if let r = a.title.range(of: #"(?i)\b(mit|with|und|and|x|//)\s+"#, options: .regularExpression) {
            let names = a.title[r.upperBound...].split { !$0.isLetter }.map(String.init).filter { $0.first?.isUppercase == true && $0.count >= 3 }
            if !names.isEmpty, !names.contains(where: { isKnown($0.lowercased()) }) { out.title = c.isGroup ? "Termin (\(c.name))" : "Termin mit \(c.name)" }
        }
        let place = a.location.lowercased()
        if !place.isEmpty, !["google meet", "teams", "zoom", "telefon", "phone", "webex", "video"].contains(where: { place.contains($0) }),
           !words(place).contains(where: { $0.count >= 3 && isKnown($0) }) { out.location = "" }
        return out
    }

    // MARK: Uhrzeiten

    /// Alle im Text genannten Uhrzeiten in Minuten seit Mitternacht. "3 Uhr" kann auch 15 Uhr meinen.
    static func times(_ text: String) -> Set<Int> {
        var out: Set<Int> = []
        func add(_ h: Int, _ m: Int, half: String = "") {
            guard (0...24).contains(h), (0..<60).contains(m) else { return }
            let pm = half.hasPrefix("p"), am = half.hasPrefix("a")
            if pm { out.insert((h % 12 + 12) * 60 + m) } else if am { out.insert(h % 12 * 60 + m) } else {
                out.insert(h % 24 * 60 + m)
                if h >= 1 && h < 12 { out.insert((h + 12) * 60 + m) }
            }
        }
        // 14:30, 14.30, "11 30", "14:30-15:00", "2:30 pm"
        for g in groups(#"(?<![\d.,])([01]?\d|2[0-4])(?:[:.]([0-5]\d)| (00|15|30|45))(?!\d)\s?([ap])?\.?(?:m\b)?"#, text) { add(Int(g[1]) ?? -1, Int(g[2].isEmpty ? g[3] : g[2]) ?? 0, half: g[4]) }
        // "15 Uhr", "15h", "3 pm", "15 bis 16 Uhr", "2-4 pm"
        for g in groups(#"(?<![\d.,:])([01]?\d|2[0-4])(?:\s?(?:bis|-|–|to|oder|or|/)\s?([01]?\d|2[0-4]))?\s?(uhr|h\b|[ap]\.?m\b)"#, text) {
            for n in [g[1], g[2]] where !n.isEmpty { add(Int(n) ?? -1, 0, half: g[3].hasPrefix("u") || g[3] == "h" ? "" : g[3]) }
        }
        // "um 15", "gegen 2e", "ab 18", "at 3"
        for g in groups(#"\b(?:um|gegen|ab|von|at|around|from)\s+([01]?\d|2[0-4])(?![\d.:,%])"#, text) { add(Int(g[1]) ?? -1, 0) }
        let names = ["eins": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9, "zehn": 10, "elf": 11, "zwölf": 12]
        for g in groups(#"\b(halb|viertel nach|viertel vor|dreiviertel|um|gegen|ab)\s+(\d{1,2}|eins|zwei|drei|vier|fünf|sechs|sieben|acht|neun|zehn|elf|zwölf)\b"#, text) {
            guard let h = Int(g[2]) ?? names[g[2]] else { continue }
            switch g[1] {
            case "halb": add(h - 1, 30); if h == 1 { add(12, 30) }
            case "viertel nach": add(h, 15)
            case "viertel vor", "dreiviertel": add(h - 1, 45); if h == 1 { add(12, 45) }
            default: if Int(g[2]) == nil { add(h, 0) }
            }
        }
        // Die ganze Nachricht ist nur die Zahl ("15?", "dann 16")
        if let g = groups(#"^\s*(?:dann|ja|ok|okay)?,?\s*([01]?\d|2[0-4])\s*[?!.]*\s*$"#, text).first { add(Int(g[1]) ?? -1, 0) }
        if matches(#"\b(mittags?|noon)\b"#, text) { out.insert(720) }
        return out
    }

    // MARK: Tage

    private static let weekdays: [(Int, String)] = [(1, "sonntag|sunday"), (2, "montag|monday"), (3, "dienstag|tuesday"), (4, "mittwoch|wednesday"),
                                                    (5, "donnerstag|thursday"), (6, "freitag|friday"), (7, "samstag|sonnabend|saturday")]
    private static let short: [(Int, String)] = [(1, "So|Sun"), (2, "Mo|Mon"), (3, "Di|Tue"), (4, "Mi|Wed"), (5, "Do|Thu"), (6, "Fr|Fri"), (7, "Sa|Sat")]
    private static let months = ["jan", "feb", "m(?:är|ar|rz)", "apr", "ma[iy]", "jun", "jul", "aug", "sep", "o[kc]t", "nov", "de[zc]"]
    private static let relative: [(String, ClosedRange<Int>)] = [
        ("heute|today|tonight|gleich|nachher", 0...0), ("übermorgen|day after tomorrow", 2...2), ("morgen|tomorrow", 1...1),
        ("nächste woche|next week|kommende woche", 1...14), ("wochenende|weekend", 0...9),
    ]

    static func namesDay(_ t: String) -> Bool {
        !dates(t).isEmpty || weekdays.contains { matches("\\b(\($0.1))", t) } || relative.contains { matches("(?<!guten )\\b(\($0.0))\\b", t) } || short.contains { matches("\\b(\($0.1))\\b", t, exact: true) }
    }

    /// Kann dieser Text, zu dieser Zeit geschrieben, den Tag meinen?
    static func supports(_ t: String, sent: Date, day: Date, _ cal: Calendar) -> Bool {
        let d = cal.dateComponents([.day, .month, .weekday], from: day)
        let ahead = cal.dateComponents([.day], from: cal.startOfDay(for: sent), to: cal.startOfDay(for: day)).day ?? -1
        if (-1...200).contains(ahead), dates(t).contains(where: { $0.day == d.day && ($0.month == nil || $0.month == d.month) }) { return true }
        if (0...14).contains(ahead) {
            if weekdays.contains(where: { $0.0 == d.weekday && matches("\\b(\($0.1))", t) }) { return true }
            if short.contains(where: { $0.0 == d.weekday && matches("\\b(\($0.1))\\b", t, exact: true) }) { return true }
        }
        return relative.contains { $0.1.contains(ahead) && matches("(?<!guten )\\b(\($0.0))\\b", t) }
    }

    /// Die Tage, die der Text nennt, vom Datum der Nachricht aus. Ein ausgeschriebenes Datum geht vor ("Montag, den 4. Januar").
    static func days(_ t: String, sent: Date, _ cal: Calendar) -> Set<Date> {
        let today = cal.startOfDay(for: sent)
        func after(_ n: Int) -> Date { cal.startOfDay(for: cal.date(byAdding: .day, value: n, to: today) ?? today) }
        let named = dates(t)
        if !named.isEmpty {
            return Set(named.compactMap { d in
                (0...200).map(after).first { let c = cal.dateComponents([.day, .month], from: $0); return c.day == d.day && (d.month == nil || c.month == d.month) }
            })
        }
        var out: Set<Date> = []
        for n in 1...7 {
            let w = cal.component(.weekday, from: after(n))
            if weekdays.contains(where: { $0.0 == w && matches("\\b(\($0.1))", t) }) || short.contains(where: { $0.0 == w && matches("\\b(\($0.1))\\b", t, exact: true) }) { out.insert(after(n)) }
        }
        for (words, range) in relative where range.count == 1 && matches("(?<!guten )\\b(\(words))\\b", t) { out.insert(after(range.lowerBound)) }
        return out
    }

    /// "4.1.", "04.01.2027", "4. Januar", "January 4", "2027-01-04", "am 4."
    private static func dates(_ t: String) -> [(day: Int, month: Int?)] {
        var out: [(day: Int, month: Int?)] = []
        for g in groups(#"(?<![\d.:])(\d{1,2})\.\s?(\d{1,2})(?:\.|(?![\d:]))(?!\s?uhr)"#, t) { if let d = Int(g[1]), let m = Int(g[2]), (1...31).contains(d), (1...12).contains(m) { out.append((d, m)) } }
        for g in groups(#"\b\d{4}-(\d{2})-(\d{2})\b"#, t) { if let d = Int(g[2]), let m = Int(g[1]) { out.append((d, m)) } }
        for (i, m) in months.enumerated() {
            for g in groups("\\b(\\d{1,2})(?:\\.|st|nd|rd|th)?\\s?(?:of )?(?:\(m))[a-zä]*\\b", t) + groups("\\b(?:\(m))[a-zä]*\\.?\\s(\\d{1,2})(?!\\d|:)", t) { if let d = Int(g[1]), (1...31).contains(d) { out.append((d, i + 1)) } }
        }
        for g in groups(#"\b(?:am|den|the)\s(\d{1,2})(?:\.|st|nd|rd|th)(?!\s?\d)"#, t) { if let d = Int(g[1]), (1...31).contains(d) { out.append((d, nil)) } }
        return out
    }

    // MARK: Text

    private static func quoted(_ q: String, _ msgs: [InboxMessage]) -> Bool {
        let want = words(q)
        guard !want.isEmpty else { return false }
        let flat = want.joined(separator: " ")
        return msgs.contains { m in
            let have = words(m.text)
            if (" " + have.joined(separator: " ") + " ").contains(" " + flat + " ") { return true }
            // leicht gekürzt oder geglättet, aber nur bei längeren Zitaten
            let set = Set(have)
            return want.count >= 6 && m.text.count <= q.count * 6 && Double(want.filter(set.contains).count) >= 0.85 * Double(want.count)
        }
    }

    /// Die Zeile mit der Uhrzeit.
    private static func excerpt(_ t: String) -> String {
        let line = t.split(separator: "\n").map(String.init).first { !times($0).isEmpty } ?? t
        return String(line.trimmingCharacters(in: .whitespaces).prefix(100))
    }

    private static func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    private static func matches(_ p: String, _ s: String, exact: Bool = false) -> Bool {
        s.range(of: p, options: exact ? .regularExpression : [.regularExpression, .caseInsensitive]) != nil
    }

    private static func groups(_ p: String, _ s: String) -> [[String]] {
        guard let r = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return [] }
        return r.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { s[$0].lowercased() } ?? "" }
        }
    }
}
