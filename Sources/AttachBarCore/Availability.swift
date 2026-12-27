import Foundation

/// Findet die Tage, um die es in einem Text geht ("week of December 14th", "am 3. Dezember", "next Tuesday",
/// "nächste Woche"), damit die Antwort echte freie Zeiten an genau diesen Tagen nennen kann.
public enum DateMentions {
    private static let monthsDE = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august",
                                   "september", "oktober", "november", "dezember"]
    private static let weekdaysDE = ["sonntag", "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag"]
    private static let weekdaysEN = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let monthsEN = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                                   "october", "november", "december"]

    /// Werktage eines Zeitraums im Text. Ohne Monat: der aktuelle, oder der nächste, wenn der Tag schon vorbei ist.
    static func rangeDays(_ lower: String, today: Date, calendar cal: Calendar) -> [Date] {
        let months = (monthsDE + monthsEN).map { String($0.prefix(3)) }.joined(separator: "|")
        let m = "(?:\\s*(?:(\\d{1,2})\\.|(\(months))[a-zä]*\\.?))?"
        let pattern = "(?:zwischen|vom|von|ab|between|from)\\s+(?:dem\\s+|the\\s+)?(?:(\(months))[a-zä]*\\.?\\s+)?(\\d{1,2})(?:\\.|st|nd|rd|th)?\(m)"
            + "\\s*(?:und|bis|and|to|until|-|–)\\s*(?:zum\\s+|dem\\s+|the\\s+)?(?:(\(months))[a-zä]*\\.?\\s+)?(\\d{1,2})(?:\\.|st|nd|rd|th)?\(m)"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let names = monthsDE.map { String($0.prefix(3)) } + monthsEN.map { String($0.prefix(3)) }
        func month(_ match: NSTextCheckingResult, number: Int, name: [Int]) -> Int? {
            if let r = Range(match.range(at: number), in: lower), let n = Int(lower[r]), (1...12).contains(n) { return n }
            for i in name {
                if let r = Range(match.range(at: i), in: lower), let idx = names.firstIndex(of: String(lower[r].prefix(3))) { return idx % 12 + 1 }
            }
            return nil
        }
        var out: [Date] = []
        for match in re.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
            guard let a = Range(match.range(at: 2), in: lower), let b = Range(match.range(at: 6), in: lower),
                  let d1 = Int(lower[a]), let d2 = Int(lower[b]), (1...31).contains(d1), (1...31).contains(d2) else { continue }
            // Gruppen: 1 Monat vor Tag 1, 2 Tag 1, 3/4 Monat nach Tag 1, 5 Monat vor Tag 2, 6 Tag 2, 7/8 Monat nach Tag 2
            let m2 = month(match, number: 7, name: [8, 5])
            let m1 = month(match, number: 3, name: [4, 1]) ?? m2
            let thisDay = cal.component(.day, from: today), thisMonth = cal.component(.month, from: today)
            var year = cal.component(.year, from: today)
            let startMonth = m1 ?? (d1 >= thisDay ? thisMonth : thisMonth % 12 + 1)
            if startMonth < thisMonth { year += 1 }
            guard let start = cal.date(from: DateComponents(year: year, month: startMonth, day: d1)) else { continue }
            let endMonth = m2 ?? (d2 >= d1 ? startMonth : startMonth % 12 + 1)
            var endYear = year
            if endMonth < startMonth { endYear += 1 }
            guard var end = cal.date(from: DateComponents(year: endYear, month: endMonth, day: d2)), end >= start else { continue }
            if cal.dateComponents([.day], from: start, to: end).day ?? 0 > 31 { end = cal.date(byAdding: .day, value: 31, to: start)! }
            var d = start
            while d <= end {
                let wd = cal.component(.weekday, from: d)
                if wd != 1, wd != 7, d >= today { out.append(d) }
                d = cal.date(byAdding: .day, value: 1, to: d)!
            }
        }
        return out
    }

    /// Tagesanfänge, sortiert, höchstens `limit`. Wochenangaben werden zu Mo bis Fr.
    public static func days(in text: String, now: Date = Date(), calendar cal: Calendar = .current, limit: Int = 10) -> [Date] {
        let lower = text.lowercased()
        let today = cal.startOfDay(for: now)
        var out = Set<Date>()

        func future(_ d: Date) -> Date {
            var d = cal.startOfDay(for: d)
            // Ohne Jahr erkannte Daten in der Vergangenheit meinen das nächste Jahr
            while d < today, let n = cal.date(byAdding: .year, value: 1, to: d) { d = n }
            return d
        }
        func week(of d: Date) -> [Date] {
            var c = cal
            c.firstWeekday = 2
            guard let start = c.dateInterval(of: .weekOfYear, for: d)?.start else { return [d] }
            return (0..<5).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        }
        func add(_ d: Date, isWeek: Bool) {
            for day in isWeek ? week(of: d) : [d] where day >= today { out.insert(cal.startOfDay(for: day)) }
        }
        func weekContext(before idx: String.Index) -> Bool {
            let head = String(lower[..<idx].suffix(16))
            return ["week of", "week of the", "woche vom", "woche des", "woche ab", "woche um den", "kw"].contains { head.contains($0) }
        }

        // Zeiträume: "zwischen dem 16. und dem 22.", "vom 16. bis 22.12.", "between Dec 16 and Dec 22"
        // -> alle Werktage dazwischen (die Ränder allein reichen für Terminvorschläge nicht)
        for d in rangeDays(lower, today: today, calendar: cal) { out.insert(d) }

        // Englisch (und vieles andere) über den Datumsdetektor von macOS
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            let ns = text as NSString
            for m in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                // "16. und 22. Dezember" liest er als Zeitraum vom 16. Januar an: so lange Spannen meint niemand
                guard let d = m.date, m.duration < 31 * 86400, let r = Range(m.range, in: text) else { continue }
                // Nur echte Daten ("December 16", "12/16"); Wochentage und "morgen" regeln die Zeilen unten selbst,
                // reine Uhrzeiten ("2–4 pm") sind kein Tag
                let found = text[r].lowercased()
                let hasMonth = (monthsDE + Self.monthsEN).contains { found.contains($0.prefix(3)) }
                guard found.contains(where: \.isNumber),
                      hasMonth || found.range(of: "\\d{1,2}[./-]\\d{1,2}", options: .regularExpression) != nil else { continue }
                let fixed = future(d)
                let idx = lower.index(lower.startIndex, offsetBy: text.distance(from: text.startIndex, to: r.lowerBound))
                add(fixed, isWeek: weekContext(before: idx))
            }
        }

        // Deutsch: "14. Dezember", "14.12.", "14.12.2026"
        let monthPattern = monthsDE.joined(separator: "|")
        if let re = try? NSRegularExpression(pattern: "(\\d{1,2})\\.\\s?(\(monthPattern))") {
            for m in re.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
                guard let dr = Range(m.range(at: 1), in: lower), let mr = Range(m.range(at: 2), in: lower),
                      let day = Int(lower[dr]), let month = monthsDE.firstIndex(of: String(lower[mr])) else { continue }
                var c = cal.dateComponents([.year], from: now)
                c.month = month + 1; c.day = day
                if let d = cal.date(from: c) { add(future(d), isWeek: weekContext(before: dr.lowerBound)) }
            }
        }
        if let re = try? NSRegularExpression(pattern: "\\b(\\d{1,2})\\.(\\d{1,2})\\.(\\d{2,4})?") {
            for m in re.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
                guard let dr = Range(m.range(at: 1), in: lower), let mr = Range(m.range(at: 2), in: lower),
                      let day = Int(lower[dr]), let month = Int(lower[mr]), (1...12).contains(month), (1...31).contains(day) else { continue }
                var c = cal.dateComponents([.year], from: now)
                if let yr = Range(m.range(at: 3), in: lower), let y = Int(lower[yr]) { c.year = y < 100 ? 2000 + y : y }
                c.month = month; c.day = day
                if let d = cal.date(from: c) { add(m.range(at: 3).location == NSNotFound ? future(d) : d, isWeek: weekContext(before: dr.lowerBound)) }
            }
        }
        // Wochentage: nächstes Vorkommen ("am Dienstag", "nächsten Freitag", "on Monday")
        for (i, name) in Array(weekdaysDE.enumerated()) + Array(Self.weekdaysEN.enumerated()) where lower.contains(name) {
            var c = DateComponents(); c.weekday = i + 1
            if let d = cal.nextDate(after: today, matching: c, matchingPolicy: .nextTime) { add(d, isWeek: false) }
        }
        // Nächste Woche
        if lower.contains("next week") || lower.contains("nächste woche") || lower.contains("nächsten woche"),
           let d = cal.date(byAdding: .day, value: 7, to: today) {
            add(d, isWeek: true)
        }
        // Ungenaue Angaben werden zu den passenden Werktagen (ohne die schon vergangenen)
        func has(_ p: String) -> Bool { lower.range(of: p, options: .regularExpression) != nil }
        if has("\\bübermorgen\\b") || has("day after tomorrow"), let d = cal.date(byAdding: .day, value: 2, to: today) { add(d, isWeek: false) }
        else if (has("\\bmorgen\\b") && !has("guten morgen")) || has("\\btomorrow\\b"), let d = cal.date(byAdding: .day, value: 1, to: today) {
            add(d, isWeek: false)
        }
        if has("\\bheute\\b") || has("\\btoday\\b") { add(today, isWeek: false) }
        if has("diese woche") || has("dieser woche") || has("this week") { add(today, isWeek: true) }
        if has("in den nächsten tagen") || has("die nächsten tage") || has("zeitnah") || has("coming days")
            || has("next few days") || has("\\bbald\\b") || has("\\bsoon\\b") {
            for d in workdays(from: today, count: 5, calendar: cal) { out.insert(d) }
        }
        // Monat ohne Tag: "im Dezember", "Anfang Januar", "Mitte März", "Ende Dezember", "in December"
        for (i, name) in Array(monthsDE.enumerated()) + Array(Self.monthsEN.enumerated()) {
            guard let r = lower.range(of: "(anfang|mitte|ende|im|in|early|mid|late|end of|beginning of) " + name + "\\b", options: .regularExpression)
            else { continue }
            let word = String(lower[r]).split(separator: " ").first.map(String.init) ?? ""
            var c = cal.dateComponents([.year], from: now); c.month = i + 1; c.day = 1
            guard var start = cal.date(from: c) else { continue }
            if let end = cal.date(byAdding: .month, value: 1, to: start), end <= today { start = cal.date(byAdding: .year, value: 1, to: start)! }
            let (from, to): (Int, Int) = ["anfang", "early", "beginning"].contains(word) ? (0, 10)
                : ["mitte", "mid"].contains(word) ? (10, 20) : ["ende", "late", "end"].contains(word) ? (20, 31) : (0, 31)
            var days: [Date] = []
            for off in from..<to {
                guard let d = cal.date(byAdding: .day, value: off, to: start), cal.component(.month, from: d) == i + 1, d >= today else { continue }
                let wd = cal.component(.weekday, from: d)
                if wd != 1 && wd != 7 { days.append(d) }
            }
            for d in days.prefix(limit) { out.insert(d) }
        }
        return Array(out.sorted().prefix(limit))
    }

    /// Die nächsten `count` Werktage ab morgen (für "Wann passt es dir?" ohne genannten Tag).
    public static func workdays(from today: Date, count: Int, calendar cal: Calendar = .current) -> [Date] {
        var out: [Date] = []
        var d = cal.startOfDay(for: today)
        while out.count < count, let n = cal.date(byAdding: .day, value: 1, to: d) {
            d = n
            let wd = cal.component(.weekday, from: d)
            if wd != 1 && wd != 7 { out.append(d) }
        }
        return out
    }
}

extension Agenda {
    /// Belegt und frei an bestimmten Tagen (Arbeitszeit `workStart` bis `workEnd`), für "Hätte ich am … Zeit?".
    /// Tageszeit aus der Frage ("mittags", "am Abend", "um 14 Uhr", "at 3 pm"), als Stundenbereich.
    public static func dayPart(in text: String) -> (label: String, from: Int, to: Int)? {
        let t = text.lowercased()
        if let re = try? NSRegularExpression(pattern: "(?:um|ab|at|gegen)\\s+(\\d{1,2})(?::(\\d{2}))?\\s*(uhr|pm|am)?"),
           let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let hr = Range(m.range(at: 1), in: t), var h = Int(t[hr]) {
            if let pr = Range(m.range(at: 3), in: t), t[pr] == "pm", h < 12 { h += 12 }
            if (0...23).contains(h) { return ("um \(h) Uhr", h, min(24, h + 1)) }
        }
        let parts: [(String, String, Int, Int)] = [
            ("vormittag", "vormittags", 9, 12), ("nachmittag", "nachmittags", 14, 18), ("mittag", "mittags", 12, 14),
            ("lunch", "mittags", 12, 14), ("abend", "abends", 18, 22), ("dinner", "abends", 18, 22), ("früh", "morgens", 8, 10),
            ("morning", "vormittags", 9, 12), ("afternoon", "nachmittags", 14, 18), ("evening", "abends", 18, 22),
        ]
        for (w, label, a, b) in parts where t.contains(w) { return (label, a, b) }
        return nil
    }

    /// Fertige Antwort auf "Hast du am … Zeit?": je genanntem Tag belegt (womit) oder frei, im gefragten Zeitraum.
    public static func verdict(_ events: [AgendaEvent], days: [Date], question: String, calendar cal: Calendar = .current) -> String {
        guard !days.isEmpty else { return "" }
        let part = dayPart(in: question)
        let day = DateFormatter(); day.locale = Locale(identifier: "de_DE"); day.dateFormat = "EEE d.M."
        let lines = days.prefix(5).compactMap { d -> String? in
            guard let a = cal.date(bySettingHour: part?.from ?? 9, minute: 0, second: 0, of: d),
                  let b = part?.to == 24 ? cal.date(byAdding: .day, value: 1, to: d) : cal.date(bySettingHour: part?.to ?? 18, minute: 0, second: 0, of: d)
            else { return nil }
            let busy = events.filter { !$0.allDay && $0.start < b && $0.end > a }.map(\.title)
            let range = part.map { " \($0.label) (\($0.from)–\($0.to) Uhr)" } ?? " (9–18 Uhr)"
            return "- \(day.string(from: d))\(range): " + (busy.isEmpty ? "frei" : "belegt durch " + busy.joined(separator: ", "))
        }
        return "Kalender-Antwort auf die Frage (so entscheiden):\n" + lines.joined(separator: "\n")
    }

    public static func availability(_ events: [AgendaEvent], days: [Date], now: Date = Date(), calendar cal: Calendar = .current,
                                    workStart: Int = 9, workEnd: Int = 18, question: String = "") -> String {
        guard !days.isEmpty else { return "" }
        let head = question.isEmpty ? "" : verdict(events, days: days, question: question, calendar: cal) + "\n"
        let day = DateFormatter(); day.locale = Locale(identifier: "de_DE"); day.dateFormat = "EEE d.M."
        let time = DateFormatter(); time.locale = Locale(identifier: "de_DE"); time.dateFormat = "HH:mm"
        var lines = ["Verfügbarkeit an den genannten Tagen (Arbeitszeit \(workStart)–\(workEnd) Uhr):"]
        for d in days {
            guard let next = cal.date(byAdding: .day, value: 1, to: d),
                  let ws = cal.date(bySettingHour: workStart, minute: 0, second: 0, of: d),
                  let we = cal.date(bySettingHour: workEnd, minute: 0, second: 0, of: d) else { continue }
            let onDay = events.filter { $0.start < next && $0.end > d }.sorted { $0.start < $1.start }
            let allDay = onDay.filter(\.allDay).map(\.title)
            let timed = onDay.filter { !$0.allDay }
            var busy = timed.map { "\(time.string(from: $0.start))–\(time.string(from: $0.end)) \($0.title)" }
            // Freie Lücken ab 30 Min. innerhalb der Arbeitszeit
            var free: [String] = []
            var cursor = max(ws, d == cal.startOfDay(for: now) ? now : ws)
            for e in timed where e.end > cursor {
                if e.start > cursor, e.start.timeIntervalSince(cursor) >= 1800, cursor < we {
                    free.append("\(time.string(from: cursor))–\(time.string(from: min(e.start, we)))")
                }
                cursor = max(cursor, e.end)
            }
            if cursor < we, we.timeIntervalSince(cursor) >= 1800 { free.append("\(time.string(from: cursor))–\(time.string(from: we))") }
            let weekday = cal.component(.weekday, from: d)
            var line = "- \(day.string(from: d))"
            if weekday == 1 || weekday == 7 { line += " (Wochenende)" }
            if !allDay.isEmpty { line += " · ganztägig: " + allDay.joined(separator: ", ") }
            if busy.isEmpty { busy = [] }
            line += busy.isEmpty ? " · keine Termine" : " · belegt: " + busy.joined(separator: ", ")
            line += free.isEmpty ? " · keine freie Zeit" : (busy.isEmpty ? " · den ganzen Tag frei" : " · frei: " + free.joined(separator: ", "))
            lines.append(line)
        }
        return head + lines.joined(separator: "\n")
    }
}

extension Agenda {
    static let offerWords = ["zeit", "frei", "könnte", "könnten", "kann", "können", "passt", "passen", "wie wäre",
                             "vorschlag", "vorschlagen", "anbieten", "verfügbar", "treffen", "call", "termin", "gespräch",
                             "available", "free", "could", "how about", "works", "would work", "slot", "meet", "call"]
    public static func isOffer(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        return offerWords.contains { t.contains($0) }
    }

    /// Nennt der Vorschlag eine Uhrzeit an einem Tag, an dem genau dann ein Termin ist? ("Montag ab 13:30" bei
    /// einem Termin 13:15–14:30). Tag aus dem Vorschlag selbst, sonst aus dem Satz davor; ohne erkennbaren Tag
    /// keine Aussage. Ganztägige Einträge zählen nicht (Feiertag, Geburtstag), außer sie blockieren nichts anderes.
    public static func conflicts(_ suggestion: String, context: String, events: [AgendaEvent], now: Date = Date(),
                                 calendar cal: Calendar = .current) -> Bool {
        // Nur bei Angeboten freier Zeit ("ich könnte", "hätte Zeit", "wie wäre"), nicht beim Nennen eigener Termine
        guard isOffer(context + " " + suggestion) else { return false }
        let lowerSuggestion = suggestion.lowercased()
        // Termine, die der Vorschlag selbst nennt ("bis 13:15 im Pipeline"), sind gewollt
        let timed = events.filter { e in
            !e.allDay && !e.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .contains { $0.count >= 4 && lowerSuggestion.contains($0) }
        }
        guard !timed.isEmpty else { return false }
        let contextDays = DateMentions.days(in: AssistantText.sentences(context, count: 1).joined(separator: " "), now: now, calendar: cal)
        var currentDay: Date? = contextDays.count == 1 ? contextDays[0] : nil
        // Abschnitte: "Montag ab 14:30, Dienstag 10–12 Uhr oder Freitag ganztags"
        // "between 10:30 am and 1 pm": die Endzeit ist kein Beginn, der Bereich zählt als Ganzes
        let normalized = suggestion.replacingOccurrences(of: "(?i)(?:zwischen|between)\\s+(\\d{1,2}(?:[:.]\\d{2})?)\\s*(?:uhr|a\\.?m\\.?|p\\.?m\\.?)?\\s+(?:und|and)\\s+",
                                                         with: "$1–", options: .regularExpression)
        let pieces = normalized.components(separatedBy: CharacterSet(charactersIn: ",;\n")).flatMap { $0.components(separatedBy: " oder ") }
            .flatMap { $0.components(separatedBy: " or ") }
        let range = try? NSRegularExpression(pattern: "(\\d{1,2})(?:[:.](\\d{2}))?\\s*(?:uhr|h)?\\s*(?:[–-]|bis|to|until)\\s*(\\d{1,2})(?:[:.](\\d{2}))?\\s*(uhr|h|am|pm)?",
                                            options: .caseInsensitive)
        let point = try? NSRegularExpression(pattern: "(?:\\b(?:um|ab|gegen|at|from|after|nach)\\s+)?(\\d{1,2})(?:[:.](\\d{2}))?\\s*(uhr|h|am|pm)\\b|(?:\\b(?:um|ab|gegen|at|from|after)\\s+)(\\d{1,2})[:.](\\d{2})|\\b(\\d{1,2}):(\\d{2})\\b",
                                            options: .caseInsensitive)
        func hour(_ h: Int, _ suffix: String?) -> Int {
            guard let s = suffix?.lowercased() else { return h }
            if s == "pm", h < 12 { return h + 12 }
            if s == "am", h == 12 { return 0 }
            return h
        }
        func busy(_ day: Date, _ a: Int, _ b: Int) -> Bool {
            guard let from = cal.date(byAdding: .minute, value: a, to: cal.startOfDay(for: day)),
                  let to = cal.date(byAdding: .minute, value: max(b, a + 1), to: cal.startOfDay(for: day)) else { return false }
            return timed.contains { $0.start < to && $0.end > from }
        }
        for piece in pieces {
            let own = DateMentions.days(in: piece, now: now, calendar: cal)
            if own.count == 1 { currentDay = own[0] } else if own.count > 1 { currentDay = nil; continue }
            guard let day = currentDay else { continue }
            let ns = piece as NSString
            let full = NSRange(location: 0, length: ns.length)
            var covered: [NSRange] = []
            for m in range?.matches(in: piece, range: full) ?? [] {
                func int(_ i: Int) -> Int? { m.range(at: i).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: i))) }
                func str(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
                guard let h1 = int(1), let h2 = int(3), h1 < 24, h2 <= 24 else { continue }
                var a = hour(h1, str(5)) * 60 + (int(2) ?? 0), b = hour(h2, str(5)) * 60 + (int(4) ?? 0)
                if str(5)?.lowercased() == "pm", a > b { a -= 12 * 60 }
                if b <= a { continue }
                covered.append(m.range)
                if busy(day, a, b) { return true }
            }
            for m in point?.matches(in: piece, range: full) ?? [] where !covered.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) {
                func int(_ i: Int) -> Int? { m.range(at: i).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: i))) }
                func str(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
                let h: Int, mi: Int
                if let x = int(1) { h = hour(x, str(3)); mi = int(2) ?? 0 }
                else if let x = int(4) { h = x; mi = int(5) ?? 0 }
                else if let x = int(6) { h = x; mi = int(7) ?? 0 }
                else { continue }
                guard h < 24, mi < 60 else { continue }
                // "bis 13:15" ist ein Ende: frei muss die halbe Stunde davor sein
                let before = ns.substring(to: m.range.location).lowercased()
                if before.range(of: "\\b(bis|until|till|before|vor)\\s*$", options: .regularExpression) != nil {
                    if busy(day, max(0, h * 60 + mi - 30), h * 60 + mi) { return true }
                    continue
                }
                // "ab 14:30" = von da an mindestens eine halbe Stunde frei; "um 14 Uhr" ebenso
                if busy(day, h * 60 + mi, h * 60 + mi + 30) { return true }
            }
        }
        return false
    }
}

/// Für welche Tage das Modell freie Zeiten bekommt: genannte Tage, sonst bei einem Angebot ("Ich könnte",
/// "Hätten Sie Zeit") die nächsten Werktage. So schlägt es nur Zeiten vor, die im Kalender frei sind.
public enum SchedulePlan {
    public static func days(for text: String, aboutSchedule: Bool, now: Date = Date(), calendar: Calendar = .current) -> [Date] {
        let recent = AssistantText.sentences(text, count: 2).joined(separator: " ")
        let found = DateMentions.days(in: recent, now: now, calendar: calendar)
        if !found.isEmpty { return found }
        guard aboutSchedule, Agenda.isOffer(recent) else { return [] }
        return DateMentions.workdays(from: now, count: 5, calendar: calendar)
    }
}

/// Rechnet relative Tagesangaben im aktuellen Satz in echte Daten um ("übermorgen", "in zwei Wochen",
/// "Freitag nächste Woche", "next Monday"). Kleine Modelle verrechnen sich dabei oft um einen Tag; so steht das
/// Ergebnis fertig im Prompt und die Zahlen gelten bei der Prüfung als belegt.
public enum DateMath {
    public struct Hit: Equatable, Sendable {
        public let phrase: String
        public let day: Date
    }

    static let numberWords: [String: Int] = [
        "ein": 1, "einen": 1, "einer": 1, "eine": 1, "a": 1, "an": 1, "one": 1, "zwei": 2, "two": 2, "drei": 3, "three": 3,
        "vier": 4, "four": 4, "fünf": 5, "five": 5, "sechs": 6, "six": 6, "sieben": 7, "seven": 7, "acht": 8, "eight": 8,
        "neun": 9, "nine": 9, "zehn": 10, "ten": 10, "zwölf": 12, "twelve": 12, "vierzehn": 14, "fourteen": 14,
    ]
    static let weekdays: [(String, Int)] = [
        ("sonntag", 1), ("montag", 2), ("dienstag", 3), ("mittwoch", 4), ("donnerstag", 5), ("freitag", 6), ("samstag", 7),
        ("sunday", 1), ("monday", 2), ("tuesday", 3), ("wednesday", 4), ("thursday", 5), ("friday", 6), ("saturday", 7),
    ]

    public static func resolve(_ text: String, now: Date = Date(), calendar cal: Calendar = .current) -> [Hit] {
        let s = AssistantText.sentences(text, count: 2).joined(separator: " ").lowercased()
        let today = cal.startOfDay(for: now)
        var hits: [(NSRange, Hit)] = []
        let ns = s as NSString
        func taken(_ r: NSRange) -> Bool { hits.contains { NSIntersectionRange($0.0, r).length > 0 } }
        func add(_ r: NSRange, _ d: Date?) {
            guard let d, !taken(r) else { return }
            hits.append((r, Hit(phrase: ns.substring(with: r), day: cal.startOfDay(for: d))))
        }
        func each(_ pattern: String, _ body: (NSTextCheckingResult, (Int) -> String?) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                body(m) { i in m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            }
        }
        func count(_ w: String?) -> Int? { w.flatMap { Int($0) ?? numberWords[$0] } }
        func offset(_ n: Int, _ unit: String, from base: Date) -> Date? {
            if unit.hasPrefix("tag") || unit.hasPrefix("day") { return cal.date(byAdding: .day, value: n, to: base) }
            if unit.hasPrefix("woche") || unit.hasPrefix("week") { return cal.date(byAdding: .day, value: 7 * n, to: base) }
            if unit.hasPrefix("monat") || unit.hasPrefix("month") { return cal.date(byAdding: .month, value: n, to: base) }
            return nil
        }
        let num = "(\\d{1,2}|ein|einen|einer|eine|a|an|one|zwei|two|drei|three|vier|four|fünf|five|sechs|six|sieben|seven|acht|eight|neun|nine|zehn|ten|zwölf|twelve|vierzehn|fourteen)"
        let unit = "(tagen|tag|wochen|woche|monaten|monat|days|day|weeks|week|months|month)"
        let base = "(heute|morgen|today|tomorrow)"
        // "heute in einer Woche", "morgen in zwei Wochen"
        each("\\b\(base)\\s+in\\s+\(num)\\s+\(unit)\\b") { m, g in
            let from = (g(1) == "morgen" || g(1) == "tomorrow") ? cal.date(byAdding: .day, value: 1, to: today) : today
            if let n = count(g(2)), let u = g(3), let from { add(m.range, offset(n, u, from: from)) }
        }
        // "two weeks from today", "a week from tomorrow"
        each("\\b\(num)\\s+\(unit)\\s+from\\s+(today|tomorrow|now)\\b") { m, g in
            let from = g(3) == "tomorrow" ? cal.date(byAdding: .day, value: 1, to: today) : today
            if let n = count(g(1)), let u = g(2), let from { add(m.range, offset(n, u, from: from)) }
        }
        // "in zwei Wochen", "in 3 Tagen", "in a week"
        each("\\bin\\s+\(num)\\s+\(unit)\\b") { m, g in
            if let n = count(g(1)), let u = g(2) { add(m.range, offset(n, u, from: today)) }
        }
        // Wochentag in der nächsten Kalenderwoche: "Freitag nächste Woche", "nächste Woche Freitag", "next week Friday"
        let wdNames = weekdays.map(\.0).joined(separator: "|")
        let nextWeek = "(?:nächste|nächsten|kommende|kommenden)\\s+woche|next\\s+week"
        func inNextWeek(_ wd: Int) -> Date? {
            var c = cal; c.firstWeekday = 2
            guard let start = c.dateInterval(of: .weekOfYear, for: today)?.start,
                  let monday = cal.date(byAdding: .day, value: 7, to: start) else { return nil }
            return cal.date(byAdding: .day, value: (wd + 5) % 7, to: monday)
        }
        let wdIndex = Dictionary(weekdays, uniquingKeysWith: { a, _ in a })
        each("\\b(?:am\\s+|on\\s+)?(\(wdNames))\\s*,?\\s+(?:in\\s+der\\s+)?(?:\(nextWeek))\\b") { m, g in
            if let w = g(1).flatMap({ wdIndex[$0] }) { add(m.range, inNextWeek(w)) }
        }
        each("\\b(?:\(nextWeek))\\s+(?:am\\s+|on\\s+)?(\(wdNames))\\b") { m, g in
            if let w = g(1).flatMap({ wdIndex[$0] }) { add(m.range, inNextWeek(w)) }
        }
        // Einzelner Wochentag: das nächste Vorkommen ("diesen Freitag", "am Montag", "next Monday")
        each("\\b(?:(diesen|dieser|this|kommenden|kommender|coming|nächsten|nächster|next|am|on)\\s+)?(\(wdNames))\\b") { m, g in
            guard let w = g(2).flatMap({ wdIndex[$0] }) else { return }
            if cal.component(.weekday, from: today) == w, ["diesen", "dieser", "this"].contains(g(1) ?? "") {
                add(m.range, today); return
            }
            var c = DateComponents(); c.weekday = w
            add(m.range, cal.nextDate(after: today, matching: c, matchingPolicy: .nextTime))
        }
        each("\\b(übermorgen|day after tomorrow)\\b") { m, _ in add(m.range, cal.date(byAdding: .day, value: 2, to: today)) }
        each("\\b(vorgestern)\\b") { m, _ in add(m.range, cal.date(byAdding: .day, value: -2, to: today)) }
        each("(?<!guten )\\b(morgen|tomorrow)\\b") { m, _ in add(m.range, cal.date(byAdding: .day, value: 1, to: today)) }
        each("\\b(heute|today)\\b") { m, _ in add(m.range, today) }
        each("\\b(gestern|yesterday)\\b") { m, _ in add(m.range, cal.date(byAdding: .day, value: -1, to: today)) }
        return hits.sorted { $0.0.location < $1.0.location }.map(\.1)
    }

    /// Zeile für den Prompt: "übermorgen = Donnerstag/Thursday, 10.12.2026 (December 10)".
    public static func promptLine(_ hits: [Hit], calendar cal: Calendar = .current) -> String {
        guard !hits.isEmpty else { return "" }
        let de = DateFormatter(); de.locale = Locale(identifier: "de_DE"); de.dateFormat = "EEEE, d.M.yyyy"
        let en = DateFormatter(); en.locale = Locale(identifier: "en_US"); en.dateFormat = "EEEE, MMMM d"
        de.calendar = cal; en.calendar = cal
        var seen = Set<String>()
        let parts = hits.compactMap { h -> String? in
            guard seen.insert(h.phrase).inserted else { return nil }
            return "\"\(h.phrase)\" = \(de.string(from: h.day)) (\(en.string(from: h.day)))"
        }
        return "Daten im Text (berechnet, so verwenden): " + parts.joined(separator: "; ")
    }
}

extension Agenda {
    /// Wörter, die in vielen Terminen stehen und keinen bestimmten meinen.
    static let genericEventWords: Set<String> = [
        "termin", "termine", "meeting", "meetings", "call", "calls", "sync", "team", "besprechung", "kalender",
        "heute", "morgen", "woche", "online", "teams", "zoom", "microsoft", "google", "meet", "raum", "room", "haus",
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag", "monday", "tuesday",
        "wednesday", "thursday", "friday", "saturday", "sunday", "uhr", "with", "mit", "fuer", "fur", "und", "and",
        "the", "der", "die", "das", "einen", "eine", "nach", "beim", "noch", "habe", "haben", "bin", "sind", "ist",
        "nachher", "gleich", "spater", "jetzt", "gerade", "diese", "dieser", "diesen", "nachste", "nachsten", "next",
        "this", "bitte", "danke", "kurz", "kurzen", "kurze", "neue", "neuen", "privat", "arbeit", "strasse",
    ]

    /// Termine, die der Satz beim Namen nennt ("Wo ist das Projektreview?", "Meine Makro-Klausur ist am"), auch
    /// außerhalb des Tagesplans. Ein Wort passt genau, oder als Ende bzw. Anfang eines längeren Worts
    /// ("Workshop" in "Kundenworkshop", "Makro" in "Makroökonomie"). Kommende zuerst, höchstens `limit`.
    public static func mentioned(_ events: [AgendaEvent], in text: String, now: Date = Date(), limit: Int = 3) -> [AgendaEvent] {
        let words = Set(KeywordIntentClassifier.tokenize(AssistantText.sentences(text, count: 2).joined(separator: " "))
            .filter { $0.count >= 4 && !$0.allSatisfy(\.isNumber) && !genericEventWords.contains($0) })
        guard !words.isEmpty else { return [] }
        func matches(_ e: AgendaEvent) -> Bool {
            let tokens = KeywordIntentClassifier.tokenize(e.title + " " + e.location)
                .filter { $0.count >= 4 && !genericEventWords.contains($0) }
            return tokens.contains { t in
                words.contains { w in
                    t == w || (w.count >= 5 && (t.hasSuffix(w) || t.hasPrefix(w))) || (t.count >= 5 && w.hasPrefix(t))
                }
            }
        }
        let recentPast = now.addingTimeInterval(-3 * 86400)
        let hits = events.filter { $0.end > recentPast && $0.start < now.addingTimeInterval(90 * 86400) && matches($0) }
        let upcoming = hits.filter { $0.end > now }.sorted { $0.start < $1.start }
        let past = hits.filter { $0.end <= now }.sorted { $0.start > $1.start }
        return Array((upcoming + past).prefix(limit))
    }

    /// Prompt-Block zu den genannten Terminen, mit Datum, Uhrzeit und Ort.
    public static func mentionedText(_ events: [AgendaEvent], now: Date = Date(), calendar cal: Calendar = .current) -> String {
        guard !events.isEmpty else { return "" }
        let day = DateFormatter(); day.locale = Locale(identifier: "de_DE"); day.dateFormat = "EEEE d.M."
        let time = DateFormatter(); time.locale = Locale(identifier: "de_DE"); time.dateFormat = "HH:mm"
        day.calendar = cal; time.calendar = cal
        let lines = events.map { e -> String in
            var s = "- \(day.string(from: e.start)) "
            if e.allDay {
                let last = cal.date(byAdding: .day, value: -1, to: e.end) ?? e.end
                s += cal.isDate(last, inSameDayAs: e.start) ? "ganztägig" : "ganztägig bis \(day.string(from: last))"
            } else {
                s += "\(time.string(from: e.start))–\(time.string(from: e.end))"
            }
            s += " \(e.title)"
            if !e.location.isEmpty { s += " · Ort: \(String(e.location.prefix(80)))" }
            if e.end <= now { s += " [vorbei]" }
            return s
        }
        return "Termine, die der Text nennt:\n" + lines.joined(separator: "\n")
    }
}
