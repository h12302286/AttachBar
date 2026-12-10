import Foundation

/// Zeitangaben im Text, die sagen, von wann eine Datei ist: "der Screenshot von gestern", "das Foto vom Montag",
/// "vor 3 Tagen", "letzte Woche", "vom 25.11.". Gemeint ist immer die Vergangenheit.
public enum DateHint {
    /// Wörter, die nur das Datum angeben (für die Suche keine Inhaltsbegriffe).
    public static let words: Set<String> = [
        "heute", "today", "gestern", "yesterday", "vorgestern", "woche", "week", "letzte", "letzten", "letzter",
        "vorige", "vorigen", "diese", "dieser", "this", "last", "morgen", "fruh", "abend", "vor", "tagen", "days", "ago",
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    static let weekdays: [String: Int] = [   // Calendar: 1 = Sonntag
        "sonntag": 1, "montag": 2, "dienstag": 3, "mittwoch": 4, "donnerstag": 5, "freitag": 6, "samstag": 7,
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
    ]

    public static func range(in text: String, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let t = " " + KeywordIntentClassifier.normalize(text) + " "
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> DateInterval {
            let start = calendar.date(byAdding: .day, value: -offset, to: today)!
            return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!)
        }
        func has(_ w: String) -> Bool { t.range(of: "[^a-z0-9]" + w + "[^a-z0-9]", options: .regularExpression) != nil }

        if has("vorgestern") { return day(2) }
        if has("gestern") || has("yesterday") { return day(1) }
        if has("heute") || has("today") { return day(0) }
        // "vor 3 Tagen", "3 days ago"
        if let m = t.range(of: "vor ([0-9]{1,2}) tag", options: .regularExpression) ?? t.range(of: "([0-9]{1,2}) days? ago", options: .regularExpression),
           let n = Int(t[m].filter(\.isNumber)), n < 60 {
            return day(n)
        }
        // "25.11." oder "25.11.2026"
        if let m = t.range(of: "([0-9]{1,2})\\.([0-9]{1,2})\\.([0-9]{2,4})?", options: .regularExpression) {
            let parts = t[m].split(separator: ".").compactMap { Int($0) }
            if parts.count >= 2, (1...31).contains(parts[0]), (1...12).contains(parts[1]) {
                var c = calendar.dateComponents([.year], from: now)
                c.day = parts[0]; c.month = parts[1]
                if parts.count == 3 { c.year = parts[2] < 100 ? 2000 + parts[2] : parts[2] }
                if var d = calendar.date(from: c) {
                    if parts.count == 2, d > now { d = calendar.date(byAdding: .year, value: -1, to: d)! }
                    let start = calendar.startOfDay(for: d)
                    return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!)
                }
            }
        }
        // Wochen: "letzte Woche", "diese Woche"
        if has("letzte woche") || has("letzten woche") || has("vorige woche") || has("vorigen woche") || has("last week"),
           let w = calendar.dateInterval(of: .weekOfYear, for: now),
           let prev = calendar.date(byAdding: .weekOfYear, value: -1, to: w.start) {
            return DateInterval(start: prev, end: w.start)
        }
        if has("diese woche") || has("dieser woche") || has("this week"), let w = calendar.dateInterval(of: .weekOfYear, for: now) {
            return DateInterval(start: w.start, end: now)
        }
        // Wochentag: der letzte (heute eingeschlossen)
        for (name, wd) in weekdays where has(name) {
            let todayWD = calendar.component(.weekday, from: now)
            return day((todayWD - wd + 7) % 7)
        }
        return nil
    }

    /// Aufnahmedatum aus dem Dateinamen ("Screenshot 2026-11-25 at 16.01.41.png", "IMG_20261125_160141.jpg").
    /// Verschobene Dateien behalten so ihr echtes Datum.
    public static func dateInName(_ name: String, calendar: Calendar = .current) -> Date? {
        guard let m = name.range(of: "(20[0-9]{2})[-_]?([01][0-9])[-_]?([0-3][0-9])", options: .regularExpression) else { return nil }
        let digits = name[m].filter(\.isNumber)
        guard digits.count == 8, let y = Int(digits.prefix(4)), let mo = Int(digits.dropFirst(4).prefix(2)),
              let d = Int(digits.suffix(2)), (1...12).contains(mo), (1...31).contains(d) else { return nil }
        var c = DateComponents(year: y, month: mo, day: d)
        // Uhrzeit, falls direkt dahinter ("at 16.01.41", "_160141", " um 16.01.41")
        let rest = name[m.upperBound...]
        if let tm = rest.range(of: "^[^0-9]{1,4}([0-2][0-9])[.:_]?([0-5][0-9])[.:_]?([0-5][0-9])", options: .regularExpression) {
            let td = rest[tm].filter(\.isNumber)
            if td.count == 6 { c.hour = Int(td.prefix(2)); c.minute = Int(td.dropFirst(2).prefix(2)); c.second = Int(td.suffix(2)) }
        }
        return calendar.date(from: c)
    }
}
