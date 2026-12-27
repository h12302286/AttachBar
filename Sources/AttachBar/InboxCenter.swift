import AppKit
import CryptoKit
import SwiftUI
import AttachBarCore

/// Nachrichten-Zentrale: alle unbeantworteten Unterhaltungen aus WhatsApp und iMessage in einem Fenster, je drei
/// Antwortvorschläge im Ton, in dem die Person mit diesem Menschen schreibt, und Senden mit einem Klick
/// (5 Sekunden lang rückgängig zu machen). Inhalte bleiben im Speicher; an das Modell geht nur die eine Unterhaltung.
@MainActor
final class InboxController: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published var selectedID: String?
    @Published private(set) var suggestions: [String: [InboxPrompt.Suggestion]] = [:]
    @Published private(set) var loading: Set<String> = []
    /// Chats, für die das Erzeugen zuletzt fehlschlug: nicht sofort wieder anfragen (sonst Schleife und Kosten).
    private var failedAt: [String: Date] = [:]
    /// Letzter Fehler beim Erzeugen (für die Statuszeile).
    private(set) var lastError: String?
    @Published private(set) var tones: [String: ToneProfile] = [:]
    @Published var draft = ""
    @Published private(set) var pending: Pending?
    @Published private(set) var notice = ""
    @Published private(set) var refreshing = false
    @Published private(set) var access: [Channel: MessageSources.Access] = [:]
    /// Alle Unterhaltungen der letzten 14 Tage (auch beantwortete), für die Suche des Claude-Connectors.
    private(set) var allConversations: [Conversation] = []
    private(set) var loadedAt = Date.distantPast
    /// Mail-Kontakte aus Apple Mail (Name, Adresse, eigenes Konto, Betreffe) für "Neue Nachricht".
    private(set) var mailPeople: [(name: String, email: String, account: String, context: String)] = []

    struct Pending: Equatable {
        let conversationID: String
        let text: String
        let deadline: Date
    }

    private let assistant: AssistantController
    private var sendTask: Task<Void, Never>?
    private var cancelSend: (() -> Void)?
    private var timer: Timer?
    /// Erledigt markiert (Unterhaltung + letzte Nachricht, gehasht): bleibt weg, bis etwas Neues kommt.
    private var done: Set<String> = DemoData.isOn ? [] : Set(UserDefaults.standard.stringArray(forKey: "inboxDone") ?? [])

    private(set) lazy var compose = ComposeModel(assistant: assistant, inbox: self)
    /// Erkannte Termine (Vorschläge zum Eintragen); gesetzt vom AppDelegate.
    lazy var appointments = AppointmentController(assistant: assistant)
    var calendarName: String { assistant.calendar.defaultCalendarName }

    init(assistant: AssistantController) { self.assistant = assistant }

    var selected: Conversation? { conversations.first { $0.id == selectedID } ?? followUps.first { $0.id == selectedID } }
    /// Eigene Mails mit einer Frage, auf die noch niemand geantwortet hat ("Waiting for them").
    @Published private(set) var followUps: [Conversation] = []
    /// Entwurf wird gerade in Outlook oder Apple Mail abgelegt.
    @Published private(set) var saving = false

    static func key(_ c: Conversation) -> String { c.id + "|" + (c.last?.id ?? "") }

    private static func doneKey(_ c: Conversation) -> String {
        let digest = SHA256.hash(data: Data(key(c).utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Laden

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    struct Snapshot: Sendable {
        let all: [Conversation]
        let open: [Conversation]
        let tones: [String: ToneProfile]
        let access: [Channel: MessageSources.Access]
        var mailErrors: [String] = []
        var mailPeople: [(name: String, email: String, account: String, context: String)] = []
        var signatures: [String: String] = [:]
        var myAddresses: Set<String> = []
        var ownTo: [String: [String]] = [:]
        var ownGeneral: [String] = []
        var waiting: [Conversation] = []
    }

    /// Eigene Mails für Antworten auf Mails, die nicht als Unterhaltung geladen sind.
    private var myAddresses: Set<String> = []
    private var ownTo: [String: [String]] = [:]
    private var ownGeneral: [String] = []

    /// Liest beide Quellen im Hintergrund (Datenbanken, Kontakte, Ton-Profile).
    static func load() async -> Snapshot {
        if DemoData.isOn {
            let all = DemoData.conversations.filter { $0.channel == .mail || AppSettings.shared.chatsEnabled }
            var tones: [String: ToneProfile] = [:]
            for c in all { tones[c.id] = ToneProfile.build(for: c) }
            for c in DemoData.waiting { tones[c.id] = ToneProfile.build(for: c) }
            return Snapshot(all: all, open: all, tones: tones, access: [.mail: .ok], waiting: DemoData.waiting)
        }
        let chats = AppSettings.shared.chatsEnabled
        let myNames = NSFullUserName().split(separator: " ").map(String.init)
        async let mail = GraphMail.shared.conversations()
        var snap = await Task.detached(priority: .userInitiated) { () -> Snapshot in
            let names = ContactNames()
            var access: [Channel: MessageSources.Access] = [:]
            access[.mail] = AppleMail.access()
            if chats {
                access[.imessage] = MessageSources.access(MessageSources.iMessageDB)
                access[.whatsapp] = MessageSources.access(MessageSources.whatsAppDB)
            }
            var all: [Conversation] = []
            if access[.imessage] == .ok { all += MessageSources.iMessages(names: names) }
            if access[.whatsapp] == .ok { all += MessageSources.whatsApp(names: names) }
            let apple = AppleMail.load()
            all += apple.conversations
            let open = all.filter { Inbox.needsReply($0, myNames: myNames) }.sorted { Inbox.priority($0) > Inbox.priority($1) }
            var tones: [String: ToneProfile] = [:]
            for c in all where !c.ownHistory.isEmpty || open.contains(where: { $0.id == c.id }) {
                tones[c.id] = ToneProfile.build(for: c)
            }
            return Snapshot(all: all, open: open, tones: tones, access: access, mailPeople: apple.people,
                            signatures: apple.signatures, myAddresses: apple.myAddresses, ownTo: apple.ownTo,
                            ownGeneral: apple.ownGeneral, waiting: apple.waiting)
        }.value
        // Mails (Microsoft Graph) dazu
        let mails = await mail
        let openMail = mails.list.filter { Inbox.needsReply($0, myNames: myNames) }
        var tones = snap.tones
        for c in mails.list { tones[c.id] = ToneProfile.build(for: c) }
        // Dasselbe Konto in Apple Mail und über Microsoft 365: jede offene Mail nur einmal
        var seen = Set<String>()
        let waiting = (await GraphMail.shared.waiting + snap.waiting).filter { seen.insert($0.handle + "|" + MailMatch.normalizeSubject($0.subject)).inserted }
            .sorted { ($0.last?.date ?? .distantPast) > ($1.last?.date ?? .distantPast) }
        for c in waiting { tones[c.id] = ToneProfile.build(for: c) }
        let open = (snap.open + openMail).sorted { Inbox.priority($0) > Inbox.priority($1) }
        snap = Snapshot(all: snap.all + mails.list, open: open, tones: tones, access: snap.access, mailErrors: mails.errors,
                        mailPeople: snap.mailPeople, signatures: snap.signatures,
                        myAddresses: snap.myAddresses.union(GraphMail.accounts.map { $0.email.lowercased() }),
                        ownTo: snap.ownTo.merging(await GraphMail.shared.ownTo) { a, b in a.count >= b.count ? a : b },
                        ownGeneral: snap.ownGeneral.isEmpty ? await GraphMail.shared.ownGeneral : snap.ownGeneral, waiting: waiting)
        return snap
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task { await reload(); }
    }

    /// Neu laden und anzeigen; gibt den Stand zurück (auch für den Claude-Connector).
    @discardableResult
    func reload() async -> Snapshot {
        refreshing = true
        let snap = await Self.load()
        refreshing = false
        access = snap.access
        tones = snap.tones
        if let e = snap.mailErrors.first { notice = "Mail: \(e)" }
        allConversations = snap.all
        mailPeople = snap.mailPeople
        myAddresses = snap.myAddresses
        if !snap.ownTo.isEmpty { ownTo = snap.ownTo }
        if !snap.ownGeneral.isEmpty { ownGeneral = snap.ownGeneral }
        if !snap.signatures.isEmpty { AppleMail.signatures = snap.signatures }
        loadedAt = Date()
        let visible = snap.open.filter { !done.contains(Self.doneKey($0)) && $0.id != pending?.conversationID }
        conversations = visible
        followUps = snap.waiting.filter { !done.contains(Self.doneKey($0)) && $0.id != pending?.conversationID }
        if selectedID == nil || !(visible + followUps).contains(where: { $0.id == selectedID }) {
            select(visible.first?.id)
        }
        // Vorschläge für die obersten vorbereiten, aber nur, wenn das Fenster offen ist
        if timer != nil { for c in visible.prefix(5) { generate(c) } }
        return snap
    }

    // MARK: Vorbereitete Antworten (Outlook, Apple Mail)

    /// Im Hintergrund: neue Mails laden und für die neuesten offenen schon Antworten schreiben (je Mail einmal).
    func prepareInBackground() {
        let settings = AppSettings.shared
        // Auch ohne vorbereitete Antworten: die Terminsuche sieht neue Mails nur, wenn sie geladen werden
        guard settings.prepareReplies || settings.appointmentDetect, timer == nil, !refreshing else { return }
        Task {
            let snap = await reload()
            guard settings.prepareReplies else { return }
            for c in snap.open.filter({ $0.channel == .mail && !done.contains(Self.doneKey($0)) }).prefix(6) { prepare(c) }
        }
    }

    /// Antwort für die Mail, auf die gerade in Outlook oder Apple Mail geantwortet wird: vorbereitet, sonst jetzt
    /// geschrieben (wartet bis zu 12 s). nil, wenn die Mail nicht eindeutig zu finden ist.
    func preparedReply(before: String, after: String) async -> [InboxPrompt.Suggestion]? {
        if allConversations.isEmpty || Date().timeIntervalSince(loadedAt) > 120 { await reload() }
        guard let c = replyTarget(after) else { return nil }
        let key = Self.key(c)
        if suggestions[key] == nil { generate(c) }
        for _ in 0..<120 {
            if let list = suggestions[key], !list.isEmpty {
                return list.map { InboxPrompt.Suggestion(label: $0.label, text: MailMatch.adapt($0.text, before: before)) }
            }
            if !loading.contains(key) { return nil }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// Die Unterhaltung, auf deren neueste zitierte Mail geantwortet wird. Eine geladene zählt nur, wenn genau diese
    /// Mail dort die neueste ist (sonst käme die Antwort auf eine andere Mail mit demselben Betreff). Fehlt sie,
    /// kommt der Verlauf aus dem Zitat und der Ton aus den eigenen Mails an diese Adresse.
    private func replyTarget(_ after: String) -> Conversation? {
        let quote = MailThread.conversation(after, myAddresses: myAddresses, myName: NSFullUserName())
        let top = quote?.messages.last?.text ?? MailPrompt.original(after)
        let known = MailMatch.best(in: allConversations, header: MailMatch.header(after), original: MailPrompt.original(after))
        if let c = known, !c.unanswered.isEmpty, (c.messages.last(where: { !$0.isFromMe })?.text.count ?? 0) >= 20,
           MailMatch.isNewest(c, quoted: top) { return c }
        guard var c = quote else { return nil }
        let same = known ?? allConversations.first { $0.channel == .mail && !c.handle.isEmpty && $0.handle.lowercased() == c.handle }
        let own = ownTo[c.handle] ?? (same?.historyIsGeneral == false ? same?.ownHistory : nil) ?? []
        c.ownHistory = own.isEmpty ? ownGeneral : own
        c.historyIsGeneral = own.isEmpty
        c.account = same?.account ?? ""
        c.related = same?.related
        if c.subject.isEmpty { c.subject = same?.subject ?? "" }
        return c
    }

    /// Stichworte im Antwortfeld von Outlook, Apple Mail oder Gmail: fertige Mails daraus, im Ton mit dieser Person.
    /// Lässt sich die zitierte Mail keiner Unterhaltung zuordnen, reicht das Zitat selbst.
    func written(_ notes: String, after: String, name: String) async throws -> [InboxPrompt.Suggestion] {
        if allConversations.isEmpty || Date().timeIntervalSince(loadedAt) > 120 { await reload() }
        var c = replyTarget(after) ?? Conversation(channel: .mail, chatID: "field", name: name.isEmpty ? "?" : name, isGroup: false, handle: "", messages: [
            InboxMessage(id: "q", sender: name, text: String(MailPrompt.original(after).prefix(4000)), date: Date(), isFromMe: false)], ownHistory: ownGeneral)
        if c.chatID == "field" { c.historyIsGeneral = true }
        return try await written(notes, for: c)
    }

    /// Eigene Mails als Vorbild, wenn sich die Mail unter dem Cursor gar nicht lesen lässt.
    func mailStyle(for text: String) -> [String] {
        MailStyle.examples(ownGeneral, question: text, language: InboxPrompt.language(of: text), address: nil, count: 2)
    }

    // MARK: Chats (WhatsApp, iMessage): vorbereiten, bevor der Chat offen ist

    private var chatStamp: Date?
    private var chatsRefreshing = false

    /// Letzte Änderung der Chat-Datenbanken (inklusive Write-Ahead-Log, dort landen neue Nachrichten zuerst).
    private static func chatStamp() -> Date? {
        let files = [MessageSources.iMessageDB, MessageSources.whatsAppDB].flatMap { [$0, URL(fileURLWithPath: $0.path + "-wal")] }
        return files.compactMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }.max()
    }

    /// Nur die Chats neu lesen (ca. 0,6 s im Hintergrund), Mails bleiben wie sie sind.
    func refreshChats() async {
        guard AppSettings.shared.chatsEnabled, !DemoData.isOn, !chatsRefreshing else { return }
        chatsRefreshing = true
        defer { chatsRefreshing = false }
        let stamp = Self.chatStamp()
        let (chats, newTones) = await Task.detached(priority: .userInitiated) { () -> ([Conversation], [String: ToneProfile]) in
            let names = ContactNames()
            var all: [Conversation] = []
            if MessageSources.access(MessageSources.iMessageDB) == .ok { all += MessageSources.iMessages(names: names) }
            if MessageSources.access(MessageSources.whatsAppDB) == .ok { all += MessageSources.whatsApp(names: names) }
            var tones: [String: ToneProfile] = [:]
            for c in all { tones[c.id] = ToneProfile.build(for: c) }
            return (all, tones)
        }.value
        guard AppSettings.shared.chatsEnabled else { return }        // inzwischen ausgeschaltet
        allConversations = allConversations.filter { $0.channel == .mail } + chats
        tones.merge(newTones) { _, new in new }
        chatStamp = stamp
    }

    /// Schalter "WhatsApp and Messages": Aus heißt, dass sofort nichts mehr davon im Speicher bleibt.
    func chatsSwitched(_ on: Bool) {
        chatStamp = nil
        if !on {
            allConversations.removeAll { $0.channel != .mail }
            conversations.removeAll { $0.channel != .mail }
            suggestions = suggestions.filter { $0.key.hasPrefix(Channel.mail.rawValue + ":") }
            if selected == nil { select(conversations.first?.id) }
        }
        refresh()
    }

    /// Alle paar Sekunden: haben sich die Chat-Datenbanken geändert? Dann neu lesen und für neue, unbeantwortete
    /// Nachrichten (letzte 3 Stunden) sofort Antworten schreiben. Je Nachricht nur einmal.
    func prepareChats() {
        guard AppSettings.shared.chatsEnabled, AppSettings.shared.assistantReplies, !DemoData.isOn, !chatsRefreshing else { return }
        let stamp = Self.chatStamp()
        guard stamp != nil, stamp != chatStamp || allConversations.isEmpty else { return }
        Task {
            await refreshChats()
            let me = NSFullUserName().split(separator: " ").map(String.init)
            let fresh = allConversations.filter { c in
                c.channel != .mail && Inbox.needsReply(c, myNames: me) && !done.contains(Self.doneKey(c))
                    && (c.last?.date ?? .distantPast) > Date().addingTimeInterval(-3 * 3600)
                    && suggestions[Self.key(c)] == nil
            }.sorted { ($0.last?.date ?? .distantPast) > ($1.last?.date ?? .distantPast) }
            for c in fresh.prefix(4) { prepare(c) }
        }
    }

    /// Schnell: der offene Chat und, falls schon fertig, seine Antworten (ohne zu warten).
    /// `skip`: der Chat ist bekannt, aber die letzte Nachricht geht in der Gruppe nicht an einen selbst. Dann soll auch
    /// kein anderer Weg etwas vorschlagen.
    func chatPeek(screen: String, window: String) async -> (name: String, key: String, items: [InboxPrompt.Suggestion]?, skip: Bool)? {
        guard !DemoData.isOn else { return nil }
        if allConversations.isEmpty { await refreshChats() }
        var match = ChatMatch.best(in: allConversations, screen: screen, window: window)
        if match == nil || match?.unanswered.isEmpty == true {
            // Neue Nachricht noch nicht geladen: nur die Chats nachlesen
            await refreshChats()
            match = ChatMatch.best(in: allConversations, screen: screen, window: window)
        }
        guard var c = match, !c.unanswered.isEmpty else { return nil }
        let myNames = NSFullUserName().split(separator: " ").map(String.init)
        // Kennung ohne bekannten Namen: auf dem Bildschirm steht, wer gemeint ist
        if c.isGroup, let i = c.messages.indices.last, c.messages[i].addressed == nil,
           case .incoming(let line)? = ReplyPrompt.lastMessage(in: screen) {
            c.messages[i].addressed = ReplyPrompt.isForOther(line, screen: screen, myNames: myNames) ? .other : Addressing.mention(line, myNames: myNames)
        }
        if c.isGroup, Addressing.forMe(c, myNames: myNames).isEmpty {
            return (c.name, "", nil, true)
        }
        let key = Self.key(c)
        if suggestions[key] == nil, recentlyFailed(key) { return nil }
        if suggestions[key] == nil { generate(c) }
        return (c.name, key, suggestions[key].flatMap { $0.isEmpty ? nil : $0 }, false)
    }

    /// Wartet (bis 45 s) auf die Antworten für einen Chat aus `chatPeek`.
    func chatWait(key: String) async -> [InboxPrompt.Suggestion]? {
        for _ in 0..<225 {
            if let s = suggestions[key], !s.isEmpty { return s }
            if !loading.contains(key) { return nil }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    /// Drei Antworten für den offenen Chat (für Aufrufer, die einfach warten wollen).
    func chatReplies(screen: String, window: String) async -> (name: String, items: [InboxPrompt.Suggestion])? {
        guard let p = await chatPeek(screen: screen, window: window), !p.skip else { return nil }
        if let items = p.items { return (p.name, items) }
        return await chatWait(key: p.key).map { (p.name, $0) }
    }

    /// Aktueller Stand, höchstens `maxAge` Sekunden alt.
    func fresh(maxAge: TimeInterval = 30) async {
        if Date().timeIntervalSince(loadedAt) > maxAge { await reload() }
    }

    func conversation(_ id: String) -> Conversation? {
        conversations.first { $0.id == id } ?? allConversations.first { $0.id == id }
    }

    func select(_ id: String?) {
        selectedID = id
        draft = ""
        notice = ""
        if let c = selected {
            generate(c)
            if let first = suggestions[Self.key(c)]?.first { draft = first.text }
        }
    }

    // MARK: Vorschläge

    /// Schlüssel entsperrt oder Modell gewechselt: Vorschläge neu schreiben lassen.
    func forgetSuggestions() {
        suggestions.removeAll()
        failedAt.removeAll()
        prepareInBackground()
    }

    func recentlyFailed(_ key: String) -> Bool {
        failedAt[key].map { Date().timeIntervalSince($0) < 120 } ?? false
    }

    /// Im Voraus schreiben: niemand wartet darauf, beim Modell auf dem Gerät geht alles andere vor.
    private func prepare(_ c: Conversation) {
        // Schlüssel gesperrt: nicht auf Vorrat mit dem kleinen Modell schreiben, sonst liegen dessen Antworten später bereit
        guard !assistant.keyIsLocked else { return }
        ModelPriority.$current.withValue(.background) { ModelPriority.$tag.withValue(Self.key(c)) { generate(c) } }
    }

    func generate(_ c: Conversation, force: Bool = false) {
        let key = Self.key(c)
        if loading.contains(key), ModelPriority.current > .background { AppleIntelligence.raise(key) }
        guard force || suggestions[key] == nil, !loading.contains(key) else { return }
        guard force || !recentlyFailed(key) else { return }
        if DemoData.isOn, let canned = DemoData.suggestions[c.chatID] {
            loading.insert(key)
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                self.loading.remove(key)
                self.suggestions[key] = canned
                if self.selectedID == c.id, self.draft.isEmpty { self.draft = canned[0].text }
            }
            return
        }
        let model = assistant.makeSmartLLM() ?? assistant.makeLLM()
        // Nachfragen kann der Code selbst; das kleine Modell erfand dabei Fristen
        if c.isFollowUp, model?.isSmall != false {
            let list = FollowUp.replies(c, tone: tones[c.id] ?? ToneProfile.build(for: c), myName: DemoData.isOn ? "Alex Berger" : NSFullUserName())
            if !list.isEmpty {
                suggestions[key] = list
                if selectedID == c.id, draft.isEmpty { draft = list[0].text }
                return
            }
        }
        guard let llm = model else {
            notice = "No model set up (Settings → AI model)."
            failedAt[key] = Date()
            lastError = "no AI model set up"
            return
        }
        loading.insert(key)
        var c = c
        if c.chatID.hasPrefix("applemail|"), let i = c.messages.lastIndex(where: { !$0.isFromMe }),
           c.messages[i].text.count < 300, let full = AppleMail.content(c.chatID), full.count > c.messages[i].text.count {
            let m = c.messages[i]
            c.messages[i] = InboxMessage(id: m.id, sender: m.sender, text: String(full.prefix(4000)), date: m.date, isFromMe: false)
            // Auch im Fenster zeigen (die Übersicht von Apple Mail hat bei neuen Mails oft noch keinen Text)
            if let j = conversations.firstIndex(where: { $0.id == c.id }) { conversations[j].messages = c.messages }
        }
        let tone = tones[c.id] ?? ToneProfile.build(for: c)
        let question = c.unanswered.map(\.text).joined(separator: "\n")
        let calendar = assistant.calendar
        // Fragt jemand nach Zeit, ohne Tag ("Wann passt es Ihnen?"): freie Zeiten der nächsten Werktage
        var days = DateMentions.days(in: question)
        if days.isEmpty, Agenda.isOffer(question) { days = DateMentions.workdays(from: Date(), count: 5) }
        let agenda = calendar.agenda()
        let availability = calendar.availability(days: days, question: question)
        let events = calendar.agendaEvents()
        let memory = assistant.longMemory.recall(for: String(question.suffix(400)), app: c.channel.label).text
        let me = NSFullUserName()
        Task {
            // Bilder im Chat: lokal beschreiben und, wo das Modell Bilder versteht, mitschicken
            let prepared = await ChatImageLoader.prepare(c)
            let c = prepared.conversation
            let images = prepared.images
            let user = InboxPrompt.user(c, tone: tone, myName: me, agenda: agenda, availability: availability, memory: memory,
                                        small: llm.isSmall)
            var raw: String?
            do {
                raw = try await LLMInput.$images.withValue(images) {
                    try await llm.complete(system: InboxPrompt.system, user: user, schema: InboxPrompt.schema, maxTokens: 1500)
                }
            } catch {
                self.lastError = error.localizedDescription
                NSLog("AttachBar replies failed: %@", "\(error)")
            }
            var parsed = raw.map { InboxPrompt.finish($0, conversation: c, tone: tone, myName: me) } ?? []
            // Antwort in der Sprache der Mail: falsche Sprache aussortieren, notfalls einmal neu anfragen
            if let lang = InboxPrompt.replyLanguage(c), !parsed.isEmpty {
                var ok = InboxPrompt.inLanguage(parsed, lang)
                if ok.isEmpty {
                    let again = try? await LLMInput.$images.withValue(images) {
                        try await llm.complete(system: InboxPrompt.system, user: user + "\n" + InboxPrompt.languageRetry(lang),
                                               schema: InboxPrompt.schema, maxTokens: 1500)
                    }
                    ok = InboxPrompt.inLanguage(again.map { InboxPrompt.finish($0, conversation: c, tone: tone, myName: me) } ?? [], lang)
                }
                if !ok.isEmpty { parsed = ok }
            }
            // Vorschläge, die Zeit anbieten, wo ein Termin ist, fliegen raus
            parsed = parsed.filter { !Agenda.conflicts($0.text, context: question, events: events) }
            // Mails: Zahlen, Daten und Uhrzeiten müssen irgendwo stehen. Die eigenen Vorbild-Mails zählen nicht dazu.
            if c.channel == .mail {
                let known = (c.messages.map(\.text) + (c.related ?? []).map(\.text)
                    + [c.subject, agenda, availability, memory, String(Calendar.current.component(.year, from: Date()))]).joined(separator: " ")
                parsed = parsed.filter { ReplyPrompt.isGrounded($0.text, known: known, freeTimes: !availability.isEmpty) }
            }
            self.loading.remove(key)
            if parsed.isEmpty {
                self.failedAt[key] = Date()
                if raw != nil {
                    self.lastError = "the model's answer could not be used"
                    NSLog("AttachBar replies empty after parsing (%d characters returned)", raw?.count ?? 0)
                }
                if self.selectedID == c.id {
                    self.notice = self.lastError.map { "No suggestions: \($0)" } ?? "No suggestions received. Click ↻ to try again."
                }
                return
            }
            self.failedAt[key] = nil
            self.lastError = nil
            self.suggestions[key] = parsed
            if self.selectedID == c.id, self.draft.isEmpty { self.draft = parsed[0].text }
        }
    }

    /// Drei Antwortvorschläge für eine Unterhaltung, wartet bis sie fertig sind (für die WhatsApp-Assistentin).
    func drafts(for c: Conversation, timeout: TimeInterval = 60) async -> [InboxPrompt.Suggestion]? {
        let key = Self.key(c)
        if let s = suggestions[key] { return s }
        generate(c, force: true)
        let until = Date().addingTimeInterval(timeout)
        while Date() < until {
            if let s = suggestions[key] { return s }
            if !loading.contains(key) { return nil }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return nil
    }

    // MARK: Aus Stichworten

    /// Aus Stichworten die fertige Antwort schreiben, im Ton mit dieser Person. `draft`: was schon dasteht und geändert werden soll.
    func written(_ notes: String, for c: Conversation, draft: String = "") async throws -> [InboxPrompt.Suggestion] {
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else { throw ConnectorTools.ToolError(description: "No model set up (Settings → AI model).") }
        let tone = tones[c.id] ?? ToneProfile.build(for: c), me = NSFullUserName()
        // Nach Zeiten nur im Kalender schauen, wenn die Stichworte danach fragen ("schlag zwei Termine vor")
        let wantsTimes = notes.range(of: #"(?i)\b(termine?|zeiten|slots?|times?|kalender|calendar|vorschlagen|vorschläge)\b"#, options: .regularExpression) != nil
        let days = wantsTimes ? DateMentions.workdays(from: Date(), count: 5) : []
        let availability = wantsTimes ? assistant.calendar.availability(days: days, question: notes) : ""
        let memory = assistant.longMemory.recall(for: String(notes.suffix(300)), app: c.channel.label).text
        let user = InboxPrompt.user(c, tone: tone, myName: me, agenda: "", availability: availability, memory: memory, small: llm.isSmall, notes: notes, draft: draft)
        let raw = try await llm.complete(system: MailNotes.system, user: user, schema: InboxPrompt.schema, maxTokens: 1500)
        return InboxPrompt.finish(raw, conversation: c, tone: tone, myName: me)
    }

    /// Feld "Or say it in keywords" im Fenster: Das Ergebnis steht als Entwurf da und kommt als erste Karte dazu.
    func write(_ notes: String) {
        guard let c = selected, MailNotes.usable(notes) else { return }
        let key = Self.key(c)
        guard !loading.contains(key) else { return }
        let suggested = suggestions[key]?.contains { $0.text == draft } ?? false
        let edited = suggested || c.isFollowUp ? "" : draft.trimmingCharacters(in: .whitespacesAndNewlines)
        loading.insert(key)
        notice = ""
        Task {
            var list: [InboxPrompt.Suggestion] = []
            var problem = "No draft received, please try again."
            if DemoData.isOn { try? await Task.sleep(for: .milliseconds(700)); list = DemoData.written }
            else { do { list = try await written(notes, for: c, draft: edited) } catch { problem = error.localizedDescription } }
            loading.remove(key)
            guard !list.isEmpty else { notice = problem; return }
            suggestions[key] = list
            if selectedID == c.id { draft = list[0].text }
        }
    }

    /// Als Entwurf in Outlook oder Apple Mail ablegen, dort weiterschreiben und selbst senden.
    func saveDraft() {
        guard let c = selected, !saving else { return }
        let text = draft
        saving = true
        notice = "Saving draft…"
        Task {
            let r = await MessageSender.saveDraft(text, to: c)
            saving = false
            guard selectedID == c.id else { return }
            let app = c.chatID.hasPrefix("applemail|") || c.chatID.hasPrefix(FollowUp.prefix + "apple|") ? "Apple Mail" : "Outlook"
            switch r {
            case .sent: notice = DemoData.isOn ? "Demo mode: nothing was saved." : "Saved in your drafts in \(app). Not sent."
            case .pasteNeeded(let hint): notice = hint
            case .failed(let why): notice = "Draft not saved: \(why)"
            }
        }
    }

    func use(_ index: Int) {
        guard let c = selected, let s = suggestions[Self.key(c)], index < s.count else { return }
        draft = s[index].text
    }

    // MARK: Senden (mit 5 Sekunden zum Rückgängigmachen)

    func send() {
        Task { _ = await send(text: draft, to: selected) }
    }

    enum SendOutcome: Equatable { case sent, undone, busy, needsPaste(String), failed(String) }

    /// Senden mit 5 Sekunden Frist (Leiste "Rückgängig" unten im Fenster). Wartet bis zum Ergebnis.
    func send(text raw: String, to conversation: Conversation?) async -> SendOutcome {
        guard let c = conversation else { return .failed("Conversation not found") }
        guard pending == nil else { return .busy }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failed("Empty text") }
        if text.range(of: "\\[[^\\]]{2,30}\\]", options: .regularExpression) != nil {
            notice = "The text still contains a placeholder in square brackets."
            return .failed("Text still contains a placeholder in square brackets")
        }
        pending = Pending(conversationID: c.id, text: text, deadline: Date().addingTimeInterval(5))
        notice = ""
        // Gleich zur nächsten Unterhaltung, die gesendete verschwindet
        let next = conversations.firstIndex { $0.id == c.id }.flatMap { i in
            conversations.indices.contains(i + 1) ? conversations[i + 1].id : (i > 0 ? conversations[i - 1].id : nil)
        }
        if selectedID == c.id {
            if let next { select(next) } else { selectedID = nil; draft = "" }
        }
        conversations.removeAll { $0.id == c.id }
        followUps.removeAll { $0.id == c.id }

        let task = Task { () -> SendOutcome in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { return .undone }
            let result = await MessageSender.send(text, to: c)
            self.pending = nil
            switch result {
            case .sent:
                self.notice = DemoData.isOn ? "Demo mode: nothing was sent." : "Sent to \(c.name)."
                if !DemoData.isOn { self.assistant.longMemory.recordAccepted(text: c.unanswered.last?.text ?? "", completion: text,
                                                         app: c.channel.label, usedIDs: []) }
                // Nachgefasst: die alte Mail nicht noch einmal vorschlagen
                if c.isFollowUp { self.done.insert(Self.doneKey(c)); if !DemoData.isOn { UserDefaults.standard.set(Array(self.done), forKey: "inboxDone") } }
                return .sent
            case .pasteNeeded(let hint):
                self.notice = hint
                return .needsPaste(hint)
            case .failed(let why):
                self.notice = "Not sent: \(why)"
                if c.isFollowUp { if !self.followUps.contains(where: { $0.id == c.id }) { self.followUps.insert(c, at: 0) } }
                else if !self.conversations.contains(where: { $0.id == c.id }) { self.conversations.insert(c, at: 0) }
                return .failed(why)
            }
        }
        sendTask = Task { _ = await task.value }
        cancelSend = { task.cancel() }
        return await task.value
    }

    func undo() {
        guard let p = pending else { return }
        cancelSend?()
        cancelSend = nil
        sendTask?.cancel()
        sendTask = nil
        pending = nil
        refresh()
        selectedID = p.conversationID
        draft = p.text
        notice = "Not sent."
    }

    func markDone() {
        guard let c = selected else { return }
        markDone(c)
    }

    func markDone(_ c: Conversation) {
        done.insert(Self.doneKey(c))
        if done.count > 2000 { done = Set(done.suffix(1000)) }
        if !DemoData.isOn { UserDefaults.standard.set(Array(done), forKey: "inboxDone") }
        let i = conversations.firstIndex { $0.id == c.id } ?? 0
        conversations.removeAll { $0.id == c.id }
        followUps.removeAll { $0.id == c.id }
        if selectedID == c.id { select(conversations.indices.contains(i) ? conversations[i].id : conversations.last?.id) }
    }
}

// MARK: - Fenster

@MainActor
final class InboxWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let controller: InboxController

    init(assistant: AssistantController) {
        controller = InboxController(assistant: assistant)
    }

    func toggle() {
        if let w = window, w.isVisible, NSApp.isActive, w.isKeyWindow { w.close(); return }
        show()
    }

    func show() {
        if window == nil {
            let w = EscClosingWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Message Center"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 860, height: 520)
            w.contentView = NSHostingView(rootView: InboxView(model: controller))
            w.center()
            w.backgroundColor = Look.baseNS
            w.setFrameAutosaveName("AttachBarInbox")
            w.delegate = self
            window = w
        }
        controller.start()
        if let window { AppWindows.shared.present(window, stepsAside: true) }
    }

    func windowWillClose(_ notification: Notification) { controller.stop() }
}

// MARK: - Ansicht

struct InboxView: View {
    @ObservedObject var model: InboxController
    @ObservedObject var compose: ComposeModel
    @ObservedObject var appointments: AppointmentController
    @State private var filter: Channel?
    @State private var showAppointments = true
    @State private var showInfo = false
    @State private var notes = ""

    init(model: InboxController) {
        self.model = model
        self.compose = model.compose
        self.appointments = model.appointments
    }

    private var shown: [Conversation] {
        guard let filter else { return model.conversations }
        return model.conversations.filter { $0.channel == filter }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 330)
                .background(Backdrop(side: true).ignoresSafeArea())
            Rectangle().fill(Look.line).frame(width: 1).ignoresSafeArea()
            Group {
                if compose.open { ComposeView(model: compose) } else { detail }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop().ignoresSafeArea())
        }
        .frame(minWidth: 860, minHeight: 520)
        .overlay(alignment: .bottom) { pendingBar }
        .tint(Look.violet)
    }

    // MARK: Seitenleiste

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Spacer()
                if model.refreshing { ProgressView().controlSize(.small).padding(.trailing, 4) }
                IconButton(symbol: "arrow.clockwise", help: "Reload") { model.refresh() }
                IconButton(symbol: "square.and.pencil", help: "New Message (⌘N)") { compose.start() }
                    .keyboardShortcut("n", modifiers: .command)
            }
            .frame(height: 28)
            .padding(.horizontal, 12).padding(.top, 8)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Inbox").font(.system(size: 26, weight: .bold, design: .rounded))
                if waitingCount > 0 {
                    Text("\(waitingCount)")
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Look.violet.opacity(0.18)))
                        .foregroundStyle(Look.violetText)
                }
            }
            .padding(.horizontal, 18).padding(.top, 4)
            Text(waitingCount == 0 ? "Nothing waiting for you" : "Waiting for your reply")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.horizontal, 19).padding(.top, 1)

            // Nur Mails: Es gibt nichts zu filtern
            if model.conversations.contains(where: { $0.channel != .mail }) { filters.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8) }
            else { Spacer().frame(height: 12) }

            ScrollView {
                if !appointments.pending.isEmpty { appointmentSection.padding(.horizontal, 10).padding(.bottom, 8) }
                LazyVStack(spacing: 2) {
                    let info = shown.filter(MailTriage.isJustInfo)
                    ForEach(shown.filter { c in !info.contains { $0.id == c.id } }) { c in tappable(c) }
                    if !model.followUps.isEmpty, filter == nil || filter == .mail {
                        sectionTitle("Waiting for them", "hourglass", model.followUps.count, help: "You asked something in these mails and nobody has answered yet")
                        ForEach(model.followUps) { c in tappable(c) }
                    }
                    if !info.isEmpty {
                        Button { withAnimation(.snappy(duration: 0.2)) { showInfo.toggle() } } label: {
                            sectionTitle("Just for your information", "info.circle", info.count, open: showInfo, help: "Mails that ask nothing of you")
                        }
                        .buttonStyle(.plain)
                        if showInfo { ForEach(info) { c in tappable(c) } }
                    }
                    if shown.isEmpty, !model.conversations.isEmpty {
                        Text("Nothing open here.").font(.callout).foregroundStyle(.secondary).padding(.top, 30)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
        }
    }

    private func tappable(_ c: Conversation) -> some View {
        row(c).contentShape(Rectangle()).onTapGesture { compose.open = false; model.select(c.id) }
    }

    private func sectionTitle(_ title: String, _ symbol: String, _ n: Int, open: Bool? = nil, help: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(Look.violetText)
            Text(title)
            Text("\(n)").foregroundStyle(.secondary)
            Spacer()
            if let open { Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary) }
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
        .contentShape(Rectangle())
        .help(help)
    }

    private var waitingCount: Int { model.conversations.filter { !MailTriage.isJustInfo($0) }.count }

    private var appointmentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.snappy(duration: 0.2)) { showAppointments.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.plus").foregroundStyle(Look.violetText)
                    Text("Appointments to add").font(.system(size: 12, weight: .semibold))
                    Text("\(appointments.pending.count)").font(.system(size: 11, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Look.violet.opacity(0.18))).foregroundStyle(Look.violetText)
                    Spacer()
                    Image(systemName: showAppointments ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            if showAppointments {
                ForEach(appointments.pending) { a in
                    AppointmentCard(item: a, calendarName: model.calendarName,
                                    add: { withAnimation { _ = appointments.add(a) } },
                                    dismiss: { withAnimation { appointments.dismiss(a) } })
                }
                if let e = appointments.lastError {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
        }
    }

    private var filters: some View {
        HStack(spacing: 6) {
            chip(nil, "All", model.conversations.count)
            ForEach([Channel.mail, .whatsapp, .imessage], id: \.self) { ch in
                let n = model.conversations.filter { $0.channel == ch }.count
                if n > 0 { chip(ch, ch.label, n) }
            }
            Spacer(minLength: 0)
        }
    }

    private func chip(_ ch: Channel?, _ title: String, _ n: Int) -> some View {
        let on = filter == ch
        return Button { withAnimation(.snappy(duration: 0.2)) { filter = ch } } label: {
            HStack(spacing: 4) {
                Text(title)
                Text("\(n)").foregroundStyle(on ? Color.white.opacity(0.8) : Color.secondary)
            }
            .lineLimit(1).fixedSize()
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(on ? AnyShapeStyle(Look.accent) : AnyShapeStyle(Look.tint.opacity(0.10))))
            .foregroundStyle(on ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func row(_ c: Conversation) -> some View {
        let selected = c.id == model.selectedID && !compose.open
        let preview = (c.isFollowUp ? (c.last?.text ?? "") : c.channel == .mail ? (c.unanswered.last?.text ?? "") : c.unanswered.map(\.text).joined(separator: " · "))
            .replacingOccurrences(of: "\n", with: " ")
        return HStack(alignment: .top, spacing: 11) {
            Avatar(name: c.name, size: 38, channel: c.channel, group: c.isGroup)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(c.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text((c.isFollowUp ? c.last?.date : c.waitingSince).map { Inbox.waitingLabel($0) } ?? "")
                        .font(.system(size: 11.5))
                        .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary)
                }
                if !c.subject.isEmpty {
                    Text(c.subject).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                }
                Text(preview.isEmpty ? "Loading content…" : preview)
                    .font(.system(size: 12.5))
                    .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? AnyShapeStyle(Look.accent) : AnyShapeStyle(Color.clear)))
    }

    // MARK: Unterhaltung

    @ViewBuilder private var detail: some View {
        if let c = model.selected {
            VStack(alignment: .leading, spacing: 0) {
                header(c)
                    .padding(.horizontal, 24).padding(.top, 38).padding(.bottom, 14)
                Divider().opacity(0.6)
                transcript(c)
                composer(c)
                    .padding(.horizontal, 20).padding(.bottom, 18).padding(.top, 6)
            }
        } else {
            emptyState
        }
    }

    private func header(_ c: Conversation) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Avatar(name: c.name, size: 46, channel: c.channel, group: c.isGroup)
            VStack(alignment: .leading, spacing: 3) {
                Text(c.subject.isEmpty ? c.name : c.subject)
                    .font(.system(size: 19, weight: .bold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(c.name).fontWeight(.medium)
                    if c.channel == .mail, !c.handle.isEmpty { Text(c.handle).foregroundStyle(Look.faint) }
                    if c.channel != .mail { Text("· \(c.channel.label)") }
                    if !c.others.isEmpty {
                        Text("+\(c.others.count)").help(c.others.joined(separator: ", "))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Look.tint.opacity(0.08)))
                    }
                }
                .font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 10)
            if let t = model.tones[c.id] {
                Label(t.summary, systemImage: "waveform")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Look.violet.opacity(0.12)))
                    .foregroundStyle(Look.violetText)
                    .lineLimit(1)
                    .help("How you write to \(c.name), learned from \(t.sampleCount) of your messages")
            }
        }
    }

    private func transcript(_ c: Conversation) -> some View {
        let items = Array(c.messages.suffix(14).enumerated())
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: c.channel == .mail ? 12 : 6) {
                    ForEach(items, id: \.offset) { i, m in
                        Group {
                            if c.channel == .mail { MailCard(message: m) } else { Bubble(message: m, showSender: c.isGroup) }
                        }
                        .id(i)
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 16)
            }
            .onAppear { proxy.scrollTo(items.count - 1, anchor: .bottom) }
            .onChange(of: c.id) { _, _ in proxy.scrollTo(items.count - 1, anchor: .bottom) }
            .onChange(of: c.messages) { _, _ in proxy.scrollTo(items.count - 1, anchor: .bottom) }
        }
        .frame(maxHeight: .infinity)
    }

    private func composer(_ c: Conversation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            suggestions(c)
            if c.channel == .mail, !c.isFollowUp { notesField(c) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("To").foregroundStyle(Look.faint)
                    Text(c.name).fontWeight(.medium)
                    if !c.others.isEmpty { Text("and \(c.others.count) more").foregroundStyle(.secondary) }
                    if c.channel == .mail, !c.account.isEmpty {
                        Spacer()
                        Text("from \(c.account)").foregroundStyle(Look.faint)
                    }
                }
                .font(.system(size: 12))
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
                TextEditor(text: $model.draft)
                    .font(.system(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 80, maxHeight: c.channel == .mail ? 260 : 140)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                HStack(spacing: 10) {
                    if !model.notice.isEmpty {
                        Label(model.notice, systemImage: model.notice.hasPrefix("Sent") ? "checkmark.circle.fill" : "info.circle")
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button { model.markDone() } label: { Label("Done", systemImage: "checkmark") }
                        .buttonStyle(SoftButton(large: true))
                        .keyboardShortcut("d", modifiers: .command)
                        .help("Remove from the list without replying (⌘D). Comes back when something new arrives.")
                    if c.channel == .mail {
                        Button { model.saveDraft() } label: { Label("Save as Draft", systemImage: "tray.and.arrow.down") }
                            .buttonStyle(SoftButton(large: true))
                            .help("Puts this text into your drafts in Outlook or Apple Mail. Nothing is sent.")
                            .disabled(model.saving || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Button { model.send() } label: {
                        Label("Send", systemImage: "paperplane.fill").padding(.horizontal, 6)
                    }
                    .buttonStyle(AccentButton(large: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Send (⌘↩), can be undone for 5 seconds")
                    .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.pending != nil)
                }
                .padding(.horizontal, 12).padding(.bottom, 10).padding(.top, 4)
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Look.field))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Look.tint.opacity(0.1)))
            .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        }
    }

    /// Stichworte tippen, fertige Mail bekommen.
    private func notesField(_ c: Conversation) -> some View {
        let busy = model.loading.contains(InboxController.key(c))
        func go() { guard !busy, MailNotes.usable(notes) else { return }; model.write(notes); notes = "" }
        return HStack(spacing: 8) {
            Image(systemName: "text.badge.checkmark").font(.system(size: 13, weight: .medium)).foregroundStyle(Brand.gradient)
            TextField("Or just say it in keywords: yes, but only from 3 pm, ask for the slides", text: $notes)
                .textFieldStyle(.plain).font(.system(size: 13)).onSubmit(go)
            Button("Write it", action: go).buttonStyle(SoftButton()).disabled(busy || !MailNotes.usable(notes))
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.violet.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Look.violet.opacity(0.22)))
        .help("AttachBar turns your keywords into the finished mail, in your tone. You can also ask for changes: shorter, more formal.")
        .onChange(of: c.id) { _, _ in notes = "" }
    }

    private func suggestions(_ c: Conversation) -> some View {
        let key = InboxController.key(c)
        let list = model.suggestions[key]
        let busy = model.loading.contains(key)
        return VStack(alignment: .leading, spacing: 8) {
            if list != nil || busy {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Brand.gradient)
                    Text(c.isFollowUp ? "Friendly reminders" : "Suggested replies").font(.system(size: 12, weight: .semibold))
                    Text(busy ? "writing in your tone…" : "in your tone with \(c.name.split(separator: " ").first.map(String.init) ?? c.name)")
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    IconButton(symbol: "arrow.triangle.2.circlepath", help: "New suggestions") { model.generate(c, force: true) }
                        .disabled(busy)
                }
            }
            HStack(alignment: .top, spacing: 8) {
                if let list {
                    ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                        SuggestionCard(index: i, suggestion: s, selected: model.draft == s.text) { model.use(i) }
                            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    }
                } else if busy {
                    ForEach(0..<3, id: \.self) { i in ShimmerCard(delay: Double(i) * 0.15) }
                } else {
                    Button { model.generate(c, force: true) } label: {
                        Label("Suggest replies", systemImage: "sparkles")
                    }
                    .buttonStyle(SoftButton())
                    Spacer(minLength: 0)
                }
            }
            .animation(.snappy(duration: 0.25), value: list?.count ?? -1)
        }
    }

    @ViewBuilder private var pendingBar: some View {
        if let p = model.pending {
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                let left = max(0, Int(ceil(p.deadline.timeIntervalSince(ctx.date))))
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(Look.tint.opacity(0.15), lineWidth: 2.5)
                        Circle().trim(from: 0, to: CGFloat(left) / 5)
                            .stroke(Look.violet, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(left)").font(.system(size: 10, weight: .bold).monospacedDigit())
                    }
                    .frame(width: 22, height: 22)
                    Text(left > 0 ? "Sending: “\(p.text.prefix(50))…”" : "Sending…").lineLimit(1)
                    Button("Undo") { model.undo() }.keyboardShortcut(.cancelAction).buttonStyle(AccentButton())
                }
                .font(.system(size: 13))
                .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().stroke(Look.tint.opacity(0.08)))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                .padding(.bottom, 22)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            let blocked = model.access.contains { $0.value == .noPermission && ($0.key != .mail || GraphMail.accounts.isEmpty) }
            let chats = AppSettings.shared.chatsEnabled
            Image(systemName: blocked ? "lock.shield" : "checkmark.seal.fill")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(blocked ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(Brand.gradient))
            if blocked {
                Text("AttachBar needs Full Disk Access").font(.title3.bold())
                Text("This lets AttachBar read \(chats ? "Apple Mail, WhatsApp and Messages" : "Apple Mail") on this Mac. None of it leaves your Mac, except the one conversation you see suggestions for.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                .buttonStyle(AccentButton())
                Text("Add AttachBar there and turn it on, then reload here.").font(.caption).foregroundStyle(.secondary)
            } else if model.refreshing {
                ProgressView()
                Text(chats ? "Loading messages…" : "Loading mails…").foregroundStyle(.secondary)
            } else {
                Text("All caught up").font(.system(size: 22, weight: .bold, design: .rounded))
                Text(model.notice.isEmpty ? "New mails that need an answer appear here automatically." : model.notice)
                    .foregroundStyle(.secondary)
                Button { compose.start() } label: { Label("New Message", systemImage: "square.and.pencil") }
                    .buttonStyle(SoftButton(large: true)).padding(.top, 6)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Look.tint.opacity(hover ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// Runder Avatar mit Initialen und kleinem Kanal-Zeichen.
struct Avatar: View {
    let name: String
    var size: CGFloat = 36
    var channel: Channel?
    var group = false

    static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .mint, .cyan, .brown, .red]

    private var initials: String {
        let words = name.replacingOccurrences(of: ",", with: " ")
            .split(separator: " ").filter { $0.first?.isLetter == true }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    private var color: Color {
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Self.palette[h % Self.palette.count]
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(LinearGradient(colors: [color.opacity(0.95), color.opacity(0.65)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    if group {
                        Image(systemName: "person.3.fill").font(.system(size: size * 0.32)).foregroundStyle(.white)
                    } else {
                        Text(initials).font(.system(size: size * 0.38, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                    }
                }
                .frame(width: size, height: size)
            if let channel { ChannelBadge(channel: channel, size: max(14, size * 0.42)).offset(x: 3, y: 3) }
        }
    }
}

struct ChannelBadge: View {
    let channel: Channel
    var size: CGFloat = 28
    var body: some View {
        let (icon, color): (String, Color) = switch channel {
        case .whatsapp: ("phone.fill", .green)
        case .imessage: ("message.fill", .blue)
        case .mail: ("envelope.fill", .orange)
        }
        Image(systemName: icon)
            .font(.system(size: size * 0.5, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(color))
            .overlay(Circle().stroke(Look.base, lineWidth: size < 24 ? 2 : 0))
    }
}

/// Eine Mail im Verlauf: Absender, Datum, Text.
struct MailCard: View {
    let message: InboxMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Avatar(name: message.isFromMe ? (DemoData.isOn ? "Alex Berger" : NSFullUserName()) : message.sender, size: 26)
                Text(message.isFromMe ? "You" : message.sender).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(message.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if message.text.isEmpty {
                Text("Loading content…").font(.system(size: 13)).foregroundStyle(Look.faint).italic()
            } else {
                Text(message.text)
                    .font(.system(size: 13)).lineSpacing(2.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: 720, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(message.isFromMe ? Look.violet.opacity(0.1) : Look.tint.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Look.tint.opacity(0.06)))
        .frame(maxWidth: .infinity, alignment: message.isFromMe ? .trailing : .leading)
    }
}

struct Bubble: View {
    let message: InboxMessage
    let showSender: Bool

    var body: some View {
        HStack {
            if message.isFromMe { Spacer(minLength: 80) }
            VStack(alignment: message.isFromMe ? .trailing : .leading, spacing: 3) {
                if showSender, !message.isFromMe, !message.sender.isEmpty {
                    Text(message.sender).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                }
                if let path = message.imagePath { ChatThumbnail(path: path) }
                if message.imagePath == nil || !ChatImages.isPlaceholder(message.text) {
                    Text(message.text)
                        .font(.system(size: 13.5))
                        .textSelection(.enabled).lineLimit(40)
                        .foregroundStyle(message.isFromMe ? Color.white : Color.primary)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(message.isFromMe ? Look.violet : Look.tint.opacity(0.08)))
                }
                Text(message.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10.5)).foregroundStyle(Look.faint)
            }
            if !message.isFromMe { Spacer(minLength: 80) }
        }
    }
}

/// Bild aus dem Chat als kleines Vorschaubild; Klick öffnet es in Vorschau.
struct ChatThumbnail: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 12).fill(Look.tint.opacity(0.06)).frame(width: 160, height: 120)
            }
        }
        .frame(maxWidth: 220, maxHeight: 220)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        .help("Open image")
        .task(id: path) {
            let url = URL(fileURLWithPath: path)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            image = await Thumbnails.load(url, modified: modified, side: 220)
        }
    }
}

// MARK: - Neue Nachricht ("Schreib eine Mail an … wegen …")

@MainActor
final class ComposeModel: ObservableObject {
    @Published var open = false
    @Published var query = ""
    @Published private(set) var candidates: [RecipientMatch.Candidate] = []
    @Published var to: RecipientMatch.Candidate?
    @Published var topic = ""
    @Published var subject = ""
    @Published var text = ""
    @Published private(set) var busy = false
    @Published private(set) var notice = ""
    @Published private(set) var toneSummary = ""
    @Published private(set) var pending: Date?

    private var all: [RecipientMatch.Candidate] = []
    private var loadedAt = Date.distantPast
    private let assistant: AssistantController
    private weak var inbox: InboxController?
    private var cancelSend: (() -> Void)?

    init(assistant: AssistantController, inbox: InboxController) {
        self.assistant = assistant
        self.inbox = inbox
    }

    var matches: [RecipientMatch.Candidate] { RecipientMatch.rank(query, all, limit: 8) }

    func start() {
        open = true
        to = nil; query = ""; topic = ""; subject = ""; text = ""; notice = ""; toneSummary = ""
        if Date().timeIntervalSince(loadedAt) > 300 { Task { await loadCandidates() } }
    }

    /// Empfänger aus Mail-Kontakten (Microsoft), Adressbuch und Chats, jeweils mit Zusammenhang (Betreffe, Fakten).
    func loadCandidates() async {
        let people = await GraphMail.shared.recentPeople()
        let names = await Task.detached { ContactNames() }.value
        let conversations = inbox?.allConversations ?? []
        let memoryItems = assistant.longMemory.store.items
        let defaultAccount = GraphMail.accounts.first?.email ?? inbox?.mailPeople.first?.account ?? ""
        var out: [RecipientMatch.Candidate] = []
        var seen = Set<String>()

        func context(name: String, address: String) -> String {
            var parts: [String] = []
            for c in conversations where c.handle.lowercased() == address.lowercased() {
                parts.append(c.subject)
                parts += c.messages.suffix(4).map { String($0.text.prefix(200)) }
            }
            let last = name.split(separator: " ").last.map(String.init) ?? name
            if last.count >= 4 {
                parts += memoryItems.filter { $0.text.localizedCaseInsensitiveContains(last) }.suffix(6).map { String($0.text.prefix(200)) }
            }
            return parts.joined(separator: " · ")
        }
        for p in inbox?.mailPeople ?? [] where seen.insert("mail:" + p.email).inserted {
            out.append(.init(name: p.name, address: p.email, channel: .mail, account: p.account,
                             context: p.context + " · " + context(name: p.name, address: p.email)))
        }
        for p in people where seen.insert("mail:" + p.email).inserted {
            out.append(.init(name: p.name.isEmpty ? p.email : p.name, address: p.email, channel: .mail, account: p.account,
                             context: context(name: p.name, address: p.email)))
        }
        for c in conversations where !c.isGroup && !c.handle.isEmpty && c.channel != .mail {
            guard seen.insert(c.channel.rawValue + ":" + c.handle).inserted else { continue }
            out.append(.init(name: c.name, address: c.handle, channel: c.channel, context: context(name: c.name, address: c.handle)))
        }
        if !defaultAccount.isEmpty {
            for e in names.entries where e.isEmail && seen.insert("mail:" + e.value).inserted {
                out.append(.init(name: e.name, address: e.value, channel: .mail, account: defaultAccount,
                                 context: context(name: e.name, address: e.value)))
            }
        }
        for e in names.entries where !e.isEmail && AppSettings.shared.chatsEnabled {
            let digits = "+" + e.value.filter(\.isNumber).replacingOccurrences(of: "^00", with: "", options: .regularExpression)
            guard seen.insert("whatsapp:" + digits).inserted, digits.count >= 9 else { continue }
            out.append(.init(name: e.name, address: digits, channel: .whatsapp, context: ""))
        }
        all = out
        loadedAt = Date()
        objectWillChange.send()
    }

    func choose(_ c: RecipientMatch.Candidate) {
        to = c
        query = c.name
    }

    /// Entwurf schreiben (oder überarbeiten: "kürzer", "förmlicher" …).
    func draft(adjust: String = "") {
        guard let to, !topic.trimmingCharacters(in: .whitespaces).isEmpty || !adjust.isEmpty else {
            notice = to == nil ? "Choose a recipient first." : "What is it about?"
            return
        }
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else { notice = "No model set up."; return }
        busy = true
        notice = ""
        let agenda = assistant.calendar.agenda()
        let memory = assistant.longMemory.recall(for: topic + " " + to.name, app: to.channel.label).text
        let existing = inbox?.allConversations.first { $0.channel == to.channel && $0.handle.lowercased() == to.address.lowercased() }
        let topic = self.topic, previous = self.text
        Task {
            var history = existing?.ownHistory ?? []
            if to.channel == .mail, history.isEmpty {
                history = self.inbox?.allConversations.filter { $0.channel == .mail && $0.handle == to.address }.first?.ownHistory ?? []
            }
            if to.channel == .mail, history.isEmpty, GraphMail.accounts.contains(where: { $0.email == to.account }) {
                history = await GraphMail.shared.sentTo(to.address, account: to.account)
            }
            let tone = ToneProfile.build(from: history)
            self.toneSummary = history.isEmpty ? "never written before" : tone.summary
            let user = ComposePrompt.user(to: to.name, address: to.address, channel: to.channel, topic: topic, tone: tone,
                                          myName: NSFullUserName(), agenda: agenda, memory: memory,
                                          adjust: adjust, previous: previous)
            let raw = try? await llm.complete(system: ComposePrompt.system, user: user, schema: ComposePrompt.schema, maxTokens: 1500)
            self.busy = false
            guard let d = raw.flatMap(ComposePrompt.parse) else { self.notice = "No draft received, please try again."; return }
            if to.channel == .mail { self.subject = d.subject }
            self.text = d.text
        }
    }

    /// Senden mit 5 Sekunden zum Rückgängigmachen.
    func send() {
        guard let to, pending == nil else { return }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        if body.range(of: "\\[[^\\]]{2,30}\\]", options: .regularExpression) != nil {
            notice = "The text still contains a placeholder in square brackets."
            return
        }
        if to.channel == .mail, subject.trimmingCharacters(in: .whitespaces).isEmpty { notice = "Subject is missing."; return }
        pending = Date().addingTimeInterval(5)
        let subject = self.subject
        let existing = inbox?.allConversations.first { $0.channel == to.channel && $0.handle.lowercased() == to.address.lowercased() }
        let task = Task { () -> String? in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { return nil }
            switch to.channel {
            case .mail:
                do {
                    if GraphMail.accounts.contains(where: { $0.email == to.account }) {
                        try await GraphMail.shared.send(to: to.address, subject: subject, text: body, account: to.account)
                    } else {
                        try await MainActor.run { try AppleMail.send(to: to.address, subject: subject, text: body, from: to.account) }
                    }
                    return "Sent to \(to.name)."
                } catch { return "Not sent: \(error)" }
            case .whatsapp, .imessage:
                let conv = existing ?? Conversation(channel: to.channel, chatID: to.address, name: to.name, isGroup: false,
                                                    handle: to.address, messages: [])
                switch await MessageSender.send(body, to: conv) {
                case .sent: return "Sent to \(to.name)."
                case .pasteNeeded(let hint): return hint
                case .failed(let why): return "Not sent: \(why)"
                }
            }
        }
        cancelSend = { task.cancel() }
        Task {
            let result = await task.value
            self.pending = nil
            guard let result else { self.notice = "Not sent."; return }
            self.notice = result
            if result.hasPrefix("Sent") {
                self.text = ""; self.subject = ""; self.topic = ""
            }
        }
    }

    func undo() {
        cancelSend?()
        cancelSend = nil
    }
}

struct ComposeView: View {
    @ObservedObject var model: ComposeModel
    @FocusState private var focus: Field?
    enum Field { case to, topic, text }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("New Message").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Button("Close") { model.open = false }.keyboardShortcut(.cancelAction).buttonStyle(SoftButton())
            }
            // Empfänger
            VStack(alignment: .leading, spacing: 4) {
                Text("To").font(.caption).foregroundStyle(.secondary)
                HStack {
                    if let to = model.to { Avatar(name: to.name, size: 28, channel: to.channel) }
                    TextField("Name, address, or description (e.g. my thesis supervisor)", text: $model.query)
                        .textFieldStyle(.plain).modifier(FieldBox())
                        .focused($focus, equals: .to)
                        .onChange(of: model.query) { _, q in if model.to?.name != q { model.to = nil } }
                        .onSubmit { if let first = model.matches.first { model.choose(first); focus = .topic } }
                }
                if model.to == nil, !model.query.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.matches) { c in
                            Button {
                                model.choose(c)
                                focus = .topic
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Avatar(name: c.name, size: 30, channel: c.channel)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(c.name).font(.callout.weight(.medium))
                                        Text(c.address + (c.account.isEmpty ? "" : "  ·  from \(c.account)"))
                                            .font(.caption).foregroundStyle(.secondary)
                                        if !c.context.isEmpty {
                                            Text(c.context).font(.caption2).foregroundStyle(Look.faint).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        if model.matches.isEmpty { Text("No one found").font(.caption).foregroundStyle(.secondary).padding(6) }
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.tint.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Look.tint.opacity(0.08)))
                }
            }
            // Anliegen
            VStack(alignment: .leading, spacing: 4) {
                Text("What's it about?").font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("e.g. ask for a meeting next week to get feedback on the theory section", text: $model.topic)
                        .textFieldStyle(.plain).modifier(FieldBox())
                        .focused($focus, equals: .topic)
                        .onSubmit { model.draft() }
                    Button { model.draft() } label: { Label("Draft", systemImage: "sparkles") }
                        .buttonStyle(AccentButton(large: true))
                        .disabled(model.to == nil || model.busy)
                }
            }
            if model.busy {
                HStack { ProgressView().controlSize(.small); Text("Writing to \(model.to?.name ?? "") in your tone…").foregroundStyle(.secondary) }
            }
            if !model.text.isEmpty || model.to?.channel == .mail {
                if model.to?.channel == .mail {
                    TextField("Subject", text: $model.subject).textFieldStyle(.plain).modifier(FieldBox())
                }
                TextEditor(text: $model.text)
                    .font(.body)
                    .frame(minHeight: 160)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Look.field))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Look.tint.opacity(0.1)))
                    .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
                    .focused($focus, equals: .text)
                HStack(spacing: 6) {
                    ForEach([("Shorter", "Kürzer"), ("More Formal", "Förmlicher"), ("More Casual", "Lockerer"), ("In English", "Auf Englisch"), ("Suggest Times", "Termine vorschlagen")], id: \.0) { a in
                        Button(a.0) { model.draft(adjust: a.1) }.buttonStyle(SoftButton()).disabled(model.busy || model.text.isEmpty)
                    }
                    Spacer()
                    if !model.toneSummary.isEmpty {
                        Label(model.toneSummary, systemImage: "waveform").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                if !model.notice.isEmpty { Text(model.notice).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if let p = model.pending {
                    TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                        Text("Sending in \(max(0, Int(ceil(p.timeIntervalSince(ctx.date))))) s").foregroundStyle(.secondary)
                    }
                    Button("Undo") { model.undo() }
                } else {
                    Button { model.send() } label: { Label("Send", systemImage: "paperplane.fill").padding(.horizontal, 6) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(AccentButton(large: true))
                        .disabled(model.to == nil || model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 38).padding(.bottom, 18)
        .onAppear { focus = .to }
    }
}

/// Eingabefeld im Stil der Zentrale: weiche Fläche, runde Ecken.
struct FieldBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 13.5))
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Look.field))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Look.tint.opacity(0.12)))
    }
}


// MARK: - Look

enum Brand {
    static let gradient = Look.shine
}

/// One suggested reply: number, short label, first lines. Selected = what is in the editor.
struct SuggestionCard: View {
    let index: Int
    let suggestion: InboxPrompt.Suggestion
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("⌘\(index + 1)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.white.opacity(0.18) : Look.tint.opacity(0.08)))
                    Text(suggestion.label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 12)) }
                }
                .foregroundStyle(selected ? AnyShapeStyle(Brand.gradient) : AnyShapeStyle(Color.secondary))
                Text(suggestion.text.replacingOccurrences(of: "\n\n", with: "\n"))
                    .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(3).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Look.violet.opacity(0.10) : Look.tint.opacity(hover ? 0.07 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? AnyShapeStyle(Brand.gradient) : AnyShapeStyle(Look.tint.opacity(0.08)),
                              lineWidth: selected ? 1.5 : 1))
            .shadow(color: selected ? Look.violet.opacity(0.18) : .clear, radius: 8, y: 2)
            .scaleEffect(hover && !selected ? 1.01 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

/// Placeholder while suggestions are being written: soft moving shine.
struct ShimmerCard: View {
    let delay: Double
    @State private var phase: CGFloat = -1

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 3).frame(width: 70, height: 9)
            RoundedRectangle(cornerRadius: 3).frame(height: 8)
            RoundedRectangle(cornerRadius: 3).frame(height: 8)
            RoundedRectangle(cornerRadius: 3).frame(width: 90, height: 8)
        }
        .foregroundStyle(Look.tint.opacity(0.08))
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        .padding(10)
        .overlay(
            GeometryReader { g in
                LinearGradient(colors: [.clear, Color.white.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.6)
                    .offset(x: phase * g.size.width)
            }
            .mask(RoundedRectangle(cornerRadius: 12, style: .continuous))
        )
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.tint.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.tint.opacity(0.06)))
        .onAppear {
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false).delay(delay)) { phase = 1.4 }
        }
    }
}
