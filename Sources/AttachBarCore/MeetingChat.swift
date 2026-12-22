import Foundation

/// Die Assistentin im WhatsApp-Chat mit dir selbst: sie schickt die Termine, du antwortest vom Handy, welche sie
/// vorbereiten soll. Hier nur Text und Befehle (testbar); Lesen und Senden macht die App.
public enum MeetingChat {
    /// Vor jeder Nachricht der Assistentin, damit ihre eigenen Nachrichten nie als Befehl zählen.
    public static let botPrefix = "🤖 "
    /// Diese Nachricht an sich selbst verbindet den Chat mit AttachBar.
    public static let pairWord = "attachbar"

    public enum Command: Equatable, Sendable {
        case prepare([Int])          // Nummern aus der letzten Liste
        case prepareTitle(String)    // "roadmap" -> Termin mit diesem Wort im Titel
        case list(day: Int)          // 0 heute, 1 morgen
        case week
        case help
        case stop
        case start
        case pair
        case unanswered              // "offen": wer wartet auf eine Antwort
        case appointments            // erkannte Termine zum Eintragen
        case confirm([Int])          // "ja 1": Termin eintragen (leer: alle aus der letzten Liste)
        case reject([Int])           // "nein 1"
        case drafts(String)          // "antworte lena": drei Antwortvorschläge
        case ask(String)             // alles andere: die Assistentin versteht es wie ein Chat mit einer KI
        case todos                   // To-do-Liste zeigen (und anpinnen)
        case done([Int])             // "erledigt 2"
        case undo                    // zuletzt eingetragenen Termin wieder löschen
    }

    /// Fragewörter und Bitten am Anfang, die eine Nachricht an sich selbst zur Frage an die Assistentin machen.
    static let askStarts = ["wann", "wo", "wie", "was", "wer", "welche", "welcher", "welches", "welchen", "wieviel",
                            "hab", "habe", "hat", "hast", "gibt", "ist", "sind", "kannst", "könntest", "sag", "zeig",
                            "such", "suche", "finde", "find", "übersetz", "übersetze", "formulier", "formuliere",
                            "schreib", "schreibe", "fass", "fasse", "erinner", "when", "where", "what", "who", "which",
                            "how", "do", "did", "is", "are", "can", "could", "show", "find", "translate", "write"]

    public static func isBot(_ text: String) -> Bool { text.hasPrefix(botPrefix) || text.hasPrefix("🤖") }

    /// Liest eine Nachricht, die man sich selbst geschickt hat. nil: keine Anweisung (normale Notiz an sich selbst).
    public static func command(_ text: String) -> Command? {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = original.lowercased()
        guard !t.isEmpty, !isBot(text), t.count <= 600 else { return nil }
        if t == pairWord || t == "hey " + pairWord || t == "hi " + pairWord { return .pair }
        // "AttachBar, wann …" / "hey attachbar …": Anrede weg
        for p in ["hey attachbar", "hi attachbar", "attachbar"] where t.hasPrefix(p) && t.count > p.count + 2 {
            t = String(t.dropFirst(p.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,:!"))
            break
        }
        let words = t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let numbersIn = words.compactMap { Int($0) }.filter { (1...20).contains($0) }
        // Termine bestätigen: "ja 1", "eintragen 1 2", "ja", "nein 2"
        if let first = words.first, words.count <= 6 {
            let yes: Set<String> = ["ja", "yes", "eintragen", "trag", "add"]
            let no: Set<String> = ["nein", "no", "nicht", "ignorieren", "ignore", "weg", "verwerfen"]
            let rest = words.dropFirst().allSatisfy { Int($0) != nil || ["ein", "und", "and", "nr", "termin", "bitte"].contains($0) }
            if yes.contains(first), rest { return .confirm(numbersIn) }
            if no.contains(first), rest { return .reject(numbersIn) }
        }
        // "2", "1 3", "1,3", "2 und 3", "nr 2", "vorbereiten 2"
        let numbers = words.compactMap { Int($0) }.filter { (1...20).contains($0) }
        let filler: Set<String> = ["und", "and", "nr", "nummer", "number", "vorbereiten", "prep", "prepare", "bitte", "please",
                                   "bereite", "vor", "mach", "die", "den", "das", "termin", "meeting", "punkt"]
        if !numbers.isEmpty, words.allSatisfy({ Int($0) != nil || filler.contains($0) }) { return .prepare(numbers) }
        // "erledigt 2", "done 1 3", "✅ 2"
        if let first = words.first, ["erledigt", "done", "fertig", "abgehakt", "hab"].contains(first) || original.hasPrefix("✅"),
           !numbersIn.isEmpty, words.allSatisfy({ Int($0) != nil || ["erledigt", "done", "fertig", "abgehakt", "und", "and", "nr"].contains($0) }) {
            return .done(numbersIn)
        }
        switch t {
        case "todo", "to-do", "todos", "to-dos", "liste", "aufgaben", "to do", "todo liste", "to-do liste": return .todos
        case "rückgängig", "undo", "doch nicht", "lösch das wieder": return .undo
        case "heute", "today", "was steht heute an", "termine heute": return .list(day: 0)
        case "morgen", "tomorrow", "was steht morgen an", "termine morgen": return .list(day: 1)
        case "woche", "week", "diese woche", "this week": return .week
        case "hilfe", "help", "?", "befehle": return .help
        case "stopp", "stop", "aus", "pause": return .stop
        case "start", "an", "weiter": return .start
        case "offen", "unbeantwortet", "inbox", "nachrichten", "wer wartet", "wer wartet auf mich", "open", "unanswered":
            return .unanswered
        case "termine", "vorschläge", "terminvorschläge", "kalender", "neue termine", "appointments": return .appointments
        default: break
        }
        // "antworte lena", "entwurf für tim", "antwort an anna"
        for prefix in ["antworte ", "antwort an ", "antwort für ", "entwurf für ", "entwurf an ", "entwurf ", "reply to ", "draft for "]
            where t.hasPrefix(prefix) {
            let rest = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if rest.count >= 2, rest.split(separator: " ").count <= 3 { return .drafts(rest) }
        }
        // "vorbereiten roadmap", "prep brightlabs"
        for prefix in ["vorbereiten ", "bereite vor ", "prep ", "prepare ", "vorbereitung "] where t.hasPrefix(prefix) {
            let rest = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if rest.count >= 3 { return .prepareTitle(rest) }
        }
        // Alles andere versteht die Assistentin selbst: Fragen, Bitten, Notizen (werden To-dos)
        guard original.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return .ask(String(original.prefix(600)))
    }

    /// Wer auf eine Antwort wartet, nummeriert.
    public static func unanswered(_ items: [(name: String, channel: String, waiting: String, preview: String)]) -> String {
        guard !items.isEmpty else { return botPrefix + "Niemand wartet gerade auf eine Antwort von dir. 🎉" }
        var lines = [botPrefix + "Warten auf deine Antwort:"]
        for (i, c) in items.prefix(12).enumerated() {
            lines.append("\(i + 1)) *\(c.name)* (\(c.channel), \(c.waiting)): \(String(c.preview.prefix(90)))")
        }
        if items.count > 12 { lines.append("… und \(items.count - 12) weitere") }
        lines.append("")
        lines.append("„antworte Name“ schickt dir drei Antwortvorschläge.")
        return lines.joined(separator: "\n")
    }

    /// Erkannte Termine zum Bestätigen.
    public static func appointments(_ list: [AppointmentSuggestion], intro: String = "Diese Termine habe ich in deinen Chats und Mails gefunden:") -> String {
        guard !list.isEmpty else { return botPrefix + "Keine neuen Termine zum Eintragen." }
        var lines = [botPrefix + intro]
        for (i, a) in list.enumerated() {
            var line = "\(i + 1)) *\(a.title)* · \(a.whenText)"
            if !a.location.isEmpty { line += " · \(a.location)" }
            line += " (\(a.channel.label) mit \(a.who))"
            lines.append(line)
            if !a.quote.isEmpty { lines.append("    „\(a.quote)“") }
        }
        lines.append("")
        lines.append(list.count == 1 ? "Eintragen? „ja“ oder „nein“." : "Eintragen? „ja 1“, „ja 1 2“, „ja“ für alle, „nein 2“.")
        return lines.joined(separator: "\n")
    }

    /// Antwortvorschläge für eine Unterhaltung.
    public static func drafts(_ items: [InboxPrompt.Suggestion], name: String) -> String {
        guard !items.isEmpty else { return botPrefix + "Für \(name) konnte ich gerade keine Vorschläge schreiben." }
        var lines = [botPrefix + "Vorschläge für *\(name)* (zum Kopieren):"]
        for (i, s) in items.enumerated() { lines += ["", "\(i + 1)) \(s.label)", s.text] }
        return lines.joined(separator: "\n")
    }

    /// Termine nummeriert, für die Auswahl per Antwort.
    public static func list(_ meetings: [MeetingInfo], heading: String, prepared: Set<String> = [], now: Date = Date()) -> String {
        guard !meetings.isEmpty else { return botPrefix + heading + ": keine Termine, die man vorbereiten müsste." }
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "de_DE")
        tf.dateFormat = "HH:mm"
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE"
        let multiDay = Set(meetings.map { Calendar.current.startOfDay(for: $0.start) }).count > 1
        var lines = [botPrefix + heading + ":"]
        for (i, m) in meetings.enumerated() {
            let when = (multiDay ? df.string(from: m.start) + " " : "") + tf.string(from: m.start)
            let who = m.attendees.prefix(2).map { $0.name.isEmpty ? $0.email : $0.name.split(separator: " ").first.map(String.init) ?? $0.name }
            var line = "\(i + 1)) \(when) \(m.title)"
            if !who.isEmpty { line += " (mit \(who.joined(separator: ", "))\(m.attendees.count > 2 ? " +\(m.attendees.count - 2)" : ""))" }
            if prepared.contains(m.id) { line += " ✓" }
            lines.append(line)
        }
        lines.append("")
        lines.append("Antworte mit den Nummern (z. B. „2“ oder „1 3“), dann bereite ich sie vor.")
        return lines.joined(separator: "\n")
    }

    public static let help = botPrefix + """
    Schreib mir einfach wie in einem Chat mit einer KI, z. B. „Trag das Treffen mit Jonas für Donnerstag Mittag \
    ein“ oder „Übersetz mir das ins Englische: …“. Notizen an dich selbst kommen auf deine To-do-Liste, die ich oben \
    im Chat anpinne („todo“ zeigt sie, „erledigt 2“ hakt ab).
    Außerdem:
    *Fragen:* einfach fragen, z. B. „Wann ist das nächste Roadmap Sync?“ oder „Hat Ben mir das Deck geschickt?“.     Ich suche in Kalender, Chats, Mails, Links, Dateien und Gedächtnis.
    *Nachrichten:* „offen“ zeigt, wer auf eine Antwort wartet; „antworte Lena“ schickt dir drei Vorschläge.
    *Termine:* Finde ich in Chats oder Mails einen ausgemachten Termin, frage ich hier nach. „ja“ trägt ihn ein,     „termine“ zeigt alle offenen.
    *Meetings:* „morgen“, „heute“, „woche“; dann „2“ oder „1 3“ zum Vorbereiten, oder „vorbereiten roadmap“.
    „stopp“ / „start“: abends keine / wieder Terminliste
    """

    /// Vorbereitung als Nachricht (kurz genug fürs Handy).
    public static func brief(_ b: MeetingBrief, for m: MeetingInfo) -> String {
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "de_DE")
        tf.dateFormat = "EEE HH:mm"
        var out = [botPrefix + "*\(m.title)* · \(tf.string(from: m.start))", "", b.summary]
        func section(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out += ["", "*\(title)*"] + items.map { "• " + $0 }
        }
        section("Letzter Stand", b.status.map(\.text))
        section("Offen", b.open.map(\.text))
        section("Ansprechen", b.topics.map(\.text))
        section("Fragen", b.questions)
        if !b.sources.isEmpty { out += ["", "Quellen: " + b.sources.prefix(4).joined(separator: "; ")] }
        return out.joined(separator: "\n")
    }
}
