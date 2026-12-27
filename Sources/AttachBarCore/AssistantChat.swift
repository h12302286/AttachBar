import Foundation

/// To-do-Liste aus dem Chat mit dir selbst ("Milch kaufen", "Deck an Ben schicken").
public struct TodoItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var text: String
    public let created: Date
    public var done: Date?

    public init(text: String, created: Date = Date()) {
        self.id = UUID().uuidString
        self.text = text
        self.created = created
    }
}

/// Die Assistentin im Chat mit dir selbst, wie ein Chat mit einem Sprachmodell: Sie versteht freie Bitten
/// ("Trag das Treffen mit Jonas für Donnerstag Mittag ein") und plant daraus Aktionen, die die App ausführt.
public enum AssistantChat {
    public enum Action: Equatable, Sendable {
        case addEvent(title: String, start: Date, end: Date, location: String)
        case addTodo([String])
        case doneTodo([Int])
        case removeTodo([Int])
        case showTodos
        case lookup(String)
        case unanswered
        case drafts(String)
        case meetings(day: Int)
        case prepare(String)
        case appointments
    }

    public struct Plan: Equatable, Sendable {
        public var reply: String
        public var actions: [Action]
    }

    public static let system = """
    Du bist die persönliche Assistentin einer Person und chattest mit ihr in WhatsApp, im Chat, den sie mit sich \
    selbst führt. Sie schreibt dir wie einem Chat mit einer KI: Bitten, Fragen, Notizen. Du antwortest kurz und \
    natürlich (fürs Handy, höchstens 6 Zeilen, du-Form, Sprache ihrer Nachricht) und planst Aktionen, die die App \
    ausführt.

    Aktionen (Feld "actions", Liste, darf leer sein):
    - {"type":"add_event","title":"…","date":"JJJJ-MM-TT","start":"HH:MM","end":"HH:MM oder leer","location":"…"} \
    wenn sie etwas in den Kalender eingetragen haben will. Tageszeiten ohne Uhrzeit: Frühstück 9:00, Vormittag 10:00, \
    Mittag 12:00, Nachmittag 15:00, Abend 19:00. Ohne Ende: 1 Stunde. Wochentage meinen den nächsten solchen Tag ab \
    heute (heute nur, wenn die Uhrzeit noch kommt). Titel kurz ("Treffen mit Jonas"). Fehlt der Tag ganz, frage nach \
    statt einzutragen.
    - {"type":"add_todo","items":["…"]} für Notizen, Aufgaben, Einkäufe, Erinnerungen an sich selbst ("Milch kaufen", \
    "Deck an Ben schicken"). Mehrere Punkte in einer Nachricht einzeln. Kurz und als Aufgabe formuliert.
    - {"type":"done_todo","numbers":[2]} wenn sie etwas als erledigt meldet (Nummern aus der To-do-Liste unten). \
    {"type":"remove_todo","numbers":[…]} zum Löschen. {"type":"show_todos"} wenn sie die Liste sehen will.
    - {"type":"lookup","query":"…"} für Fragen zu ihrem Leben, die man nachschlagen muss (wer hat was geschickt, \
    welcher Link, wann ist ein Termin, was stand in einer Mail). Die App sucht in Kalender, Chats, Mails, Links, \
    Dateien und Gedächtnis und schickt die Antwort selbst. Dann "reply" leer lassen.
    - {"type":"unanswered"}: wer wartet auf eine Antwort. {"type":"drafts","name":"…"}: Antwortvorschläge für eine \
    Person. {"type":"meetings","day":0 oder 1 oder 7}: Termine heute, morgen, Woche. {"type":"prepare","title":"…"}: \
    ein Meeting vorbereiten. {"type":"appointments"}: in Chats erkannte Termine zum Eintragen.

    Alles, was du selbst kannst (übersetzen, umformulieren, kurze Texte schreiben, erklären, rechnen, Ideen), machst \
    du direkt in "reply" ohne Aktion. Fakten über ihr Leben, Termine und Absprachen nie erfinden: dafür lookup oder \
    die Daten unten. Bei add_event und add_todo bestätigt die App selbst; "reply" dann leer lassen, außer du willst \
    etwas Wichtiges ergänzen. Kein Markdown außer *fett*, keine Gedankenstriche.
    Antworte nur mit JSON: {"reply":"…","actions":[…]}
    """

    static let actionTypes = ["add_event", "add_todo", "done_todo", "remove_todo", "show_todos", "lookup", "unanswered", "drafts",
                              "meetings", "prepare", "appointments"]

    static let smallActions = ["add_event", "add_todo", "done_todo", "show_todos", "lookup", "unanswered", "meetings"]

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "reply": ["type": "string"],
            "actions": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "type": ["type": "string", "enum": actionTypes], "title": ["type": "string"], "date": ["type": "string"],
                        "start": ["type": "string"], "end": ["type": "string"], "location": ["type": "string"],
                        "items": ["type": "array", "items": ["type": "string"]],
                        "numbers": ["type": "array", "items": ["type": "integer"]],
                        "query": ["type": "string"], "name": ["type": "string"], "day": ["type": "integer"],
                    ],
                    "required": ["type"],
                ],
            ],
        ],
        "required": ["reply", "actions"],
    ]

    /// Kontext für das Modell: Verlauf, To-dos, Kalender, offene Chats.
    public static func user(message: String, history: [(fromBot: Bool, text: String, date: Date)], todos: [TodoItem],
                            agenda: String, waiting: [String], pendingAppointments: [String], memory: String,
                            now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        let open = todos.filter { $0.done == nil }
        var lines = ["Jetzt: \(df.string(from: now))"]
        if !history.isEmpty {
            lines.append("Bisheriger Chat (älteste zuerst):")
            for h in history.suffix(12) {
                lines.append("\(h.fromBot ? "Assistentin" : "Sie"): \(String(h.text.replacingOccurrences(of: MeetingChat.botPrefix, with: "").prefix(300)))")
            }
        }
        lines.append("To-do-Liste:" + (open.isEmpty ? " (leer)" : ""))
        for (i, t) in open.enumerated() { lines.append("\(i + 1). \(t.text)") }
        if !agenda.isEmpty { lines.append("Kalender (nächste Tage):\n" + agenda) }
        if !pendingAppointments.isEmpty { lines.append("Erkannte Termine, noch nicht eingetragen:\n" + pendingAppointments.joined(separator: "\n")) }
        if !waiting.isEmpty { lines.append("Warten auf ihre Antwort: " + waiting.joined(separator: ", ")) }
        if !memory.isEmpty { lines.append("Gedächtnis:\n" + memory) }
        lines.append("Neue Nachricht von ihr:\n<<<\(message)>>>")
        return lines.joined(separator: "\n")
    }

    public static func parse(_ raw: String, now: Date = Date()) -> Plan? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let reply = Humanize.noDashes((obj["reply"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd HH:mm"
        func str(_ a: [String: Any], _ k: String) -> String { (a[k] as? String ?? "").trimmingCharacters(in: .whitespaces) }
        // Das kleine Modell schreibt gern "Ort unbekannt" statt nichts
        func place(_ s: String) -> String {
            ["unbekannt", "unknown", "keine", "nicht angegeben", "leer", "n/a"].contains { s.lowercased().contains($0) } ? "" : s
        }
        func nums(_ a: [String: Any]) -> [Int] { (a["numbers"] as? [Any] ?? []).compactMap { ($0 as? Int) ?? Int("\($0)") } }
        // Modell auf dem Gerät: eine Aktion, flach in derselben Ebene
        var list = obj["actions"] as? [[String: Any]] ?? []
        if let one = obj["action"] as? String, one != "answer" { list = [obj.merging(["type": one]) { $1 }] }
        let actions: [Action] = list.compactMap { a in
            switch str(a, "type") {
            case "add_event":
                let date = str(a, "date"), st = str(a, "start").replacingOccurrences(of: ".", with: ":")
                guard !str(a, "title").isEmpty, let start = df.date(from: date + " " + st) else { return nil }
                var end = start.addingTimeInterval(3600)
                let en = str(a, "end").replacingOccurrences(of: ".", with: ":")
                if !en.isEmpty, let e = df.date(from: date + " " + en), e > start { end = e }
                return .addEvent(title: Humanize.noDashes(str(a, "title")), start: start, end: end, location: place(str(a, "location")))
            case "add_todo":
                let items = (a["items"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                return items.isEmpty ? nil : .addTodo(items)
            case "done_todo": return nums(a).isEmpty ? nil : .doneTodo(nums(a))
            case "remove_todo": return nums(a).isEmpty ? nil : .removeTodo(nums(a))
            case "show_todos": return .showTodos
            case "lookup": return str(a, "query").isEmpty ? nil : .lookup(str(a, "query"))
            case "unanswered": return .unanswered
            case "drafts": return str(a, "name").isEmpty ? nil : .drafts(str(a, "name").lowercased())
            case "meetings": return .meetings(day: (a["day"] as? Int) ?? 1)
            case "prepare": return str(a, "title").isEmpty ? nil : .prepare(str(a, "title").lowercased())
            case "appointments": return .appointments
            default: return nil
            }
        }
        guard !reply.isEmpty || !actions.isEmpty else { return nil }
        // Die App bestätigt selbst; "Kalender aktualisiert" vom kleinen Modell wäre doppelt oder falsch
        return Plan(reply: obj["action"] != nil && !actions.isEmpty ? "" : reply, actions: actions)
    }

    /// Die angepinnte To-do-Liste.
    public static let todoHeader = "📌 *To-do*"

    public static func todoList(_ todos: [TodoItem]) -> String {
        let open = todos.filter { $0.done == nil }
        guard !open.isEmpty else { return MeetingChat.botPrefix + todoHeader + "\nAlles erledigt. 🎉" }
        var lines = [MeetingChat.botPrefix + todoHeader + " (\(open.count) offen)"]
        for (i, t) in open.enumerated() { lines.append("\(i + 1). \(t.text)") }
        lines.append("")
        lines.append("Erledigt? Schreib „erledigt 2“.")
        return lines.joined(separator: "\n")
    }
}
