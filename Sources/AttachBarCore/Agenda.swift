import Foundation

/// Ein Kalendertermin, reduziert auf das, was die Vervollständigung braucht.
public struct AgendaEvent: Equatable, Sendable {
    public let title: String
    public let start: Date
    public let end: Date
    public let allDay: Bool
    public let calendar: String
    public let location: String

    public init(title: String, start: Date, end: Date, allDay: Bool = false, calendar: String = "", location: String = "") {
        self.title = title; self.start = start; self.end = end
        self.allDay = allDay; self.calendar = calendar; self.location = location
    }
}

/// Macht aus den Terminen einen kompakten Tagesplan (heute, morgen, nächste Tage) mit Uhrzeiten von bis,
/// damit Sätze wie "Ich habe gleich die Vorlesung …" oder "Ich habe Uni bis …" mit echten Daten weitergehen.
public enum Agenda {
    public static func text(_ events: [AgendaEvent], now: Date = Date(), calendar cal: Calendar = .current) -> String {
        let todayStart = cal.startOfDay(for: now)
        guard let tomorrowStart = cal.date(byAdding: .day, value: 1, to: todayStart),
              let dayAfter = cal.date(byAdding: .day, value: 2, to: todayStart),
              let weekEnd = cal.date(byAdding: .day, value: 8, to: todayStart) else { return "" }

        let sorted = events.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        func on(_ from: Date, _ to: Date) -> [AgendaEvent] { sorted.filter { $0.start < to && $0.end > from } }

        let day = formatter("EEE d.M.")
        let time = formatter("HH:mm")
        var lines: [String] = []

        func line(_ e: AgendaEvent, showState: Bool) -> String {
            var s = "- " + (e.allDay ? "ganztägig" : "\(time.string(from: e.start))–\(time.string(from: e.end))")
            s += " \(e.title)"
            if !e.calendar.isEmpty { s += " · Kalender: \(e.calendar)" }
            if !e.location.isEmpty { s += " · Ort: \(String(e.location.prefix(80)))" }
            if showState && !e.allDay {
                if e.end <= now { s += " [vorbei]" }
                else if e.start <= now { s += " [läuft gerade, noch \(minutes(e.end.timeIntervalSince(now)))]" }
                else { s += " [beginnt in \(minutes(e.start.timeIntervalSince(now)))]" }
            }
            return s
        }

        let today = on(todayStart, tomorrowStart)
        lines.append("Heute (\(day.string(from: now)), jetzt \(time.string(from: now))):")
        lines += today.isEmpty ? ["- keine Termine"] : today.prefix(14).map { line($0, showState: true) }

        // Pro Kalender: wann geht der Tag los, wann ist er vorbei ("Uni bis 16:00")
        let timed = today.filter { !$0.allDay }
        let byCal = Dictionary(grouping: timed.filter { !$0.calendar.isEmpty }, by: \.calendar)
        if !byCal.isEmpty {
            let spans = byCal.keys.sorted().compactMap { name -> String? in
                guard let first = byCal[name]?.map(\.start).min(), let last = byCal[name]?.map(\.end).max() else { return nil }
                return "\(name) \(time.string(from: first)) bis \(time.string(from: last))"
            }
            lines.append("Heute je Kalender: " + spans.joined(separator: "; "))
        }
        if let next = timed.first(where: { $0.start > now }) {
            lines.append("Nächster Termin: \(next.title) um \(time.string(from: next.start))")
        }
        if let last = timed.map(\.end).max(), last > now {
            lines.append("Letzter Termin heute endet um \(time.string(from: last))")
        }

        let tomorrow = on(tomorrowStart, dayAfter)
        lines.append("Morgen (\(day.string(from: tomorrowStart))):")
        lines += tomorrow.isEmpty ? ["- keine Termine"] : tomorrow.prefix(10).map { line($0, showState: false) }

        // Rest dieser Woche bis Sonntag, auch freie Tage ("diese Woche nur noch …", "Freitag hätte ich Zeit")
        var week: [String] = []
        var d = todayStart
        for _ in 0..<7 {
            guard let next = cal.date(byAdding: .day, value: 1, to: d) else { break }
            let isToday = d == todayStart
            let items = on(d, next).filter { !$0.allDay && (!isToday || $0.end > now) }.map {
                "\($0.title) \(time.string(from: $0.start))–\(time.string(from: $0.end))"
            }
            let label = isToday ? "heute (ab jetzt)" : day.string(from: d)
            week.append("\(label): " + (items.isEmpty ? "frei" : items.joined(separator: ", ")))
            if cal.component(.weekday, from: d) == 1 { break }    // Sonntag beendet die Woche
            d = next
        }
        lines.append("Diese Woche bis Sonntag: " + week.joined(separator: " | "))

        let later = on(dayAfter, weekEnd).prefix(10)
        if !later.isEmpty {
            lines.append("Danach:")
            lines += later.map { e in
                "- \(day.string(from: e.start)) " + String(line(e, showState: false).dropFirst(2))
            }
        }
        return lines.joined(separator: "\n")
    }

    static func minutes(_ seconds: TimeInterval) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        if m < 60 { return "\(m) Min." }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) Std." : "\(h) Std. \(r) Min."
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = format
        return f
    }
}
