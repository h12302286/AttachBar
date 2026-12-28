import AppKit
import SwiftUI
import Combine
import AttachBarCore

// MARK: - Steuerung

/// Meeting-Vorbereitung: nur Termine, die man selbst auswählt (im Fenster oder per WhatsApp an sich selbst).
@MainActor
final class MeetingPrepController: ObservableObject {
    @Published private(set) var meetings: [MeetingInfo] = []
    private var allEvents: [MeetingInfo] = []
    /// Was für die letzte Vorbereitung gefunden wurde (nur Zahlen, für --meeting-debug).
    var lastCounts = ""
    @Published private(set) var briefs: [String: MeetingBrief] = [:]
    @Published private(set) var working: Set<String> = []
    @Published var selection: String?
    @Published var error: String?
    /// Chat mit sich selbst (WhatsApp): verbunden, Verbinden läuft, Abendliste.
    @Published private(set) var paired: (jid: String, name: String, number: String)?
    @Published private(set) var pairing = false
    @Published var eveningList: Bool { didSet { defaults.set(eveningList, forKey: "meetingEveningList") } }
    @Published var eveningHour: Int { didSet { defaults.set(eveningHour, forKey: "meetingEveningHour") } }
    @Published private(set) var chatStatus = ""

    let assistant: AssistantController
    var conversations: () -> [Conversation] = { [] }
    /// Unterhaltungen, die auf eine Antwort warten (Nachrichten-Zentrale).
    var waiting: () -> [Conversation] = { [] }
    var drafts: (Conversation) async -> [InboxPrompt.Suggestion]? = { _ in nil }
    weak var appointments: AppointmentController? {
        didSet {
            // Neu eingetragene Vorschläge sofort in der Liste zeigen
            appointmentWatch = appointments?.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
                DispatchQueue.main.async { self?.refresh() }
            }
        }
    }
    private var appointmentWatch: AnyCancellable?
    enum Tab: Hashable { case meetings, notes }
    @Published var tab = Tab.meetings
    /// Notizen eines früheren Gesprächs rechts offen.
    @Published var openRecord: String?
    /// Formular "Neuer Termin" rechts offen.
    @Published var composing = false
    /// To-do-Liste aus dem Chat mit dir selbst.
    @Published private(set) var todos: [TodoItem] = []
    private var lastEventID: String? {
        get { defaults.string(forKey: "chatLastEventID") }
        set { defaults.set(newValue, forKey: "chatLastEventID") }
    }
    /// Erst speichern, wenn das Gespeicherte gelesen ist (Schlüsselbund kann nach einem Update gesperrt sein).
    private var storeLoaded = false
    private var unlockObserver: NSObjectProtocol?

    private func loadStore() {
        guard !storeLoaded else { return }
        let savedTodos = SealedStore.load([TodoItem].self, "todos")
        let savedBriefs = SealedStore.load([String: MeetingBrief].self, "meeting-briefs")
        if case .locked = savedTodos { return }
        if case .value(let list) = savedTodos { todos = list + todos }
        if case .value(let b) = savedBriefs {
            // Nur die letzten 30 Tage behalten
            briefs = b.filter { Date().timeIntervalSince($0.value.generatedAt) < 30 * 86400 }.mapValues { $0.withoutRepeats() }.merging(briefs) { $1 }
        }
        storeLoaded = true
    }

    private var openTodos: [TodoItem] { todos.filter { $0.done == nil } }

    private func saveTodos() {
        // Erledigtes nach 14 Tagen vergessen
        todos.removeAll { ($0.done ?? .distantFuture) < Date().addingTimeInterval(-14 * 86400) }
        if storeLoaded { SealedStore.save(todos, "todos") }
    }

    private func sendTodos() { send(AssistantChat.todoList(todos), pin: true) }

    private func markTodos(_ numbers: [Int], remove: Bool) -> [String] {
        let open = openTodos
        let chosen = numbers.compactMap { open.indices.contains($0 - 1) ? open[$0 - 1] : nil }
        for t in chosen {
            if remove { todos.removeAll { $0.id == t.id } }
            else if let i = todos.firstIndex(where: { $0.id == t.id }) { todos[i].done = Date() }
        }
        saveTodos()
        return chosen.map(\.text)
    }
    private var lastAppointments: [String] {
        get { defaults.stringArray(forKey: "chatLastAppointments") ?? [] }
        set { defaults.set(newValue, forKey: "chatLastAppointments") }
    }
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var pairingUntil = Date.distantPast
    /// Nummern der zuletzt im Chat geschickten Liste -> Termin-IDs.
    private var lastList: [String] { get { defaults.stringArray(forKey: "meetingLastList") ?? [] } set { defaults.set(newValue, forKey: "meetingLastList") } }
    private var lastHandled: Int { get { defaults.integer(forKey: "meetingLastHandled") } set { defaults.set(newValue, forKey: "meetingLastHandled") } }
    private var outbox: [(text: String, pin: Bool)] = []
    private var sending = false
    /// Gestoppt, wenn eine gesendete Nachricht nicht im eigenen Chat ankam (sie könnte woanders gelandet sein).
    @Published private(set) var sendingPaused = false

    func resumeSending() {
        sendingPaused = false
        chatStatus = "Connected"
        flushOutbox()
    }

    init(assistant: AssistantController) {
        self.assistant = assistant
        eveningList = UserDefaults.standard.object(forKey: "meetingEveningList") as? Bool ?? true
        eveningHour = UserDefaults.standard.object(forKey: "meetingEveningHour") as? Int ?? 19
        if let jid = defaults.string(forKey: "meetingChatJID") {
            paired = (jid, defaults.string(forKey: "meetingChatName") ?? "", defaults.string(forKey: "meetingChatNumber") ?? "")
        }
        loadStore()
        unlockObserver = NotificationCenter.default.addObserver(forName: Keychain.didUnlock, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadStore() }
        }
    }

    var ownEmails: Set<String> {
        Set(OwnLinks.all.map { $0.account.lowercased() }.filter { $0.contains("@") })
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Termine der nächsten 7 Tage, die nach einem Gespräch aussehen.
    #if DIAGNOSTICS
    /// Erfundene Termine für Kontrollbilder.
    func show(_ list: [MeetingInfo], brief: MeetingBrief) {
        meetings = list
        if let m = list.first { briefs[m.id] = brief; selection = m.id }
    }
    #endif

    func refresh() {
        let now = Date()
        let own = ownEmails
        let myName = NSFullUserName().lowercased()
        let all = assistant.calendar.meetings(from: now.addingTimeInterval(-3600), to: now.addingTimeInterval(7 * 86400))
            .map { m in
                // Sich selbst nicht als Teilnehmende zählen (eigene Adressen, eigener Name)
                let others = m.attendees.filter { p in
                    !own.contains(p.email.lowercased()) && !(myName.count > 3 && p.name.lowercased() == myName)
                }
                var copy = MeetingInfo(id: m.id, title: m.title, start: m.start, end: m.end, location: m.location, notes: m.notes,
                                       url: m.url, calendar: m.calendar, attendees: others, allDay: m.allDay)
                copy.organizedByMe = m.organizedByMe
                return copy
            }
        allEvents = all
        meetings = all.filter { MeetingPrep.worthPreparing($0, ownEmails: own) && $0.end > now }
        if selection == nil { selection = meetings.first?.id }
    }

    func meetings(day: Int) -> [MeetingInfo] {
        let cal = Calendar.current
        guard let d = cal.date(byAdding: .day, value: day, to: cal.startOfDay(for: Date())) else { return [] }
        return meetings.filter { cal.isDate($0.start, inSameDayAs: d) }
    }

    // MARK: Vorbereiten

    @discardableResult
    func prepare(_ m: MeetingInfo) async -> MeetingBrief? {
        guard !working.contains(m.id) else { return nil }
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else {
            error = "No model: choose one in Settings → Model"
            return nil
        }
        working.insert(m.id)
        defer { working.remove(m.id) }
        let own = ownEmails
        let terms = MeetingPrep.terms(m, ownEmails: own)
        let convs = conversations()
        let rules = assistant.settings.rules
        // Dateien: Firma/Namen und, getrennt, die Themenwörter der Einladung (sonst müssten beide zugleich vorkommen)
        let topic = MeetingPrep.noteTerms(m, rules: rules)
        async let docs = Task.detached(priority: .userInitiated) { () -> [AssistantSnippet] in
            let exclude = rules.spotlight.excludePathContains
            var out = DocumentSource.search(terms: terms, files: true, mail: true, exclude: exclude, deadline: 2.5)
            if !topic.isEmpty {
                let seen = Set(out.map(\.title))
                out += DocumentSource.search(terms: topic, files: true, mail: true, exclude: exclude, deadline: 2.5)
                    .filter { !seen.contains($0.title) }
            }
            return Array(out.prefix(7))
        }.value
        let related = await Task.detached(priority: .userInitiated) {
            MeetingPrep.related(convs, meeting: m, terms: terms, ownEmails: own)
        }.value
        let files = await docs.enumerated().map { i, d in
            AssistantSnippet(id: "f\(i + 1)", kind: d.kind, title: d.title, text: d.text, date: d.date, fileURL: d.fileURL, score: d.score)
        }
        let previous = assistant.calendar.previous(title: m.title, before: m.start)
        let memory = MeetingPrompt.relevantMemory(
            assistant.longMemory.recall(for: m.title + " " + terms.joined(separator: " "), app: "Calendar").text, terms: terms)
        // Notizen aus früheren Gesprächen mit denselben Leuten und was man sich selbst schon aufgeschrieben hat
        let archive = MeetingArchive.shared
        let earlier = MeetingRecord.earlier(archive.records, for: m, ownEmails: own)
        let noted = archive.notes(for: m.id)
        let snippets = earlier + (noted.isEmpty ? [] : [AssistantSnippet(id: "own", kind: .file, title: "Your notes", text: String(noted.prefix(2000)))]) + related + files
        lastCounts = "mails/chats \(related.count), files \(files.count), earlier \(previous.count), memory \(memory.isEmpty ? 0 : 1), terms \(terms.count)+\(topic.count)"
        let user = MeetingPrompt.user(m, snippets: snippets, previous: previous, memory: memory, me: NSFullUserName(), around: llm.isSmall ? [] : allEvents)   // Das kleine Modell mischt Nachbartermine in die Zusammenfassung
        do {
            let raw = try await llm.complete(system: MeetingPrompt.system, user: user, schema: MeetingPrompt.schema, maxTokens: 1800)
            guard var brief = MeetingPrompt.parse(raw, snippets: snippets) else { error = "The model's answer couldn't be read"; return nil }
            brief.generatedAt = Date()
            briefs[m.id] = brief
            error = nil
            saveBriefs()
            return brief
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    // MARK: Chat mit sich selbst (WhatsApp)

    func startPairing() {
        pairing = true
        pairingUntil = Date().addingTimeInterval(15 * 60)
        chatStatus = "Send “attachbar” to yourself in WhatsApp (the chat with your own name)."
        tick()
    }

    func unpair() {
        paired = nil
        pairing = false
        for k in ["meetingChatJID", "meetingChatName", "meetingChatNumber"] { defaults.removeObject(forKey: k) }
        chatStatus = ""
    }

    private func tick() {
        flushOutbox()
        if Calendar.current.component(.minute, from: Date()) % 10 == 0 { refresh() }
        if pairing {
            if Date() > pairingUntil { pairing = false; chatStatus = "Not connected: no “attachbar” found in the last 15 minutes." }
            else if let found = MessageSources.whatsAppSelfChat() {
                paired = found
                pairing = false
                defaults.set(found.jid, forKey: "meetingChatJID")
                defaults.set(found.name, forKey: "meetingChatName")
                defaults.set(found.number, forKey: "meetingChatNumber")
                lastHandled = MessageSources.whatsAppMessages(jid: found.jid, limit: 1).last.flatMap { Int($0.id) } ?? 0
                chatStatus = "Connected"
                send(MeetingChat.botPrefix + "Hi, ich bin deine AttachBar-Assistentin. " + String(MeetingChat.help.dropFirst(MeetingChat.botPrefix.count)))
            }
        }
        guard let chat = paired else { return }
        readCommands(chat.jid)
        eveningDigest()
        flushOutbox()
    }

    private func readCommands(_ jid: String) {
        let msgs = MessageSources.whatsAppMessages(jid: jid, limit: 10)
        let new = msgs.filter { (Int($0.id) ?? 0) > lastHandled }
        guard !new.isEmpty else { return }
        lastHandled = new.compactMap { Int($0.id) }.max() ?? lastHandled
        for msg in new where msg.isFromMe && !MeetingChat.isBot(msg.text) {
            // Nur frische Befehle (nicht, was vor Stunden im Chat stand)
            guard Date().timeIntervalSince(msg.date) < 30 * 60, let cmd = MeetingChat.command(msg.text) else { continue }
            handle(cmd)
        }
    }

    private func handle(_ cmd: MeetingChat.Command) {
        refresh()
        switch cmd {
        case .help, .pair: send(MeetingChat.help)
        case .list(let day): sendList(day: day)
        case .week:
            lastList = meetings.map(\.id)
            send(MeetingChat.list(meetings, heading: "Nächste 7 Tage", prepared: Set(briefs.keys)))
        case .stop: eveningList = false; send(MeetingChat.botPrefix + "Okay, abends schicke ich keine Liste mehr. „start“ schaltet sie wieder ein.")
        case .start: eveningList = true; send(MeetingChat.botPrefix + "Okay, ab heute schicke ich dir um \(eveningHour) Uhr die Termine für morgen.")
        case .prepare(let numbers):
            let ids = lastList
            let chosen = numbers.compactMap { n in ids.indices.contains(n - 1) ? meetings.first { $0.id == ids[n - 1] } : nil }
            guard !chosen.isEmpty else { send(MeetingChat.botPrefix + "Die Nummer kenne ich nicht. Schreib „morgen“ oder „woche“ für eine neue Liste."); return }
            prepareAndSend(chosen)
        case .prepareTitle(let word):
            let hits = meetings.filter { $0.title.lowercased().contains(word) }
            guard let first = hits.first else { send(MeetingChat.botPrefix + "Keinen Termin mit „\(word)“ in den nächsten 7 Tagen gefunden."); return }
            prepareAndSend([first])
        case .unanswered:
            let list = waiting().map { c in
                (name: c.name, channel: c.channel.label,
                 waiting: c.waitingSince.map { Inbox.waitingLabel($0) } ?? "",
                 preview: (c.channel == .mail && !c.subject.isEmpty ? c.subject + ": " : "")
                    + (c.unanswered.last?.text ?? "").replacingOccurrences(of: "\n", with: " "))
            }
            send(MeetingChat.unanswered(list))
        case .appointments:
            let list = appointments?.pending ?? []
            lastAppointments = list.map(\.id)
            send(MeetingChat.appointments(list))
        case .confirm(let numbers), .reject(let numbers):
            let adding: Bool = { if case .confirm = cmd { return true } else { return false } }()
            guard let ctl = appointments else { return }
            let ids = lastAppointments
            let pending = ctl.pending
            let chosen: [AppointmentSuggestion] = numbers.isEmpty
                ? pending.filter { ids.contains($0.id) }
                : numbers.compactMap { n in ids.indices.contains(n - 1) ? pending.first { $0.id == ids[n - 1] } : nil }
            guard !chosen.isEmpty else {
                send(MeetingChat.botPrefix + "Dazu habe ich keinen offenen Termin. „termine“ zeigt, was noch offen ist.")
                return
            }
            var done: [String] = []
            for a in chosen {
                if adding { if ctl.add(a) { done.append("✅ \(a.title) · \(a.whenText)") } else { done.append("⚠️ \(a.title): \(ctl.lastError ?? "Fehler")") } }
                else { ctl.dismiss(a); done.append("✖️ \(a.title)") }
            }
            send(MeetingChat.botPrefix + (adding ? "Eingetragen:\n" : "Verworfen:\n") + done.joined(separator: "\n"))
        case .drafts(let who):
            let all = waiting() + conversations()
            guard let c = all.first(where: { $0.name.lowercased().contains(who) })
                ?? all.first(where: { AssistantText.fuzzyContains($0.name, who) }) else {
                send(MeetingChat.botPrefix + "Ich finde keinen Chat und keine Mail mit „\(who)“.")
                return
            }
            send(MeetingChat.botPrefix + "Ich schreibe Vorschläge für \(c.name)…")
            Task {
                let items = await drafts(c) ?? []
                send(MeetingChat.drafts(items, name: c.name))
            }
        case .ask(let q):
            Task { await chat(q) }
        case .todos:
            sendTodos()
        case .done(let numbers):
            let done = markTodos(numbers, remove: false)
            guard !done.isEmpty else { send(MeetingChat.botPrefix + "Diese Nummer steht nicht auf der Liste. „todo“ zeigt sie."); return }
            sendTodos()
        case .undo:
            guard let id = lastEventID else { send(MeetingChat.botPrefix + "Ich habe zuletzt nichts eingetragen, das ich zurücknehmen könnte."); return }
            lastEventID = nil
            send(MeetingChat.botPrefix + (assistant.calendar.removeEvent(id: id) ? "Okay, der Termin ist wieder gelöscht." : "Den Termin finde ich nicht mehr im Kalender."))
        }
    }

    /// Freie Nachricht: Das Modell plant Antwort und Aktionen (Termin eintragen, To-do, nachschlagen …).
    private func chat(_ text: String) async {
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else {
            send(MeetingChat.botPrefix + "Kein KI-Modell eingerichtet (AttachBar → Einstellungen).")
            return
        }
        let history = paired.map { MessageSources.whatsAppMessages(jid: $0.jid, limit: 20) } ?? []
        let past = history.dropLast().filter { Date().timeIntervalSince($0.date) < 6 * 3600 }
            .map { (fromBot: MeetingChat.isBot($0.text), text: $0.text, date: $0.date) }
        let pendingAppts = (appointments?.pending ?? []).map { "\($0.title) · \($0.whenText)" }
        let user = AssistantChat.user(message: text, history: Array(past), todos: todos, agenda: assistant.calendar.agenda(),
                                      waiting: waiting().prefix(10).map { "\($0.name) (\($0.channel.label))" },
                                      pendingAppointments: pendingAppts,
                                      memory: assistant.longMemory.recall(for: text, app: "WhatsApp").text)
        let plan: AssistantChat.Plan
        do {
            let raw = try await llm.complete(system: AssistantChat.system, user: user, schema: AssistantChat.schema, maxTokens: 900)
            guard let p = AssistantChat.parse(raw) else { send(MeetingChat.botPrefix + "Das habe ich nicht verstanden. „hilfe“ zeigt, was ich kann."); return }
            plan = p
        } catch {
            send(MeetingChat.botPrefix + "Das hat gerade nicht geklappt: \(error.localizedDescription)")
            return
        }
        // Für Aktionen schickt die App ihre eigene Bestätigung (Termin, Liste); die Antwort des Modells nur,
        // wenn sie etwas fragt oder es keine solche Aktion gibt
        let confirmsItself = plan.actions.contains {
            switch $0 {
            case .addEvent, .addTodo, .doneTodo, .removeTodo, .showTodos, .lookup: return true
            default: return false
            }
        }
        if !plan.reply.isEmpty, !confirmsItself || (plan.reply.hasSuffix("?") && !plan.actions.contains { if case .lookup = $0 { return true } else { return false } }) {
            send(MeetingChat.botPrefix + plan.reply)
        }
        var todosChanged = false
        for action in plan.actions {
            switch action {
            case .addEvent(let title, let start, let end, let location):
                do {
                    let id = try assistant.calendar.addEvent(title: title, start: start, end: end, location: location,
                                                             notes: "Eingetragen von AttachBar aus deinem WhatsApp-Chat: „\(text.prefix(200))“")
                    lastEventID = id
                    let a = AppointmentSuggestion(conversationID: "self", channel: .whatsapp, who: "", title: title,
                                                  start: start, end: end, location: location, quote: "")
                    let clash = assistant.calendar.meetings(from: start, to: end).filter { $0.title != title }.map(\.title)
                    var msg = "✅ Eingetragen: *\(title)* · \(a.whenText)" + (location.isEmpty ? "" : " · \(location)")
                        + "\n📅 " + assistant.calendar.defaultCalendarName
                    if !clash.isEmpty { msg += "\n⚠️ Überschneidet sich mit: " + clash.prefix(3).joined(separator: ", ") }
                    msg += "\n„rückgängig“ löscht ihn wieder."
                    send(MeetingChat.botPrefix + msg)
                } catch {
                    send(MeetingChat.botPrefix + "Eintragen ging nicht: \(error.localizedDescription)")
                }
            case .addTodo(let items):
                for t in items { todos.append(TodoItem(text: t)) }
                todosChanged = true
            case .doneTodo(let n):
                if !markTodos(n, remove: false).isEmpty { todosChanged = true }
            case .removeTodo(let n):
                if !markTodos(n, remove: true).isEmpty { todosChanged = true }
            case .showTodos:
                todosChanged = true
            case .lookup:
                // Mit der ganzen Frage suchen ("Wann ist das nächste …"), nicht nur mit den Stichwörtern des Modells
                await lookupAndSend(text, llm: llm)
            case .unanswered: handle(.unanswered)
            case .drafts(let name): handle(.drafts(name))
            case .meetings(let day): if day >= 7 { handle(.week) } else { handle(.list(day: day)) }
            case .prepare(let title): handle(.prepareTitle(title))
            case .appointments: handle(.appointments)
            }
        }
        if todosChanged { saveTodos(); sendTodos() }
    }

    /// Frage oder Bitte aus dem Chat mit dir selbst: erst nachschlagen (Kalender, Chats, Mails, Links, Dateien,
    /// Gedächtnis), sonst mit Kalender und Gedächtnis allgemein beantworten.
    private func lookupAndSend(_ q: String, llm: AssistantLLM) async {
        if let a = await assistant.answerQuestion(q, screen: "", app: "WhatsApp", llm: llm, progress: { _, _ in }) {
            var out = MeetingChat.botPrefix + a.text
            if !a.note.isEmpty { out += "\n_\(a.note)_" }
            if let url = a.open, !a.text.contains(url.absoluteString), !url.isFileURL { out += "\n" + url.absoluteString }
            if let url = a.open, url.isFileURL { out += "\nDatei: \(url.lastPathComponent)" }
            send(out)
            return
        }
        // Allgemein: Kalender, Erinnerungen, wer wartet, Gedächtnis
        let cal = assistant.calendar
        let waitingNames = waiting().prefix(10).map { "\($0.name) (\($0.channel.label))" }.joined(separator: ", ")
        let memory = assistant.longMemory.recall(for: q, app: "WhatsApp").text
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        let user = [
            "Jetzt: \(df.string(from: Date()))",
            "Bitte oder Frage:\n<<<\(q)>>>",
            "Kalender (nächste Tage):\n" + cal.agenda(),
            cal.remindersText(),
            waitingNames.isEmpty ? "" : "Warten auf Antwort: " + waitingNames,
            memory.isEmpty ? "" : "Gedächtnis:\n" + memory,
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let system = """
        Du bist die persönliche Assistentin einer Person und antwortest ihr im WhatsApp-Chat, den sie mit sich selbst \
        führt. Erledige die Bitte oder beantworte die Frage kurz und konkret (höchstens 6 Zeilen, fürs Handy). \
        Übersetzen, Umformulieren, Zusammenfassen, kurze Texte entwerfen: einfach machen. Fakten über ihr Leben \
        (Termine, Absprachen, wer was geschickt hat) nur aus den Daten unten; steht es dort nicht, sag ehrlich, dass du \
        es nicht gefunden hast, und was sie stattdessen schreiben kann ("offen", "termine", "morgen"). Erfinde nichts. \
        Sprache der Frage, du-Form, kein Markdown außer *fett*, keine Gedankenstriche.
        Antworte nur mit JSON: {"text":"…"}
        """
        let schema: [String: Any] = ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]]
        do {
            let raw = try await llm.complete(system: system, user: user, schema: schema, maxTokens: 700)
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
            let text = (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])?["text"] as? String ?? raw
            send(MeetingChat.botPrefix + Humanize.noDashes(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        } catch {
            send(MeetingChat.botPrefix + "Das hat gerade nicht geklappt: \(error.localizedDescription)")
        }
    }

    /// Neue erkannte Termine: im Chat nachfragen, ob sie eingetragen werden sollen.
    func notifyAppointments(_ found: [AppointmentSuggestion]) {
        guard paired != nil, let ctl = appointments else { return }
        let list = ctl.pending
        guard !list.isEmpty else { return }
        lastAppointments = list.map(\.id)
        send(MeetingChat.appointments(list, intro: found.count == 1 ? "Neuer Termin erkannt:" : "Neue Termine erkannt:"))
    }

    private func sendList(day: Int) {
        let list = meetings(day: day)
        lastList = list.map(\.id)
        send(MeetingChat.list(list, heading: day == 0 ? "Heute" : "Morgen", prepared: Set(briefs.keys)))
    }

    private func prepareAndSend(_ list: [MeetingInfo]) {
        send(MeetingChat.botPrefix + "Ich bereite \(list.count == 1 ? "„\(list[0].title)“" : "\(list.count) Termine") vor, dauert etwa eine halbe Minute.")
        Task {
            for m in list {
                if let b = await prepare(m) { send(MeetingChat.brief(b, for: m)) }
                else { send(MeetingChat.botPrefix + "„\(m.title)“ konnte ich nicht vorbereiten: \(error ?? "unbekannter Fehler").") }
            }
        }
    }

    private func eveningDigest() {
        guard eveningList else { return }
        let now = Date()
        let cal = Calendar.current
        let today = cal.startOfDay(for: now).timeIntervalSince1970
        guard cal.component(.hour, from: now) >= eveningHour, defaults.double(forKey: "meetingDigestDay") < today else { return }
        defaults.set(today, forKey: "meetingDigestDay")
        refresh()
        guard !meetings(day: 1).isEmpty else { return }
        sendList(day: 1)
    }

    /// Senden über WhatsApp braucht einen entsperrten Mac (WhatsApp wird kurz bedient). Gesperrt: warten.
    private func send(_ text: String, pin: Bool = false) {
        outbox.append((text, pin))
        flushOutbox()
    }

    private func flushOutbox() {
        guard !sending, !sendingPaused, !outbox.isEmpty, let chat = paired, !Self.screenLocked else {
            if Self.screenLocked, !outbox.isEmpty { chatStatus = "\(outbox.count) message(s) waiting: the Mac is locked" }
            return
        }
        sending = true
        let (text, pin) = outbox.removeFirst()
        let conv = Conversation(channel: .whatsapp, chatID: chat.jid, name: chat.name, isGroup: false, handle: chat.number, messages: [])
        Task {
            let r = await MessageSender.whatsApp(text, conversation: conv)
            // Gegenprobe: steht die Nachricht jetzt im eigenen Chat? Wenn nicht, nichts mehr senden, bis der Nutzer nachsieht.
            if case .sent = r, !(await Self.arrived(text, jid: chat.jid)) {
                sending = false
                sendingPaused = true
                chatStatus = "Paused: the last message didn't show up in your own chat. Check WhatsApp, then resume."
                return
            }
            if case .sent = r, pin {
                try? await Task.sleep(for: .milliseconds(800))
                await MessageSender.pinLastMessage(marker: "To-do")
            }
            sending = false
            switch r {
            case .sent: chatStatus = "Connected · last message \(Date().formatted(date: .omitted, time: .shortened))"
            case .pasteNeeded(let m), .failed(let m): chatStatus = "Couldn't send: \(m)"
            }
            // Eigene Nachricht nicht als Befehl lesen
            lastHandled = max(lastHandled, MessageSources.whatsAppMessages(jid: chat.jid, limit: 1).last.flatMap { Int($0.id) } ?? 0)
            flushOutbox()
        }
    }

    /// Wartet bis zu 4 s, bis die eigene Nachricht in der WhatsApp-Datenbank im eigenen Chat steht.
    static func arrived(_ text: String, jid: String) async -> Bool {
        let probe = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        let since = Date().addingTimeInterval(-60)
        for _ in 0..<16 {
            if MessageSources.whatsAppMessages(jid: jid, limit: 5).contains(where: { $0.isFromMe && $0.date > since && $0.text.contains(probe) }) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    static var screenLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true || (d["CGSSessionScreenIsLocked"] as? Int) == 1
    }

    // MARK: Speichern

    private func saveBriefs() {
        if storeLoaded { SealedStore.save(briefs, "meeting-briefs") }
    }
}

// MARK: - Fenster

@MainActor
final class MeetingPrepWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let controller: MeetingPrepController
    let recorder: MeetingRecorder
    var openVoiceSettings: () -> Void = {}

    init(controller: MeetingPrepController, recorder: MeetingRecorder) { self.controller = controller; self.recorder = recorder }

    func toggle() {
        if let w = window, w.isVisible, NSApp.isActive, w.isKeyWindow { w.performClose(nil); return }
        show()
    }

    func show() {
        if window == nil {
            let w = EscClosingWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Meetings"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 760, height: 480)
            w.contentView = NSHostingView(rootView: MeetingPrepView(model: controller, recorder: recorder, openVoiceSettings: { [weak self] in self?.openVoiceSettings() }))
            w.center()
            w.backgroundColor = Look.baseNS
            w.setFrameAutosaveName("AttachBarMeetings")
            w.delegate = self
            window = w
        }
        controller.refresh()
        if let window { AppWindows.shared.present(window, stepsAside: true) }
    }
}

struct MeetingPrepView: View {
    @ObservedObject var model: MeetingPrepController
    @ObservedObject var recorder: MeetingRecorder
    var openVoiceSettings: () -> Void = {}
    @ObservedObject private var archive = MeetingArchive.shared
    @State private var search = ""
    @State private var hovered: String?
    @State private var windowVisible = true

    /// Ort lesbar: Video-Links als Dienstname ("Google Meet") statt der langen Adresse.
    static func place(_ location: String) -> String {
        let l = location.lowercased()
        guard l.hasPrefix("http") else { return location }
        if l.contains("meet.google.com") { return "Google Meet" }
        if l.contains("zoom.us") { return "Zoom" }
        if l.contains("teams.microsoft.com") || l.contains("teams.live.com") { return "Microsoft Teams" }
        if l.contains("webex.com") { return "Webex" }
        return URL(string: location)?.host ?? location
    }


    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 330)
                .background(Backdrop(side: true))
            Rectangle().fill(Look.line).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Backdrop())
        }
        .ignoresSafeArea()
        .tint(Look.violet)
        .onChange(of: model.tab) { _, t in if t == .notes { model.composing = false } }
    }

    // MARK: Links

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTabs(selection: $model.tab, items: [
                .init(tag: .meetings, title: "Meetings", detail: model.meetings.isEmpty ? "Next 7 days" : "\(model.meetings.count) coming up", symbol: "calendar", color: Look.violet),
                .init(tag: .notes, title: "Notes", detail: recorder.state == .running ? "Live now" : archive.records.isEmpty ? "None yet" : "\(archive.records.count) saved", symbol: "waveform", color: Look.pink),
            ])
            .padding(.horizontal, 12).padding(.top, 42).padding(.bottom, 12)
            KeychainBanner().padding(.horizontal, 12).padding(.bottom, 4)
            if model.tab == .notes { notesList } else { meetingsHead; meetingsList; chatBox.padding(12) }
        }
    }

    private var meetingsHead: some View {
        HStack(spacing: 8) {
            Text("Pick what to prepare").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Spacer()
            Button { withAnimation { model.refresh() } } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26).background(Circle().fill(Look.tint.opacity(0.10))).contentShape(Circle())
            }
            .buttonStyle(.plain).help("Reload calendar").accessibilityLabel("Reload calendar")
            Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.composing = true; model.selection = nil; model.openRecord = nil } } label: {
                Label("New", systemImage: "plus").font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Capsule().fill(model.composing ? AnyShapeStyle(Look.accent) : AnyShapeStyle(Look.tint.opacity(0.10))))
                    .foregroundStyle(model.composing ? Color.white : Color.primary).contentShape(Capsule())
            }
            .buttonStyle(.plain).help("New appointment (⌘N)")
            .keyboardShortcut("n", modifiers: .command)
        }
        .padding(.leading, 20).padding(.trailing, 14)
    }

    private var notesList: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let found = q.isEmpty ? archive.records : archive.records.filter { r in
            ([r.title, r.notes, r.summary?.plainText(title: "", date: "") ?? ""] + r.people).contains { $0.localizedCaseInsensitiveContains(q) }
        }
        return VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation { model.openRecord = nil } } label: {
                HStack(spacing: 11) {
                    IconTile(symbol: recorder.state == .running ? "record.circle" : "mic.fill", color: recorder.state == .running ? .red : Look.orange, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(recorder.state == .running ? recorder.title : "Take notes").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(recorder.state == .running ? "Live transcript" : "Start and how it works").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.tint.opacity(model.openRecord == nil ? 0.15 : 0.05)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.shine, lineWidth: 1).opacity(model.openRecord == nil ? 0.6 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 10)
            if archive.records.count > 3 {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                    TextField("Search notes", text: $search).textFieldStyle(.plain).font(.system(size: 13))
                }
                .padding(.horizontal, 11).padding(.vertical, 8)
                .background(Capsule().fill(Look.tint.opacity(0.09))).padding(.horizontal, 12)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(found.prefix(200)) { recordRow($0) }
                    if archive.records.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "text.quote").font(.system(size: 30, weight: .medium)).foregroundStyle(Look.shine)
                            Text("No notes yet").font(.system(size: 13, weight: .semibold))
                            Text("After a meeting, the summary and your tasks are here.").font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: 210).frame(maxWidth: .infinity).padding(.top, 44)
                    } else if found.isEmpty {
                        Text("Nothing found").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 30)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(.top, 4)
    }

    private var meetingsList: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if let appts = model.appointments, !appts.pending.isEmpty {
                        Text("FOUND IN YOUR CHATS")
                            .font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 2)
                        ForEach(appts.pending) { a in
                            AppointmentCard(item: a, calendarName: model.calendarName,
                                            add: { withAnimation { if appts.add(a) { model.refresh() } } },
                                            dismiss: { withAnimation { appts.dismiss(a) } })
                                .padding(.horizontal, 12)
                        }
                    }
                    ForEach(dayGroups, id: \.0) { title, list in
                        Text(title.uppercased())
                            .font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 2)
                        ForEach(list) { m in row(m) }
                    }
                    if model.meetings.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "calendar").font(.system(size: 28)).foregroundStyle(Look.faint)
                            Text("No meetings in the next 7 days").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
                .padding(.bottom, 12)
            }
    }

    private var dayGroups: [(String, [MeetingInfo])] {
        let cal = Calendar.current
        let df = DateFormatter()
        df.dateFormat = "EEEE, d MMM"
        var out: [(String, [MeetingInfo])] = []
        for m in model.meetings {
            let title = cal.isDateInToday(m.start) ? "Today" : cal.isDateInTomorrow(m.start) ? "Tomorrow" : df.string(from: m.start)
            if let i = out.firstIndex(where: { $0.0 == title }) { out[i].1.append(m) } else { out.append((title, [m])) }
        }
        return out
    }

    private func row(_ m: MeetingInfo) -> some View {
        let on = model.selection == m.id
        let hover = hovered == m.id
        let ready = model.briefs[m.id] != nil
        return Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.composing = false; model.openRecord = nil; model.selection = m.id } } label: {
            HStack(spacing: 12) {
                VStack(spacing: 1) {
                    // Wie im System eingestellt: 14:00 oder 2:00 PM
                    Text(m.start.formatted(.dateTime.hour().minute()))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 3)
                    Text("\(Int(m.end.timeIntervalSince(m.start) / 60)) min")
                        .font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
                }
                .frame(width: 54)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(on ? AnyShapeStyle(Look.accent.opacity(0.25)) : AnyShapeStyle(Look.tint.opacity(0.06))))
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        if m.joinLink != nil { Image(systemName: "video.fill").font(.system(size: 9)) }
                        else if !m.location.isEmpty { Image(systemName: "mappin").font(.system(size: 9)) }
                        Text(m.attendees.isEmpty ? (m.location.isEmpty ? m.calendar : MeetingPrepView.place(m.location))
                                                 : m.attendees.prefix(3).map { $0.name.isEmpty ? $0.email : $0.name }.joined(separator: ", "))
                            .lineLimit(1)
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if model.working.contains(m.id) {
                    ProgressView().controlSize(.small)
                } else if ready {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 15)).foregroundStyle(Look.shine)
                } else if hover {
                    Image(systemName: "sparkles").font(.system(size: 12)).foregroundStyle(.secondary).transition(.opacity)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Look.tint.opacity(on ? 0.15 : hover ? 0.05 : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Look.shine, lineWidth: 1).opacity(on ? 0.7 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovered = h ? m.id : (hovered == m.id ? nil : hovered) } }
    }

    private func recordRow(_ r: MeetingRecord) -> some View {
        let on = model.openRecord == r.id
        return Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.composing = false; model.openRecord = r.id } } label: {
            HStack(spacing: 12) {
                IconTile(symbol: "waveform", color: Look.pink, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(r.start.formatted(.dateTime.day().month(.abbreviated).hour().minute())).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if recorder.writing.contains(r.id) { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.tint.opacity(on ? 0.15 : hovered == r.id ? 0.05 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.shine, lineWidth: 1).opacity(on ? 0.7 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 10)
        .onHover { h in hovered = h ? r.id : (hovered == r.id ? nil : hovered) }
    }

    private var chatBox: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "message.fill").font(.system(size: 12)).foregroundStyle(.white)
                    .frame(width: 24, height: 24).background(Circle().fill(Color.green))
                VStack(alignment: .leading, spacing: 0) {
                    Text("WhatsApp assistant").font(.system(size: 12.5, weight: .semibold))
                    Text(model.paired == nil ? "Not connected" : "Connected to “\(model.paired?.name ?? "")”")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer()
                if model.paired != nil {
                    Menu {
                        Button("Disconnect", role: .destructive) { model.unpair() }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            if model.paired != nil {
                Text("Write “morgen” to yourself, then reply with the numbers to prepare.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Toggle("Tomorrow's list every evening", isOn: $model.eveningList).toggleStyle(.switch).controlSize(.mini)
                        .font(.system(size: 11))
                    Spacer()
                    Stepper("\(model.eveningHour):00", value: $model.eveningHour, in: 6...23)
                        .font(.system(size: 11, weight: .medium, design: .rounded)).disabled(!model.eveningList)
                }
            } else {
                Text("Control your prep from your phone, in your WhatsApp chat with yourself.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { model.startPairing() } label: {
                    Text(model.pairing ? "Waiting for “attachbar”…" : "Connect").frame(maxWidth: .infinity)
                }
                .buttonStyle(SoftButton()).disabled(model.pairing)
            }
            if !model.chatStatus.isEmpty {
                Text(model.chatStatus).font(.system(size: 10)).foregroundStyle(model.sendingPaused ? .orange : .secondary).lineLimit(3)
            }
            if model.sendingPaused {
                Button("Resume sending") { model.resumeSending() }.controlSize(.small)
            }
        }
        .padding(12)
        .background(CardSurface(radius: 14))
    }

    // MARK: Rechts

    @ViewBuilder
    private var detail: some View {
        if model.composing {
            NewAppointmentView(model: model) { withAnimation { model.composing = false } }
                .transition(.opacity)
        } else if model.tab == .notes, let id = model.openRecord, let r = archive.records.first(where: { $0.id == id }) {
            MeetingRecordView(record: r, recorder: recorder, addReminder: { t in
                do { try model.assistant.calendar.addReminder(t.what + (t.due.isEmpty ? "" : " (\(t.due))"), notes: r.title); return nil } catch { return error.localizedDescription }
            }, onDelete: { archive.delete(id); model.openRecord = nil })
            .id(id)
        } else if model.tab == .notes {
            NotesHomeView(recorder: recorder, settings: model.assistant.settings, openSettings: openVoiceSettings)
        } else if let id = model.selection, let m = model.meetings.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header(m)
                    if let b = model.briefs[m.id] {
                        brief(b, m)
                    } else if model.working.contains(m.id) {
                        loading
                    } else {
                        emptyState(m)
                    }
                    OwnNotesBox(meetingID: m.id)
                    if let e = model.error {
                        Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 36)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .id(m.id)
            .transition(.opacity)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "calendar.badge.clock").font(.system(size: 40)).foregroundStyle(Look.shine)
                Text("Choose a meeting").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }
        }
    }

    private func header(_ m: MeetingInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                chip(m.start.formatted(.dateTime.weekday(.wide).day().month(.wide)), "calendar")
                chip(m.start.formatted(date: .omitted, time: .shortened) + " to " + m.end.formatted(date: .omitted, time: .shortened), "clock")
                if !m.calendar.isEmpty { chip(m.calendar, "tray") }
            }
            Text(m.title).font(.system(size: 28, weight: .bold)).fixedSize(horizontal: false, vertical: true)
            if !m.location.isEmpty && !m.location.lowercased().contains("teams") && !m.location.lowercased().contains("zoom")
                && m.joinLink?.absoluteString != m.location.trimmingCharacters(in: .whitespaces) {
                Label(m.location, systemImage: "mappin.and.ellipse").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 8) {
                if !m.attendees.isEmpty {
                    HStack(spacing: -6) {
                        ForEach(Array(m.attendees.prefix(6).enumerated()), id: \.offset) { i, p in avatar(p, i) }
                        Text(m.attendees.prefix(4).map { $0.name.isEmpty ? $0.email : $0.name }.joined(separator: ", ")
                             + (m.attendees.count > 4 ? " +\(m.attendees.count - 4)" : ""))
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 14).lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                if DictationController.isSupported {
                    Button { Task { await recorder.start(m) } } label: { Label("Take notes", systemImage: "waveform") }
                        .buttonStyle(SoftButton()).disabled(recorder.state == .running || recorder.state == .summarizing)
                        .help("Writes down what is said, on this Mac. Tell the others first.")
                }
                if let link = m.joinLink {
                    Button { NSWorkspace.shared.open(link) } label: { Label("Join", systemImage: "video.fill") }
                        .buttonStyle(SoftButton())
                }
                if model.briefs[m.id] != nil {
                    Button { Task { await model.prepare(m) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .buttonStyle(SoftButton()).disabled(model.working.contains(m.id))
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.briefs[m.id]?.plainText(for: m) ?? "", forType: .string)
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .buttonStyle(SoftButton())
                }
            }
            .controlSize(.regular)
        }
    }

    private func chip(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(Look.tint.opacity(0.07)))
            .foregroundStyle(.secondary)
    }

    private func avatar(_ p: MeetingInfo.Person, _ i: Int) -> some View {
        let source = p.name.isEmpty ? p.email : p.name
        let initials = source.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
        let colors = [Look.violet, Look.blue, Look.pink, Look.orange, Look.teal, Color.indigo]
        return Text(initials.isEmpty ? "?" : initials)
            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Circle().fill(colors[abs(source.hashValue) % colors.count]))
            .overlay(Circle().strokeBorder(Look.base, lineWidth: 2))
            .help(p.name.isEmpty ? p.email : "\(p.name) · \(p.email)")
    }

    private func emptyState(_ m: MeetingInfo) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("AttachBar reads what's already on your Mac about this meeting:")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    source("envelope", "Mails & chats")
                    source("doc.text", "Files")
                    source("clock.arrow.circlepath", "Earlier meetings")
                    source("brain", "Memory")
                }
            }
            Button { Task { await model.prepare(m) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                    Text("Prepare this meeting").font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.vertical, 11)
                .background(Capsule().fill(Look.accent))
                .shadow(color: Glow.colors[0].opacity(0.4), radius: 10, y: 3)
            }
            .buttonStyle(.plain)
            Text("Summary, latest status, open points, topics and questions. About 5 seconds.")
                .font(.system(size: 11)).foregroundStyle(Look.faint)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card)
    }

    private func source(_ symbol: String, _ title: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Look.tint.opacity(0.06)))
    }

    private var loading: some View {
        TimelineView(.animation(paused: !windowVisible)) { t in
            let angle = t.date.timeIntervalSinceReferenceDate * 240
            HStack(spacing: 14) {
                Circle().trim(from: 0, to: 0.7)
                    .stroke(Glow.gradient(angle / 3), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .frame(width: 22, height: 22)
                    .rotationEffect(.degrees(angle))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Preparing…").font(.system(size: 14, weight: .semibold))
                    Text("Reading mails, chats, files and earlier meetings").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(card)
        }
        .background(WindowVisibility(visible: $windowVisible))
    }

    private var card: some View { CardSurface() }

    private func brief(_ b: MeetingBrief, _ m: MeetingInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Kurzfassung hervorgehoben
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(Look.accent).frame(width: 4)
                Text(b.summary).font(.system(size: 14.5)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(card)
            section("Latest status", "clock.arrow.circlepath", .blue, b.status.map { ($0.text, $0.source) })
            section("Open points", "exclamationmark.circle.fill", .orange, b.open.map { ($0.text, $0.source) })
            section("Bring up", "bubble.left.and.bubble.right.fill", Look.violetText, b.topics.map { ($0.text, $0.source) })
            section("Questions to ask", "questionmark.circle.fill", .teal, b.questions.map { ($0, "") })
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(Look.shine)
                Text("Prepared \(b.generatedAt.formatted(date: .abbreviated, time: .shortened))"
                     + (b.sources.isEmpty ? " · no matching mails or files" : " · \(b.sources.count) source\(b.sources.count == 1 ? "" : "s")"))
            }
            .font(.system(size: 11)).foregroundStyle(Look.faint)
            .help(b.sources.joined(separator: "\n"))
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ symbol: String, _ color: Color, _ items: [(String, String)]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(color)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(color.opacity(0.8)).frame(width: 5, height: 5).offset(y: -2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.0).font(.system(size: 13)).lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            if !item.1.isEmpty {
                                Text(item.1).font(.system(size: 10.5)).foregroundStyle(Look.faint).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(card)
        }
    }
}

/// Fenster, das sich mit esc schließt (wenn gerade kein Textfeld oder Menü esc für sich braucht).
final class EscClosingWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(nil) }
}
