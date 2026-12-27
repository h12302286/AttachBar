import AppKit
import SwiftUI
import AttachBarCore
import CryptoKit

/// Schreibassistent: vervollständigt Wörter und Sätze in jeder App, wie Autovervollständigung am Handy.
///
/// Ablauf: Nach einer kurzen Tipppause (~0,3 s) geht der Text bis zum Cursor an das Sprachmodell; die
/// Fortsetzung erscheint grau direkt hinter dem Cursor. ⇥ übernimmt alles, ⌥→ nur das nächste Wort, esc
/// blendet aus. Tippt man genau das Vorgeschlagene, schrumpft der Vorschlag mit. Weitertippen bricht ab.
///
/// Kontext: Kalender und Kontakte (lokal, sofort) fließen als Fakten ein; Dateien und Mails optional.
/// Datenschutz: Text lebt nur im Speicher. An das Modell gehen die letzten ~1200 Zeichen vor dem Cursor und
/// wenige Kontextzeilen. Passwortfelder und ausgeschlossene Apps werden nie gelesen.
@MainActor
final class AssistantController {
    let settings = AppSettings.shared
    private let focus = FocusMonitor()
    let calendar = CalendarSource()
    let contacts = ContactsSource()
    /// Wer hat welche Adresse (Kontakte, Mail-Verlauf); für "Name: " -> Adresse.
    lazy var addresses = AddressBookSource(contacts: contacts)
    private let ghost = GhostController()
    private let keys = KeyInterceptor()
    let state = AssistantState()
    /// Kurzzeitgedächtnis (zuletzt gesehene Fenster, eigene gesendete Nachrichten), nur im Speicher.
    let activity = ActivityWatcher()
    /// Langzeitgedächtnis (lokal, verschlüsselt) und welche Einträge in welche Anfrage flossen (für das Lernen).
    let longMemory = MemoryController()
    let questionUI = QuestionCardController()
    private var questionChecked = ""
    /// Warum der letzte Frage-Check nichts lieferte (nur für --question-debug, ohne Inhalte).
    var questionDebug = ""
    private var questionTask: Task<Void, Never>?
    /// Chats und Mails der Nachrichten-Zentrale (für den Frage-Check).
    var inboxConversations: (() -> [Conversation])?
    private var recallIDs: [String: [UUID]] = [:]
    /// Letzter Feldinhalt, um abgeschickte Nachrichten zu erkennen (Feld gefüllt, dann leer).
    private var lastField: (pid: pid_t, window: String, app: String, text: String)?
    /// Antwort-Vorschläge bei leerem Chatfeld: Chat (pid|Fenster), letzte Prüfung, Ergebnis je letzter Nachricht.
    private var replyKey = ""
    private var replyLastCheck = Date.distantPast
    private var replyBusy = false
    private var replies: [String: (signature: String, reply: String)] = [:]
    private var replyDismissed: Set<String> = []
    /// Nachrichten, für die keine Antworten kamen: Karte nicht immer wieder öffnen.
    private var replyFailed: [String: Date] = [:]
    /// Fehlertext für die Statuszeile, wenn das Erzeugen fehlschlug.
    var chatError: (() -> String?)?
    /// Ist das Erzeugen für diesen Chat wirklich fehlgeschlagen (nicht nur noch nicht fertig)?
    var chatFailed: ((String) -> Bool)?
    /// Mit esc geschlossene Antworten im offenen Chat (Fenster-Schlüssel, Nachricht): ⇥ im leeren Feld holt sie zurück.
    private var reopen: (key: String, signature: String, unblock: [String])?
    /// Chats, in denen die Antworten mit esc geschlossen wurden: dort öffnet sich 20 Minuten lang nichts von selbst,
    /// auch nicht bei neuen Nachrichten oder wenn man den Chat verlässt und wieder öffnet. ⇥ im leeren Feld holt die
    /// Antworten sofort zurück. Gemerkt werden Chat-Schlüssel, Chatname und Fenster (als Prüfsumme) mit Zeitpunkt,
    /// damit die Sperre auch hält, wenn der Chat einmal anders erkannt wird, und über Neustarts hinweg.
    private var dismissedChats = DismissedChats()
    /// Nach ⇥: die nächste Antwortkarte in diesem Fenster trotz Sperre zeigen (Fenster-Schlüssel, gültig bis).
    private var forceReply: (key: String, until: Date)?
    private var optionsChat = ""
    /// Mail: Auswahl gilt, solange vor dem Cursor genau dieser Text steht (die Anrede).
    private var optionsMailBase: String?
    private var mailOptions: [String: [InboxPrompt.Suggestion]] = [:]
    private var optionsName = ""
    private var shownReplySignature: String?
    /// Drei Antworten zur Auswahl (WhatsApp, Nachrichten), aus der Nachrichten-Zentrale im Ton mit dieser Person.
    var chatPeek: ((_ screen: String, _ window: String) async -> (name: String, key: String, items: [InboxPrompt.Suggestion]?, skip: Bool)?)?
    var chatWait: ((_ key: String) async -> [InboxPrompt.Suggestion]?)?
    private let optionsUI = ReplyOptionsController()
    private let glow = GlowOverlay()
    private var options: (items: [InboxPrompt.Suggestion], selected: Int, ctx: AnyFieldContext, signature: String)?
    private var optionCache: [String: (signature: String, name: String, chat: String, items: [InboxPrompt.Suggestion])] = [:]
    private var optionsCheck = Date.distantPast
    private static let normalKeys: Set<KeyInterceptor.Key> = [.confirm, .cancel, .wordRight]

    /// Vorbereitete Antwort aus der Nachrichten-Zentrale für die Mail, auf die gerade geantwortet wird
    /// (gleiche Mail, im eigenen Ton mit dieser Person). nil: nicht gefunden, dann schreibt der Assistent selbst.
    var mailStyle: ((_ text: String) -> [String])?
    var preparedReply: ((_ before: String, _ after: String) async -> [InboxPrompt.Suggestion]?)?

    /// true, solange ein anderes AttachBar-Fenster offen ist (dann hält sich der Assistent zurück).
    var isBlocked: () -> Bool = { false }

    private var lastText = ""
    private var lastChange = Date()
    private var lastRequested = ""
    private var shown: (base: String, completion: String, ctx: AnyFieldContext)?
    /// Link-Vorschlag ersetzt das ganze Feld (Getipptes war eine falsche Adresse).
    private var shownReplace = false
    private var lastLinkKey = ""
    /// Was zuletzt im Link-Feld stand: wird gemerkt, sobald das Link-Fenster zu ist.
    private var pendingLink: (display: String, url: String, account: String?)?
    private var lastWasLinkField = false
    private var inflight: Task<Void, Never>?
    private var cache: [String: String] = [:]
    private var fatalError: String?
    /// Datei- und Mailtreffer je Suchbegriffen. Die Suche läuft im Hintergrund weiter, wenn sie länger als
    /// das Zeitbudget braucht; bei der nächsten Tipppause liegt das Ergebnis dann schon bereit.
    private let docCache = DocCache()

    /// Pause nach dem letzten Tastendruck, bevor gefragt wird.
    private let pause: TimeInterval = 0.3

    var isShowing: Bool { shown != nil && ghost.isVisible }

    init() {
        keys.allowed = Self.normalKeys
        keys.handler = { [weak self] key in self?.handle(key) }
        // Maus auf der Karte: Klick wählt aus, Doppelklick setzt ein
        optionsUI.model.onSelect = { [weak self] i in
            guard let self, let o = self.options, o.items.indices.contains(i) else { return }
            self.options?.selected = i
            self.optionsUI.select(i)
        }
        optionsUI.isLocked = { [weak self] in self?.keyIsLocked ?? false }
        optionsUI.model.onPick = { [weak self] i in
            guard let self, let o = self.options, o.items.indices.contains(i) else { return }
            self.options?.selected = i
            self.insertOption()
        }
    }

    // MARK: Rechte und Anbieter

    func requestAccessIfNeeded() {
        Task {
            if settings.assistantUseCalendar && calendar.needsRequest { _ = await calendar.requestAccess() }
            if settings.assistantUseContacts && contacts.needsRequest { _ = await contacts.requestAccess() }
            if settings.assistantUseReminders && calendar.remindersNeedRequest { _ = await calendar.requestReminders() }
            state.refreshAccess(calendar: calendar, contacts: contacts)
            addresses.refreshIfNeeded()
        }
    }

    /// Ein eigenes Modell ist eingestellt, aber sein Schlüssel liegt im gesperrten Schlüsselbund.
    var keyIsLocked: Bool { ["gemini", "vertex", "claude"].contains(settings.assistantProvider) && Keychain.isLocked }

    func resetProvider() {
        fatalError = nil
        cache.removeAll()
        // Auch fertige Antworten: Sie sind vielleicht noch vom vorigen Modell
        mailOptions.removeAll()
        optionCache.removeAll()
        replies.removeAll()
        draftKey = ""
        lastRequested = ""
        state.status = makeLLM() == nil ? "No API key" : "Ready"
        prepareOnDevice()
    }

    // MARK: Polling (alle ~100 ms)

    func poll() {
        guard settings.assistantEnabled, !settings.isPaused, Permissions.isTrusted, !isBlocked() else { hide(); return }
        guard let ctx = focus.readAny(excluded: settings.assistantExcludedSet) else {
            commitLink()
            hide()
            lastText = ""
            return
        }
        let text = ctx.textBeforeCaret
        noteSent(ctx)
        trackQuestionCard(ctx, text: text)
        if let r = reopen, r.key != "\(ctx.pid)|\(ctx.windowTitle)" || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clearReopen()
        }

        if let o = options {
            if optionsMailBase != nil, ctx.pid == o.ctx.pid, text == optionsMailBase {
                optionsUI.layout(field: ctx.fieldFrame, caret: ctx.caretRect)
                return
            }
            if optionsMailBase == nil, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ctx.pid == o.ctx.pid {
                optionsUI.layout(field: ctx.fieldFrame, caret: ctx.caretRect)
                checkOptionsStillCurrent(o)
                return
            }
            hide()
        }

        if let s = shown {
            if text == s.base {
                ghost.reposition(anchor(ctx, label: ghost.label))
                return
            }
            // Genau das Vorgeschlagene getippt: Vorschlag schrumpft mit
            if text.hasPrefix(s.base) {
                let typed = String(text.dropFirst(s.base.count))
                if !typed.isEmpty, s.completion.hasPrefix(typed), s.completion.count > typed.count {
                    let rest = String(s.completion.dropFirst(typed.count))
                    shown = (text, rest, ctx)
                    ghost.show(rest, anchor: anchor(ctx))
                    lastText = text
                    lastRequested = text
                    return
                }
            }
            hide()
        }

        if text != lastText {
            lastText = text
            lastChange = Date()
            inflight?.cancel()
            // Schon beim Tippen laden, damit der erste Vorschlag nicht 2 bis 3 s auf das Modell wartet
            if usesOnDevice { AppleIntelligence.warm() }
            return
        }
        if linkField(ctx) { return }
        maybeCheckQuestion(ctx, text: text)
        // Eine Frage in einem Chat: Die Antwort kommt in der Karte, nicht als grauer Text hinter der Frage
        if settings.chatsEnabled, settings.questionCheck, isChat(ctx), QuestionCheck.question(in: text) != nil {
            if shown != nil, options == nil { hide() }
            return
        }
        if isMail(ctx), MailPrompt.isReplyStart(before: text, after: ctx.textAfterCaret) {
            maybeDraft(ctx)
            return
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            armTabIfDismissed(ctx)
            maybeReply(ctx)
            return
        }
        guard Date().timeIntervalSince(lastChange) >= pause, text != lastRequested,
              ctx.caretAtEnd || ctx.lineEndsAtCaret, worthCompleting(text),
              // Titel, Betreff, Ort, Suche und andere einzeilige Felder: keine Vorschläge (Chats ausgenommen)
              !CompletionField.skip(role: ctx.fieldRole, label: ctx.fieldLabel, isChat: isChat(ctx)),
              // Terminals, code and code editors (outside plain prose): stay quiet
              !CodeContext.shouldSkip(text: text, bundleID: ctx.bundleID, app: ctx.appName) else { return }
        lastRequested = text
        request(ctx)
    }

    /// Link-Feld ("Insert Link", "Web address (URL)"): sofort die passende eigene oder gemerkte Adresse vorschlagen,
    /// ohne Modell. true, wenn es ein Link-Feld ist (dann keine normale Vervollständigung).
    private func linkField(_ ctx: AnyFieldContext) -> Bool {
        let key = "\(ctx.pid)|\(ctx.windowTitle)|\(ctx.fieldLabel)|\(ctx.textBeforeCaret)"
        if key == lastLinkKey { return lastWasLinkField }
        lastLinkKey = key
        let own = OwnLinks.all
        let accounts = Array(Set(own.map(\.account).filter { !$0.isEmpty })).sorted()
        guard let info = LinkFieldReader.read(ctx, accounts: accounts) else { lastWasLinkField = false; commitLink(); return false }
        lastWasLinkField = true
        let typed = ctx.textBeforeCaret + ctx.textAfterCaret
        pendingLink = (info.display, typed, info.account)
        // Alle gemerkten Links (nicht nur die neuesten), zuletzt gesehene zuerst
        let remembered = longMemory.store.items.filter { $0.kind == .link && !$0.url.isEmpty }
            .sorted { $0.lastSeen > $1.lastSeen }
            .map { LinkSuggest.Candidate(url: $0.url, title: $0.text, last: $0.lastSeen) }
        guard ctx.caretAtEnd || typed.isEmpty,
              let s = LinkSuggest.suggest(display: info.display, typed: typed, account: info.account,
                                          candidates: own + UsedLinks.all + remembered) else {
            state.status = "Link field: no matching link (\(info.display.isEmpty ? "no display text" : info.display))"
            return true
        }
        state.status = "Link field: \(s.url)"
        show(s.text, ctx: ctx, label: s.label)
        shownReplace = s.replaceAll
        return true
    }

    /// Link-Fenster ist zu: die zuletzt eingetragene Adresse mit ihrem Anzeigetext merken.
    private func commitLink() {
        guard let p = pendingLink else { return }
        pendingLink = nil
        UsedLinks.recordDialog(display: p.display, url: p.url, account: p.account)
    }

    /// Feld war gefüllt und ist im selben Fenster plötzlich leer: Nachricht wurde abgeschickt.
    private func noteSent(_ ctx: AnyFieldContext) {
        let now = ctx.textBeforeCaret.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = lastField, last.pid == ctx.pid, last.window == ctx.windowTitle,
           now.isEmpty, last.text.count >= 6 {
            activity.recordWrote(app: last.app, title: last.window, text: last.text)
        }
        lastField = (ctx.pid, ctx.windowTitle, ctx.appName, now)
    }

    // MARK: Frage-Check (eine echte Frage im Chat: steht die Antwort schon auf dem Mac?)

    private func trackQuestionCard(_ ctx: AnyFieldContext, text: String) {
        guard questionUI.isVisible, let q = questionUI.question else { return }
        if ctx.pid != questionUI.pid { questionTask?.cancel(); questionUI.hide(); return }
        guard !text.contains(q) else { return }
        // Frage gelöscht oder abgeschickt: Suche abbrechen. Eine gefundene Antwort bleibt im leeren Feld stehen
        // (zum Kopieren), verschwindet aber, sobald man etwas anderes tippt.
        questionTask?.cancel()
        if !questionUI.hasAnswer || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { questionUI.hide() }
    }

    private func maybeCheckQuestion(_ ctx: AnyFieldContext, text: String) {
        guard settings.chatsEnabled, settings.questionCheck, isChat(ctx), fatalError == nil, Date().timeIntervalSince(lastChange) >= 0.9,
              let q = QuestionCheck.question(in: text),
              q.trimmingCharacters(in: CharacterSet(charactersIn: "? ")) != questionChecked.trimmingCharacters(in: CharacterSet(charactersIn: "? ")),
              let llm = makeSmartLLM() ?? makeLLM() else { return }
        questionChecked = q
        let useFiles = settings.assistantUseFiles || settings.assistantUseMail
        var steps: [QuestionCardModel.Step] = []
        if settings.assistantUseCalendar, QuestionSearch.asksWhen(q) {
            steps.append(.init(id: "calendar", label: "Calendar", symbol: "calendar"))
        }
        steps += [
            .init(id: "chats", label: "Chats and mails", symbol: "bubble.left.and.bubble.right"),
            .init(id: "links", label: "Saved links and memory", symbol: "link"),
        ]
        if useFiles { steps.append(.init(id: "files", label: "Files", symbol: "doc.text.magnifyingglass")) }
        steps.append(.init(id: "think", label: "Does it answer the question?", symbol: "sparkles"))
        questionUI.showSearching(question: q, steps: steps, pid: ctx.pid, field: ctx.fieldFrame, caret: ctx.caretRect)
        questionTask?.cancel()
        questionTask = Task { [weak self] in
            guard let self else { return }
            let screen = await Task.detached(priority: .userInitiated) { ScreenContext.read(pid: ctx.pid, limit: 1500, markOwn: true) }.value
            let answer = await self.answerQuestion(q, screen: String(screen.suffix(600)), app: ctx.appName, llm: llm) { [weak self] id, n in
                self?.questionUI.step(id, found: n)
            }
            guard !Task.isCancelled, self.questionUI.question == q else { return }
            if let answer {
                self.questionUI.showAnswer(answer, field: ctx.fieldFrame, caret: ctx.caretRect)
            } else {
                self.questionUI.showNothing(field: ctx.fieldFrame, caret: ctx.caretRect)
            }
        }
    }

    /// Sucht in Chats, Mails, gemerkten Links, Gedächtnis und Dateien und lässt das Modell prüfen, ob eine Stelle
    /// die Frage wirklich beantwortet. `progress(step, gefunden)` meldet jeden fertigen Schritt.
    func answerQuestion(_ q: String, screen: String, app: String, llm: AssistantLLM,
                        progress: @escaping (String, Int) -> Void) async -> QuestionCardModel.Answer? {
        let rules = settings.rules
        let files = settings.assistantUseFiles, mail = settings.assistantUseMail
        var (terms, wantsLink) = QuestionSearch.terms(q, rules: rules)
        // "Kannst du mir den Link schicken?": worum es geht, steht im Chat davor
        if terms.isEmpty { terms = Array(AssistantText.terms(String(screen.suffix(300)), rules: rules, max: 4)) }

        // Dateien dauern am längsten: gleich parallel starten
        let exclude = rules.spotlight.excludePathContains
        let docTask: Task<[AssistantSnippet], Never>? = (files || mail) && !terms.isEmpty
            ? Task.detached(priority: .userInitiated) { [terms] in
                DocumentSource.search(terms: terms, files: files, mail: mail, exclude: exclude, deadline: 1.5) }
            : nil

        // Kalender: "Wann ist unser nächstes Roadmap-Meeting?"
        var events: [AssistantSnippet] = []
        if settings.assistantUseCalendar, QuestionSearch.asksWhen(q) {
            let calendar = self.calendar
            let now = Date()
            let all = await Task.detached(priority: .userInitiated) {
                calendar.meetings(from: now.addingTimeInterval(-21 * 86400), to: now.addingTimeInterval(60 * 86400))
            }.value
            events = QuestionSearch.events(all, terms: terms, now: now)
            progress("calendar", events.count)
        }

        let convs = inboxConversations?() ?? []
        let chats = await Task.detached(priority: .userInitiated) { [terms] in
            QuestionSearch.messages(convs, terms: terms, wantsLink: wantsLink)
        }.value
        progress("chats", chats.count)

        let remembered = longMemory.store.items.filter { $0.kind == .link && !$0.url.isEmpty }
            .map { LinkSuggest.Candidate(url: $0.url, title: $0.text, last: $0.lastSeen) }
        let links = QuestionSearch.links(OwnLinks.all + UsedLinks.all + remembered, terms: terms)
        let recall = longMemory.recall(for: q + " " + terms.joined(separator: " "), app: app)
        progress("links", links.count + recall.ids.count)

        var docs: [AssistantSnippet] = []
        if let docTask {
            docs = await docTask.value
            progress("files", docs.count)
        }

        let snippets = events + chats + links + docs
        guard !snippets.isEmpty || !recall.text.isEmpty, !Task.isCancelled else { progress("think", 0); return nil }
        let user = QuestionPrompt.user(question: q, chat: "", snippets: snippets, memory: recall.text, screen: screen)
        guard let raw = try? await llm.complete(system: QuestionPrompt.system, user: user, schema: QuestionPrompt.schema, maxTokens: 300)
        else { questionDebug = "model failed"; progress("think", 0); return nil }
        guard let a = QuestionPrompt.parse(raw) else { questionDebug = "model: not answerable (\(raw.count) chars)"; progress("think", 0); return nil }
        let evidence = snippets.map { $0.title + " " + $0.text }.joined(separator: "\n") + "\n" + recall.text
        guard QuestionPrompt.isGrounded(a.answer, evidence: evidence) else { questionDebug = "link not grounded"; progress("think", 0); return nil }
        progress("think", 1)
        let snip = a.sourceID.flatMap { id in snippets.first { $0.id == id } }
        let open = QuestionPrompt.link(in: a.answer) ?? snip?.fileURL ?? snip.flatMap { QuestionPrompt.link(in: $0.text) }
        let source = snip.map { "\($0.kindDisplayName) · \($0.title)" } ?? (a.sourceID == "mem" ? "Memory" : "")
        return .init(text: a.answer, note: a.note, source: source, open: open)
    }

    // MARK: Antwort-Vorschläge (Feld leer, letzte Nachricht kam von jemand anderem)

    private func isChat(_ ctx: AnyFieldContext) -> Bool {
        if ReplyPrompt.chatApps.contains(ctx.bundleID) { return true }
        return FocusMonitor.browserBundleIDs.contains(ctx.bundleID)
            && ReplyPrompt.chatTitles.contains { ctx.windowTitle.contains($0) }
    }

    private func maybeReply(_ ctx: AnyFieldContext) {
        guard settings.chatsEnabled, settings.assistantReplies, settings.assistantUseScreen, !replyBusy, isChat(ctx),
              Date().timeIntervalSince(lastChange) >= 0.4 else { return }
        let key = "\(ctx.pid)|\(ctx.windowTitle)"
        // Alle 3 s neu schauen, ob eine neue Nachricht kam (Bildschirm lesen ist billig, das Modell fragt nur bei Neuem)
        if key == replyKey, Date().timeIntervalSince(replyLastCheck) < 1 { return }
        replyKey = key
        replyLastCheck = Date()
        guard let llm = makeSmartLLM() ?? makeLLM(), fatalError == nil else { return }
        replyBusy = true
        let useCal = settings.assistantUseCalendar
        let calendar = self.calendar
        let memory = activity.isOn ? activity.memory : RecentActivity()
        Task {
            defer { replyBusy = false }
            let screen = await Task.detached(priority: .userInitiated) { ScreenContext.read(pid: ctx.pid, limit: 3000, markOwn: true) }.value
            guard let last = ReplyPrompt.lastMessage(in: screen) else { return }
            let signature: String
            switch last {
            case .own:
                if reopen?.key == key { clearReopen() }      // eigene Nachricht zuletzt: ⇥ bleibt normales Tab
                if forceReply?.key == key { forceReply = nil }
                return
            case .incoming(let m), .unknown(let m): signature = m
            }
            let forced = forceReply.map { $0.key == key && $0.until > Date() } ?? false
            if forced { replyDismissed.remove(signature) }
            guard !replyDismissed.contains(signature) else {
                armReopen(key: key, signature: signature, unblock: Self.dismissKeys(chat: optionCache[key]?.chat, name: optionCache[key]?.name, ctx: ctx))
                return
            }
            if let t = replyFailed[signature], Date().timeIntervalSince(t) < 120 { return }
            if let prev = optionCache[key], prev.signature == signature {
                showOptions(prev.items, name: prev.name, signature: signature, chat: prev.chat, ctx: ctx)
                return
            }
            if let prev = replies[key], prev.signature == signature {
                if !prev.reply.isEmpty { showReply(prev.reply, signature: signature, ctx: ctx) }
                return
            }
            let started = Date()
            state.status = "Reply with \(llm.name)…"
            // Chat aus WhatsApp/iMessage bekannt: drei Antworten mit ganzem Verlauf und Ton-Profil für diese Person
            if let chatPeek, let found = await chatPeek(screen, ctx.windowTitle) {
                if found.skip {
                    state.status = "No reply: nothing in this group is addressed to you"
                    return
                }
                var items = found.items
                var waited = false
                if items == nil {
                    // Noch nicht fertig: Karte sofort zeigen, Antworten kommen gleich hinein
                    showOptions([], name: found.name, signature: signature, chat: found.key, ctx: ctx)
                    items = await chatWait?(found.key)
                    waited = true
                }
                guard let items, !items.isEmpty else {
                    if options?.signature == signature, options?.items.isEmpty == true { hide() }
                    if chatFailed?(found.key) ?? true {
                        replyFailed[signature] = Date()
                        if replyFailed.count > 100 { replyFailed.removeAll() }
                        state.status = "No replies: " + (chatError?() ?? "the model returned nothing")
                    }
                    return
                }
                optionCache[key] = (signature, found.name, found.key, items)
                if optionCache.count > 50 { optionCache.removeAll() }
                state.status = "\(items.count) replies in \(Self.ms(started)) (your tone with \(found.name))"
                if let o = options, o.signature == signature {
                    options?.items = items
                    optionsUI.fill(items, field: o.ctx.fieldFrame, caret: o.ctx.caretRect)
                } else if !waited {
                    showOptions(items, name: found.name, signature: signature, chat: found.key, ctx: ctx)
                } else if options == nil, !replyDismissed.contains(signature), await lastMessage(pid: ctx.pid) == signature {
                    // Karte inzwischen zu: nur zeigen, wenn genau diese Nachricht noch die letzte auf dem Bildschirm ist
                    showOptions(items, name: found.name, signature: signature, chat: found.key, ctx: ctx)
                }
                return
            }
            // Gruppe: die letzte Nachricht erwähnt jemand anderen. Auch ohne Datenbank nichts vorschlagen.
            let myNames = NSFullUserName().split(separator: " ").map(String.init)
            if ReplyPrompt.isForOther(signature, screen: screen, myNames: myNames) {
                state.status = "No reply: the last message is for someone else"
                return
            }
            var days = DateMentions.days(in: signature)
            let wants = AssistantText.wantsCalendar(text: signature, screen: screen) || !days.isEmpty
            if days.isEmpty, wants, Agenda.isOffer(signature) { days = DateMentions.workdays(from: Date(), count: 5) }
            let (agenda, events): (String, [AgendaEvent]) = useCal && wants
                ? await Task.detached(priority: .userInitiated) {
                    ([calendar.agenda(), calendar.availability(days: days, question: signature)].filter { !$0.isEmpty }.joined(separator: "\n"),
                     calendar.agendaEvents())
                }.value : ("", [])
            let recent = memory.promptText(for: signature, app: ctx.appName, window: ctx.windowTitle)
            let recall = longMemory.recall(for: signature, app: ctx.appName)
            recallIDs[""] = recall.ids
            let user = ReplyPrompt.user(app: ctx.appName, window: ctx.windowTitle, screen: screen, last: signature,
                                        agenda: agenda, recent: recent, memory: recall.text, context: [], small: llm.isSmall)
            do {
                let raw = try await llm.complete(system: ReplyPrompt.system, user: user,
                                                 schema: LLMSchemas.completion, maxTokens: 200)
                var reply = ReplyPrompt.parse(raw) ?? ""
                if !reply.isEmpty, !ReplyPrompt.isGrounded(reply, known: screen + " " + agenda + " " + recent + " " + recall.text, freeTimes: agenda.contains("Verfügbarkeit")) { reply = "" }
                if !reply.isEmpty, Agenda.conflicts(reply, context: signature, events: events) { reply = "" }
                replies[key] = (signature, reply)
                if replies.count > 50 { replies.removeAll() }
                state.status = reply.isEmpty ? "No reply needed (\(Self.ms(started)))" : "Reply in \(Self.ms(started))"
                if !reply.isEmpty { showReply(reply, signature: signature, ctx: ctx) }
            } catch {
                if (error as? LLMError)?.isFatal == true { fatalError = error.localizedDescription }
                state.status = "Error: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Mail-Entwürfe (Cursor nach der Anrede, darunter die zitierte Mail)

    private var draftKey = ""
    private var drafts: [String: String] = [:]

    private func isMail(_ ctx: AnyFieldContext) -> Bool {
        if MailPrompt.mailApps.contains(ctx.bundleID) { return true }
        return FocusMonitor.browserBundleIDs.contains(ctx.bundleID) && MailPrompt.webTitles.contains { ctx.windowTitle.contains($0) }
    }

    private func maybeDraft(_ ctx: AnyFieldContext) {
        guard settings.assistantReplies, Date().timeIntervalSince(lastChange) >= 0.6, fatalError == nil else { return }
        let before = ctx.textBeforeCaret
        let original = MailPrompt.original(ctx.textAfterCaret)
        let key = "\(ctx.pid)|\(before)|\(original.prefix(300))"
        guard key != draftKey else { return }
        draftKey = key
        let name = Self.mailSender(ctx.textAfterCaret)
        if let cached = mailOptions[key] {
            if !cached.isEmpty { showMailOptions(cached, name: name, base: before, key: key, ctx: ctx) }
            return
        }
        guard let llm = makeSmartLLM() ?? makeLLM() else { return }
        let useCal = settings.assistantUseCalendar
        let calendar = self.calendar
        let memory = activity.isOn ? activity.memory : RecentActivity()
        let started = Date()
        state.status = "Writing replies with \(llm.name)…"
        inflight?.cancel()
        let prepared = preparedReply
        let ownMails = mailStyle?(original) ?? []
        let after = ctx.textAfterCaret
        // Auswahl gleich zeigen (lädt), Antworten kommen hinein
        showMailOptions([], name: name, base: before, key: key, ctx: ctx)
        inflight = Task {
            // Schon vorbereitet (oder gleich fertig) für genau diese Mail: im Ton mit dieser Person
            if let prepared, let raw = await prepared(before, after), !raw.isEmpty, !Task.isCancelled {
                let items = raw.map { InboxPrompt.Suggestion(label: $0.label, text: MailPrompt.fixSignOff($0.text, before: before)) }
                mailOptions[key] = items
                state.status = "\(items.count) replies in \(Self.ms(started)) (prepared in your tone)"
                fillMailOptions(items, key: key, name: name, base: before, ctx: ctx)
                return
            }
            guard !Task.isCancelled else { return }
            let days = DateMentions.days(in: String(original.prefix(2500)))
            let timeWords = ["time", "when", "available", "meet", "call", "coffee", "zeit", "wann", "termin", "treffen", "telefon",
                             "passt es", "sprechen", "interview", "gespräch"]
            let lower = original.lowercased()
            let asksTime = timeWords.contains { lower.contains($0) }
            let useDays = days.isEmpty && asksTime ? DateMentions.workdays(from: Date(), count: 5) : days
            let (avail, agenda, events): (String, String, [AgendaEvent]) = useCal
                ? await Task.detached(priority: .userInitiated) {
                    (calendar.availability(days: useDays, question: String(original.prefix(1500))),
                     days.isEmpty && asksTime ? calendar.agenda() : "", calendar.agendaEvents())
                }.value : ("", "", [])
            let recent = memory.promptText(for: String(original.prefix(400)), app: ctx.appName, window: ctx.windowTitle)
            let recall = longMemory.recall(for: String(original.prefix(400)), app: ctx.appName)
            recallIDs[before] = recall.ids
            let user = MailPrompt.user(app: ctx.appName, window: ctx.windowTitle, before: before,
                                       original: llm.isSmall ? original : MailThread.labeled(after) ?? original,
                                       availability: avail, agenda: agenda, recent: recent, memory: recall.text, name: NSFullUserName(),
                                       small: llm.isSmall, options: true, ownMails: ownMails)
            do {
                let raw = try await llm.complete(system: MailPrompt.optionsSystem, user: user, schema: InboxPrompt.schema, maxTokens: 1800)
                guard !Task.isCancelled else { return }
                let year = String(Calendar.current.component(.year, from: Date()))
                let known = [original, avail, agenda, recent, recall.text, before, year].joined(separator: " ")
                let items = MailPrompt.parseOptions(raw, before: before).filter { o in
                    ReplyPrompt.isGrounded(o.text, known: known, freeTimes: !avail.isEmpty || !agenda.isEmpty)
                        && !Agenda.conflicts(o.text, context: original, events: events)
                }
                mailOptions[key] = items
                if mailOptions.count > 30 { mailOptions.removeAll() }
                guard !items.isEmpty else {
                    state.status = "No usable replies (made-up details or booked times were removed)"
                    if optionsMailBase == before { hide() }
                    return
                }
                state.status = "\(items.count) replies in \(Self.ms(started))" + (avail.isEmpty ? "" : " (free times from your calendar)")
                fillMailOptions(items, key: key, name: name, base: before, ctx: ctx)
            } catch {
                if optionsMailBase == before { hide() }
                if (error as? URLError)?.code == .cancelled || Task.isCancelled { return }
                if (error as? LLMError)?.isFatal == true { fatalError = error.localizedDescription }
                state.status = "Error: \(error.localizedDescription)"
            }
        }
    }

    /// Absender der zitierten Mail ("From: Julia Winter <…>" -> "Julia Winter").
    static func mailSender(_ after: String) -> String {
        for raw in after.split(separator: "\n").prefix(80) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            guard ["from", "von", "de"].contains(key) else { continue }
            var v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let lt = v.firstIndex(of: "<") { v = String(v[..<lt]).trimmingCharacters(in: .whitespaces) }
            v = v.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            // Outlook schreibt "Keller, Petra": als "Petra Keller" anzeigen
            let parts = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { v = parts[1] + " " + parts[0] }
            if !v.isEmpty, !v.contains("@") { return v }
        }
        return ""
    }

    /// Mail: Auswahl mit drei Antworten unter der Anrede zeigen (leer = lädt).
    private func showMailOptions(_ items: [InboxPrompt.Suggestion], name: String, base: String, key: String, ctx: AnyFieldContext, replace: Bool = false) {
        guard shown == nil, options == nil, !replyDismissed.contains(key),
              let now = focus.readAny(excluded: settings.assistantExcludedSet),
              now.pid == ctx.pid, now.textBeforeCaret == base else { return }
        options = (items, 0, now, key)
        optionsMailBase = base
        optionsReplace = replace
        let rewrite = settings.rewriteEnabled ? ShortcutStore.shared.label(.rewrite) : ""
        optionsUI.model.note = replace ? "Written from your keywords" : rewrite.isEmpty ? "" : "Or type keywords, then \(rewrite)"
        optionsUI.model.rows = replace ? 1 : 3
        optionsChat = key
        optionsName = name
        if items.isEmpty { optionsUI.showLoading(name: name, field: now.fieldFrame, caret: now.caretRect, mail: true) }
        else { optionsUI.show(items, name: name, field: now.fieldFrame, caret: now.caretRect, mail: true) }
        // ↩ setzt den gewählten Entwurf ein, sobald Entwürfe da sind (vorher bleibt ↩ eine neue Zeile).
        // esc schließt die Karte, dann ist ↩ wieder ganz normal.
        let base: Set<KeyInterceptor.Key> = [.up, .down, .confirm, .cancel, .pick(0), .pick(1), .pick(2)]
        keys.allowed = items.isEmpty ? base : base.union([.enter])
        keys.start()
    }

    private func fillMailOptions(_ items: [InboxPrompt.Suggestion], key: String, name: String, base: String, ctx: AnyFieldContext, replace: Bool = false) {
        if let o = options, o.signature == key {
            options?.items = items
            optionsUI.fill(items, field: o.ctx.fieldFrame, caret: o.ctx.caretRect)
            if !items.isEmpty { keys.allowed.insert(.enter) }
        } else if lastText == base {
            showMailOptions(items, name: name, base: base, key: key, ctx: ctx, replace: replace)
        }
    }

    /// Nur zeigen, wenn das Feld noch leer ist und derselbe Chat vorne ist.
    private func showReply(_ reply: String, signature: String, ctx: AnyFieldContext) {
        guard shown == nil, lastText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let now = focus.readAny(excluded: settings.assistantExcludedSet),
              now.pid == ctx.pid, now.windowTitle == ctx.windowTitle,
              now.textBeforeCaret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        shownReplySignature = signature
        show(reply, ctx: now, label: "Reply")
    }

    /// Drei Antworten über dem Chatfeld zeigen (nur bei leerem Feld im selben Chat).
    private func showOptions(_ items: [InboxPrompt.Suggestion], name: String, signature: String, chat: String, ctx: AnyFieldContext) {
        let key = "\(ctx.pid)|\(ctx.windowTitle)"
        let all = Self.dismissKeys(chat: chat, name: name, ctx: ctx)
        if let f = forceReply, f.key == key, f.until > Date() { dismissedChats.unblock(Array(all.dropFirst())) }
        guard !dismissedChats.blocks(Array(all.dropFirst())) else { armReopen(key: key, signature: signature, unblock: all); return }
        guard shown == nil, options == nil, lastText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let now = focus.readAny(excluded: settings.assistantExcludedSet),
              now.pid == ctx.pid, now.windowTitle == ctx.windowTitle,
              now.textBeforeCaret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if forceReply?.key == key { forceReply = nil }
        options = (items, 0, now, signature)
        optionsChat = chat
        optionsName = name
        optionsCheck = Date()
        if items.isEmpty { optionsUI.showLoading(name: name, field: now.fieldFrame, caret: now.caretRect) }
        else { optionsUI.show(items, name: name, field: now.fieldFrame, caret: now.caretRect) }
        keys.allowed = [.up, .down, .confirm, .enter, .cancel, .pick(0), .pick(1), .pick(2)]
        keys.start()
    }

    /// Letzte fremde Nachricht im Chat auf dem Bildschirm (nil: keine oder eigene).
    private func lastMessage(pid: pid_t) async -> String? {
        let screen = await Task.detached(priority: .userInitiated) { ScreenContext.read(pid: pid, limit: 3000, markOwn: true) }.value
        switch ReplyPrompt.lastMessage(in: screen) {
        case .incoming(let m)?, .unknown(let m)?: return m
        default: return nil
        }
    }

    /// Alle 2 s: ist die Nachricht, auf die die Auswahl antwortet, noch die letzte? (Anderer Chat, neue Nachricht)
    private func checkOptionsStillCurrent(_ o: (items: [InboxPrompt.Suggestion], selected: Int, ctx: AnyFieldContext, signature: String)) {
        guard Date().timeIntervalSince(optionsCheck) > 2 else { return }
        optionsCheck = Date()
        let pid = o.ctx.pid, sig = o.signature
        Task {
            let current = await lastMessage(pid: pid)
            if current != sig, self.options?.signature == sig { self.hide() }
        }
    }

    // MARK: Aus Stichworten die fertige Mail

    /// Schreibt aus Stichworten und dem Verlauf unter dem Cursor fertige Mails (gesetzt vom AppDelegate).
    var writeNotes: ((_ notes: String, _ after: String, _ name: String) async throws -> [InboxPrompt.Suggestion])?
    /// Die Karte ersetzt beim Einsetzen alles vor dem Cursor (Stichworte), statt nur einzufügen.
    private var optionsReplace = false
    private var notesCache: [String: [InboxPrompt.Suggestion]] = [:]

    /// ⌥R ohne Markierung in einer Mailantwort. false: hier nicht zuständig (dann verbessert ⌥R wie immer die Markierung).
    func writeFromNotes() -> Bool {
        guard settings.assistantReplies, !settings.isPaused, let writeNotes, let ctx = focus.readAny(excluded: settings.assistantExcludedSet), isMail(ctx) else { return false }
        let before = ctx.textBeforeCaret, after = ctx.textAfterCaret
        let (typedGreeting, notes) = MailNotes.split(before)
        // Nur bei einer Antwort (Zitat darunter) und nur, wenn zwischen Cursor und Zitat höchstens die Signatur steht
        guard before.count < 3000, MailNotes.usable(notes), !MailFieldText.hasSelection(pid: ctx.pid), let q = MailPrompt.quoteStart(after),
              after[..<q].trimmingCharacters(in: .whitespacesAndNewlines).count <= 400 else { return false }
        hide()
        inflight?.cancel()
        let key = "notes|\(ctx.pid)|\(before)|\(after.prefix(300))"
        let name = Self.mailSender(after)
        replyDismissed.remove(key)
        lastText = before
        if let cached = notesCache[key] { showMailOptions(cached, name: name, base: before, key: key, ctx: ctx, replace: true); return true }
        showMailOptions([], name: name, base: before, key: key, ctx: ctx, replace: true)
        guard options?.signature == key else { return true }
        let started = Date()
        state.status = "Writing your mail…"
        inflight = Task {
            var problem = "the model returned nothing"
            var items: [InboxPrompt.Suggestion] = []
            do { items = try await writeNotes(notes, after, name) } catch { problem = error.localizedDescription }
            guard !Task.isCancelled else { return }
            // Eine selbst getippte Anrede bleibt, wie sie ist
            if !typedGreeting.isEmpty {
                items = items.map { .init(label: $0.label, text: typedGreeting + "\n\n" + MailMatch.adapt($0.text, before: typedGreeting).trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            guard !items.isEmpty else {
                if options?.signature == key { hide() }
                state.status = "No mail written: " + problem
                NSSound.beep()
                return
            }
            if notesCache.count > 30 { notesCache.removeAll() }
            notesCache[key] = items
            state.status = "Mail from your keywords in \(Self.ms(started))"
            fillMailOptions(items, key: key, name: name, base: before, ctx: ctx, replace: true)
        }
        return true
    }

    /// Stichworte durch die fertige Mail ersetzen. Eingefügt wird nur, wenn genau die Stichworte markiert sind;
    /// klappt das in einer App nicht, liegt die Mail in der Zwischenablage und im Feld ändert sich nichts.
    private func replaceNotes(with text: String, ctx: AnyFieldContext) {
        Task {
            if await MailFieldText.selectBeforeCaret(ctx) {
                Keys.paste(text)
                lastText = text
                lastChange = Date()
                state.status = "Mail inserted"
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                state.status = "This app does not let AttachBar replace your keywords. The mail is in the clipboard: press ⌘V."
                NSSound.beep()
            }
        }
    }

    private func handleOption(_ key: KeyInterceptor.Key) {
        guard let o = options else { return }
        switch key {
        case .up, .down:
            let n = o.items.count
            let i = (o.selected + (key == .up ? n - 1 : 1)) % max(1, n)
            options?.selected = i
            optionsUI.select(i)
        case .pick(let i) where i < o.items.count:
            options?.selected = i
            optionsUI.select(i)
            insertOption()
        case .confirm, .enter:
            insertOption()
        case .cancel:
            replyDismissed.insert(o.signature)
            hide()
            let keys = Self.dismissKeys(chat: optionsChat, name: optionsName, ctx: o.ctx)
            dismissedChats.block(keys)
            armReopen(key: "\(o.ctx.pid)|\(o.ctx.windowTitle)", signature: o.signature, unblock: keys)
        default:
            break
        }
    }

    private func insertOption() {
        guard let o = options, o.items.indices.contains(o.selected) else { return }
        let text = o.items[o.selected].text
        let replace = optionsReplace
        if !replace { replyDismissed.insert(o.signature) }
        hide()
        if let f = o.ctx.fieldFrame ?? o.ctx.caretRect { glow.flash(around: f) }
        longMemory.recordAccepted(text: "", completion: text, app: o.ctx.appName, usedIDs: [])
        if replace { replaceNotes(with: text, ctx: o.ctx); return }
        Keys.insert(text)
        lastText = text
        lastChange = Date()
    }

    private func worthCompleting(_ text: String) -> Bool {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4 else { return false }
        if text.hasSuffix("\n") { return false }
        // Satz fertig ("Danke, das passt so."): nichts anhängen, auch keine Anfrage
        if CompletionPrompt.isFinished(text) { return false }
        if let lastWord = text.split(whereSeparator: \.isWhitespace).last, lastWord.contains("://") { return false }
        return true
    }

    // MARK: Anfrage

    private func request(_ ctx: AnyFieldContext) {
        let text = ctx.textBeforeCaret
        if let cached = cache[text] {
            if !cached.isEmpty { show(cached, ctx: ctx) }
            return
        }
        // Adresse für einen Namen ("Niklas Hartung: "): sofort aus Adressbuch und der Mail im Fenster, ohne Modell
        addresses.refreshIfNeeded()
        let book = addresses.current.merging(AddressBook.scan(ctx.textAfterCaret + "\n" + text))
        if let a = book.completion(for: text) {
            cache[text] = a.text
            state.status = "Address: \(a.entry.email)"
            show(a.text, ctx: ctx)
            return
        }
        // "link für sommerfest website:": den Link direkt aus eigenen Links und Mails, ohne Modell
        if let ask = LinkAsk.parse(text) {
            requestLink(ask, ctx: ctx)
            return
        }
        requestModel(ctx)
    }

    /// Link zum Thema aus eigenen, gesetzten und gemerkten Links und aus den Mails (wie oft er dort steht).
    /// Nichts Passendes: normale Vervollständigung.
    private func requestLink(_ ask: LinkAsk.Ask, ctx: AnyFieldContext) {
        let text = ctx.textBeforeCaret
        let remembered = longMemory.store.items.filter { $0.kind == .link && !$0.url.isEmpty }
            .map { LinkSuggest.Candidate(url: $0.url, title: $0.text, last: $0.lastSeen) }
        let local = OwnLinks.all + UsedLinks.all + remembered
        let useMail = settings.assistantUseMail, useChats = settings.chatsEnabled
        state.status = "Looking for the link…"
        inflight?.cancel()
        inflight = Task {
            async let mailLinks = useMail ? Task.detached(priority: .userInitiated) { MailIndex.shared.links(topic: ask.topic) }.value : []
            async let chatLinks = useChats ? Task.detached(priority: .userInitiated) {
                ChatLinkCandidates.from(MessageSources.linkMessages(topic: ask.topic))
            }.value : []
            let (mail, chats) = await (mailLinks, chatLinks)
            guard !Task.isCancelled else { return }
            guard let s = LinkSuggest.suggest(display: ask.topic.joined(separator: " "), typed: "", account: nil,
                                              candidates: LinkSuggest.merge(local + mail + chats)) else {
                requestModel(ctx)
                return
            }
            func uses(_ list: [LinkSuggest.Candidate]) -> Int { list.first { LinkSuggest.bare($0.url) == LinkSuggest.bare(s.url) }?.uses ?? 0 }
            let completion = (ask.needsSpace ? " " : "") + s.url
            cache[text] = completion
            state.status = "Link: \(s.url)"
            guard lastText == text, shown == nil else { return }
            show(completion, ctx: ctx, label: LinkAsk.sourceLabel(mails: uses(mail), chats: uses(chats)) ?? s.label)
        }
    }

    private func requestModel(_ ctx: AnyFieldContext) {
        let text = ctx.textBeforeCaret
        let book = addresses.current.merging(AddressBook.scan(ctx.textAfterCaret + "\n" + text))
        guard let llm = makeLLM() else {
            state.status = "No API key: add one in Settings"
            return
        }
        guard fatalError == nil else { return }

        let rules = settings.rules
        let useCal = settings.assistantUseCalendar, useContacts = settings.assistantUseContacts
        let deepFiles = settings.assistantUseFiles, deepMail = settings.assistantUseMail
        let useScreen = settings.assistantUseScreen, useReminders = settings.assistantUseReminders
        let calendar = self.calendar, contacts = self.contacts, docCache = self.docCache
        let isChatApp = isChat(ctx)
        let isMailApp = isMail(ctx)
        // Du/Sie aus der Anrede im Text, in Mails und Chats ("Hallo Herr Wolff, ich wollte fragen, ob")
        let form = CompletionPrompt.form(of: text)
        let recall = longMemory.recall(for: text, app: ctx.appName)
        recallIDs[text] = recall.ids
        if recallIDs.count > 300 { recallIDs.removeAll() }
        let memory = activity.isOn ? activity.memory : RecentActivity()
        let started = Date()
        state.status = "Asking \(llm.name)…"

        inflight?.cancel()
        inflight = Task {
            // Alles parallel und mit Zeitbudget: Bildschirm (≤150 ms), Kalender/Kontakte (gecacht),
            // Dateien und Mails (≤400 ms, sonst beim nächsten Mal aus dem Cache).
            let terms = AssistantText.terms(text, rules: rules)
            let docKey = terms.joined(separator: " ")
            if (deepFiles || deepMail) && !terms.isEmpty {
                await docCache.startIfNeeded(docKey) {
                    DocumentSource.search(terms: terms, files: deepFiles, mail: deepMail,
                                          exclude: rules.spotlight.excludePathContains, deadline: 0.8)
                }
            }
            async let screenText: String = useScreen
                ? Task.detached(priority: .userInitiated) { ScreenContext.read(pid: ctx.pid, markOwn: isChatApp) }.value : ""
            async let local: ([AssistantSnippet], String, String, [AgendaEvent]) = Task.detached(priority: .userInitiated) {
                let names = AssistantText.nameCandidates(text + " " + ctx.windowTitle)
                var out: [AssistantSnippet] = []
                if useCal { out += calendar.search(terms: terms, names: names) }
                if useContacts { out += contacts.search(names: names) }
                // Adressen aus dem Mail-Verlauf für Namen im Text (sonst erfindet das Modell keine, sondern lässt sie weg)
                let known = Set(out.map { $0.text })
                out += book.snippets(names: names).filter { s in !known.contains { $0.contains(s.text) } }
                let agenda = useCal ? calendar.agenda() : ""
                let reminders = useReminders ? calendar.remindersText() : ""
                return (out, agenda, reminders, useCal ? calendar.agendaEvents() : [])
            }.value
            let docs = (deepFiles || deepMail) && !terms.isEmpty ? await docCache.wait(docKey, upTo: 0.4) : []
            let (localSnippets, fullAgenda, reminders, events) = await local
            let screen = await screenText
            // Kalender und Erinnerungen nur, wenn es um eigene Termine geht (Satz oder letzte Chatnachricht)
            let aboutSchedule = AssistantText.wantsCalendar(text: text, screen: screen)
            var agenda = aboutSchedule ? fullAgenda : ""
            if !reminders.isEmpty, aboutSchedule || AssistantText.isPersonal(text) {
                agenda += (agenda.isEmpty ? "" : "\n") + reminders
            }
            let context = (localSnippets.filter { $0.kind != .event || aboutSchedule } + docs).sorted { $0.score > $1.score }
            let recent = memory.promptText(for: text, app: ctx.appName, window: ctx.windowTitle)
            // Genannte Tage ("am 14. Dezember", "Anfang Dezember", "morgen"): belegt/frei an genau diesen Tagen;
            // bietet der Satz Zeit an, ohne Tag zu nennen ("Ich könnte"), die nächsten Werktage
            let days = SchedulePlan.days(for: text, aboutSchedule: aboutSchedule)
            if useCal, !days.isEmpty, aboutSchedule || AssistantText.isPersonal(text) {
                let question = AssistantText.sentences(text, count: 2).joined(separator: " ")
                let avail = await Task.detached(priority: .userInitiated) { calendar.availability(days: days, question: question) }.value
                agenda += (agenda.isEmpty ? "" : "\n") + avail
            }
            // Termine, die der Satz beim Namen nennt (auch später als der Tagesplan), und relative Daten fertig gerechnet
            if useCal {
                let named = Agenda.mentionedText(Agenda.mentioned(events, in: text))
                if !named.isEmpty { agenda += (agenda.isEmpty ? "" : "\n") + named }
            }
            let dates = DateMath.promptLine(DateMath.resolve(text))
            guard !Task.isCancelled else { return }

            let user = CompletionPrompt.user(text: text, app: ctx.appName, window: ctx.windowTitle, field: ctx.fieldLabel,
                                             agenda: agenda, screen: screen, recent: recent, memory: recall.text,
                                             examples: recall.examples, dates: dates, context: context, mail: isMailApp, small: llm.isSmall)
            let known = screen + " " + recent + " " + recall.text + " " + dates + " " + context.map { $0.title + " " + $0.text }.joined(separator: " ")
            let lexicon = WordCompleter.lexicon(from: [fullAgenda, screen, recent, recall.text, recall.lexicon] + context.map(\.title))
            @MainActor func finish(_ raw: String) -> String? {
                WordCompleter.fix(CompletionPrompt.parse(raw, after: text), text: text, lexicon: lexicon)
                    .flatMap { CompletionPrompt.grounded($0, text: text, agenda: agenda, extra: known) }
                    // Angebotene Zeit muss im Kalender frei sein
                    .flatMap { Agenda.conflicts($0, context: text, events: events) ? nil : $0 }
                    // Mails: Du/Sie wie in der Anrede, sauber am Satzende aufhören
                    .flatMap { CompletionPrompt.fitsForm($0, form) ? (isMailApp ? CompletionPrompt.tidyMail($0) : $0) : nil }
            }
            // Mehrere Kandidaten in einer Anfrage, dann wählt der Code: belegt, konkret, übereinstimmend, kurz.
            // (Gemessen: bringt mehr als ein größeres Modell, das für Satzenden nur langsamer war.)
            let evidence = agenda + " " + dates + " " + CompletionPrompt.withoutAges(recent) + " " + recall.text
            do {
                // Mehrere Kandidaten nur, wo Fakten im Spiel sind (kostet ~0,3 s); Floskeln und Wortenden bleiben schnell
                let factual = !agenda.isEmpty || !dates.isEmpty || AssistantText.isPersonal(text) || !recall.text.isEmpty
                    || memory.hasRelevant(for: text, app: ctx.appName, window: ctx.windowTitle)
                let raws = try await ModelPriority.$current.withValue(.typing) {
                    try await llm.completeMany(system: CompletionPrompt.system, user: user,
                                               schema: LLMSchemas.completion, maxTokens: isMailApp ? 140 : 80, count: factual ? 3 : 1)
                }
                guard !Task.isCancelled else { return }
                let parsed = raws.map { CompletionPrompt.parse($0, after: text) }
                let completion = CompletionPrompt.pick(raw: parsed, checked: raws.map(finish), evidence: evidence)
                cache[text] = completion ?? ""
                if cache.count > 200 { cache.removeAll() }
                state.status = completion == nil
                    ? "No suggestion (\(Self.ms(started)))"
                    : "Suggestion in \(Self.ms(started)) (\(llm.name), \(raws.count) candidates)"
                guard let completion, lastText == text, shown == nil else { return }
                show(completion, ctx: ctx)
            } catch {
                if (error as? URLError)?.code == .cancelled || Task.isCancelled { return }
                if (error as? LLMError)?.isFatal == true { fatalError = error.localizedDescription }
                state.status = "Error: \(error.localizedDescription)"
            }
        }
    }

    /// Das Textfeld vorne (fürs Diktieren: was steht schon vor dem Cursor).
    func focusedField() -> AnyFieldContext? { focus.readAny(excluded: settings.assistantExcludedSet) }

    func makeLLM() -> AssistantLLM? {
        // Basis für alle: ohne API-Key schreibt Apple Intelligence auf dem Mac (kostenlos, offline)
        keyed() ?? (settings.assistantProvider == "local" ? nil : AppleIntelligence.make())
    }

    /// Schreibt gerade das Modell auf dem Mac (kein Schlüssel hinterlegt)? Zwischengespeichert, weil bei jedem Tastendruck gefragt.
    private(set) var usesOnDevice = false

    /// Nach dem Start und jedem Wechsel des Anbieters: Modell und Übersetzer vorladen.
    func prepareOnDevice() {
        usesOnDevice = settings.assistantProvider != "local" && (makeSmartLLM() ?? makeLLM())?.isSmall == true
        if usesOnDevice { AppleIntelligence.warm() }
        if settings.translateEnabled, usesOnDevice || settings.assistantProvider == "local" {
            let (native, fallback) = TranslatePrompt.languages(setting: settings.translateTarget, preferred: Locale.preferredLanguages)
            SystemTranslator.shared.warm(native: native, fallback: fallback)
        }
    }

    private func keyed() -> AssistantLLM? {
        switch settings.assistantProvider {
        case "gemini":
            guard let key = settings.googleAPIKey, !key.isEmpty else { return nil }
            return GeminiClient.raced(apiKey: key, model: settings.geminiModel)
        case "vertex":
            guard let key = settings.googleAPIKey, !key.isEmpty else { return nil }
            return GeminiClient.raced(apiKey: key, model: settings.geminiModel, vertex: true)
        case "claude":
            guard let key = settings.claudeAPIKey, !key.isEmpty else { return nil }
            return HedgedLLM(base: ClaudeTextClient(apiKey: key, model: settings.claudeModel))
        default:
            return nil
        }
    }

    /// Stärkeres Modell für Antworten und knifflige Sätze.
    func makeSmartLLM() -> AssistantLLM? {
        guard settings.assistantSmart else { return nil }
        switch settings.assistantProvider {
        case "gemini", "vertex":
            guard let key = settings.googleAPIKey, !key.isEmpty else { return nil }
            return GeminiClient.smart(apiKey: key, vertex: settings.assistantProvider == "vertex")
        case "claude":
            guard let key = settings.claudeAPIKey, !key.isEmpty else { return nil }
            return HedgedLLM(base: ClaudeTextClient(apiKey: key, model: "claude-sonnet-5-5"),
                             backup: ClaudeTextClient(apiKey: key, model: settings.claudeModel), after: 1.8)
        default:
            return nil
        }
    }

    static func ms(_ since: Date) -> String { "\(Int(Date().timeIntervalSince(since) * 1000)) ms" }

    // MARK: Anzeigen

    private func show(_ completion: String, ctx: AnyFieldContext, label: String = "") {
        shown = (ctx.textBeforeCaret, completion, ctx)
        shownReplace = false
        if label.isEmpty { shownReplySignature = nil }
        ghost.show(completion, anchor: anchor(ctx, label: label), label: label)
        keys.allowed = Self.normalKeys
        keys.start()
    }

    private func anchor(_ ctx: AnyFieldContext, label: String = "") -> GhostAnchor {
        // Normale Vervollständigung: als grauer Text im Feld. Antworten und Entwürfe (mit Beschriftung) als Kästchen.
        if label.isEmpty, settings.assistantInlineGhost, let c = ctx.caretRect, ctx.lineEndsAtCaret {
            return .inline(caret: c, field: ctx.fieldFrame, font: ctx.caretFont)
        }
        if let c = ctx.caretRect { return .caret(c) }
        if let f = ctx.fieldFrame { return .field(f) }
        return .mouse
    }

    func hide() {
        if options != nil || optionsUI.isVisible {
            options = nil
            optionsReplace = false
            optionsMailBase = nil
            optionsUI.hide()
            keys.stop()
            keys.allowed = Self.normalKeys
        }
        if shown != nil || ghost.isVisible {
            keys.stop()
            ghost.hide()
        }
        shown = nil
    }

    // MARK: Tasten und Einfügen

    /// Schlüssel für die esc-Sperre: zuerst das Fenster (App und Titel, ohne Prozessnummer, damit es Neustarts übersteht),
    /// dann Chat-Schlüssel und Chatname. Nur Prüfsummen, damit keine Namen im Klartext gespeichert werden.
    static func dismissKeys(chat: String?, name: String?, ctx: AnyFieldContext) -> [String] {
        var raw = ["win|\(ctx.appName)|\(ctx.windowTitle)"]
        if let chat, !chat.isEmpty { raw.append("chat|\(chat)") }
        if let name, !name.isEmpty { raw.append("name|\(ctx.appName)|\(name.lowercased())") }
        return raw.map { DismissHash.of($0) }
    }

    /// Bei jeder Feldprüfung: Wurde in diesem Fenster in den letzten 20 Minuten eine Antwortkarte mit esc geschlossen,
    /// ist ⇥ im leeren Chatfeld sofort scharf, ohne erst den Bildschirm zu lesen. So schreibt ⇥ nie ein Tab ins Feld,
    /// nur weil AttachBar den Chat noch nicht wiedererkannt hat oder gerade beschäftigt ist.
    private func armTabIfDismissed(_ ctx: AnyFieldContext) {
        guard options == nil, shown == nil, settings.chatsEnabled, settings.assistantReplies, isChat(ctx) else { return }
        let key = "\(ctx.pid)|\(ctx.windowTitle)"
        let window = Self.dismissKeys(chat: nil, name: nil, ctx: ctx)
        if reopen?.key != key {
            guard dismissedChats.blocks(window) else { return }
            reopen = (key, "", window)
        }
        if keys.allowed != [.confirm] { keys.allowed = [.confirm] }
        keys.start()
    }

    /// Nach esc: ⇥ im leeren Feld dieses Chats zeigt die Antworten wieder (nur solange man dort bleibt).
    private func armReopen(key: String, signature: String, unblock: [String]) {
        guard options == nil, shown == nil else { return }
        reopen = (key, signature, unblock)
        keys.allowed = [.confirm]
        keys.start()
    }

    private func clearReopen() {
        guard reopen != nil else { return }
        reopen = nil
        if options == nil, shown == nil { keys.stop() }
        keys.allowed = Self.normalKeys
    }

    private func handle(_ key: KeyInterceptor.Key) {
        if options == nil, shown == nil, let r = reopen {
            guard key == .confirm else { return }
            if !r.signature.isEmpty { replyDismissed.remove(r.signature) }
            // Die Sperre des Chats, der gerade offen ist, hebt `showOptions` auf (der Chat wird erst dort erkannt).
            // Das Fenster selbst bleibt markiert, damit ⇥ in anderen gesperrten Chats auch sofort geht.
            dismissedChats.unblock(Array(r.unblock.dropFirst()))
            forceReply = (r.key, Date().addingTimeInterval(60))
            clearReopen()
            replyKey = ""                       // sofort neu schauen (Antworten liegen im Zwischenspeicher)
            lastChange = .distantPast
            if let ctx = focus.readAny(excluded: settings.assistantExcludedSet) { maybeReply(ctx) }
            return
        }
        if options != nil { handleOption(key); return }
        guard let s = shown else { keys.stop(); return }
        switch key {
        case .confirm:
            // Antworten und Entwürfe: leuchtender Rahmen beim Einsetzen
            if !ghost.label.isEmpty, let f = s.ctx.fieldFrame { glow.flash(around: f) }
            longMemory.recordAccepted(text: s.base, completion: s.completion, app: s.ctx.appName, usedIDs: recallIDs[s.base] ?? [])
            let replace = shownReplace
            hide()
            if replace { Keys.send(keyCode: Keys.code(for: "a") ?? 0, flags: .maskCommand) }   // ganzes Feld ersetzen
            Keys.insert(s.completion)
            lastText = s.base + s.completion
            lastChange = Date()
        case .wordRight:
            let word = CompletionPrompt.nextWord(s.completion)
            Keys.type(word)
            let rest = String(s.completion.dropFirst(word.count))
            let newBase = s.base + word
            lastText = newBase
            lastRequested = newBase
            if rest.trimmingCharacters(in: .whitespaces).isEmpty {
                hide()
            } else {
                shown = (newBase, rest, s.ctx)
                ghost.show(rest, anchor: anchor(s.ctx))
            }
        case .cancel:
            longMemory.recordRejected(text: s.base, completion: s.completion, app: s.ctx.appName)
            let sig = shownReplySignature
            if let sig { replyDismissed.insert(sig) }   // diese Antwort nicht wieder zeigen
            hide()   // bleibt aus, bis sich der Text ändert (lastRequested == Text)
            if let sig { armReopen(key: "\(s.ctx.pid)|\(s.ctx.windowTitle)", signature: sig, unblock: []) }   // ⇥ holt sie zurück
        default:
            break
        }
    }
}

/// Status für die Einstellungen (letzte Laufzeit, Fehler, Zugriffsrechte).
@MainActor
final class AssistantState: ObservableObject {
    @Published var status = "Ready"
    @Published var calendarAccess = false
    @Published var contactsAccess = false

    func refreshAccess(calendar: CalendarSource, contacts: ContactsSource) {
        calendarAccess = calendar.isAuthorized
        contactsAccess = contacts.isAuthorized
    }
}

// MARK: - Grauer Vorschlagstext am Cursor

enum GhostAnchor {
    /// Direkt hinter dem Cursor, in der Schrift des Felds; Umbruch am linken Rand des Felds.
    case inline(caret: CGRect, field: CGRect?, font: CaretFont?)
    case caret(CGRect), field(CGRect), mouse
}

@MainActor
final class GhostModel: ObservableObject {
    @Published var text = ""
    @Published var fontSize: CGFloat = 13
    @Published var label = ""
}

@MainActor
final class GhostController {
    private let model = GhostModel()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 24),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: GhostView(model: model))
        return p
    }()

    private lazy var inlinePanel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 20),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = inlineView
        return p
    }()
    private let inlineView = InlineGhostView()

    var isVisible: Bool { panel.isVisible || inlinePanel.isVisible }
    var label: String { model.label }

    func show(_ text: String, anchor: GhostAnchor, label: String = "") {
        if case .inline = anchor {
            model.label = ""
            panel.orderOut(nil)
            inlineView.text = text.trimmingCharacters(in: .newlines)
            reposition(anchor)
            inlinePanel.orderFrontRegardless()
            return
        }
        inlinePanel.orderOut(nil)
        model.text = text.trimmingCharacters(in: .newlines)
        model.label = label
        if case .caret(let c) = anchor { model.fontSize = min(20, max(11, c.height * 0.78)) }
        let size = panel.contentView?.fittingSize ?? NSSize(width: 200, height: 24)
        panel.setContentSize(size)
        reposition(anchor)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func reposition(_ anchor: GhostAnchor) {
        if case .inline(let caret, let field, let font) = anchor {
            guard inlinePanel.isVisible || !inlineView.text.isEmpty else { return }
            if !inlinePanel.isVisible, panel.isVisible { return }
            let frame = inlineView.layout(caret: caret, field: field, font: font)
            if inlinePanel.frame != frame { inlinePanel.setFrame(frame, display: true) }
            inlineView.needsDisplay = true
            return
        }
        let size = panel.frame.size
        var origin: NSPoint
        switch anchor {
        case .caret(let c):
            origin = NSPoint(x: c.maxX + 2, y: c.midY - size.height / 2)        // direkt hinter dem Cursor
            if !fits(NSRect(origin: origin, size: size)) {
                origin = NSPoint(x: c.minX - 8, y: c.maxY + 3)                  // sonst über der Zeile
                if !fits(NSRect(origin: origin, size: size)) {
                    origin = NSPoint(x: c.minX - 8, y: c.minY - size.height - 3) // oder darunter
                }
            }
        case .field(let f):
            origin = NSPoint(x: f.minX, y: f.maxY + 4)
        case .inline(let c, _, _):
            origin = NSPoint(x: c.maxX + 2, y: c.midY - size.height / 2)
        case .mouse:
            let m = NSEvent.mouseLocation
            origin = NSPoint(x: m.x + 8, y: m.y - size.height - 8)
        }
        // Ganzer Bildschirm statt visibleFrame: Eingabefelder ganz unten liegen oft im Dock-Bereich
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(origin) }) ?? NSScreen.main {
            let vf = screen.frame
            origin.x = min(max(vf.minX + 2, origin.x), vf.maxX - size.width - 2)
            origin.y = min(max(vf.minY + 2, origin.y), vf.maxY - size.height - 2)
        }
        panel.setFrameOrigin(origin)
    }

    private func fits(_ r: NSRect) -> Bool { NSScreen.screens.contains { $0.frame.contains(r) } }

    func hide() {
        panel.orderOut(nil)
        inlinePanel.orderOut(nil)
        inlineView.text = ""
    }
}

/// Zeichnet den Vorschlag so, als stünde er schon im Feld: gleiche Schrift und Zeilenhöhe, erste Zeile ab dem Cursor,
/// weitere Zeilen ab dem linken Rand des Felds. Kein Hintergrund, kein Schatten.
final class InlineGhostView: NSView {
    var text = ""
    private var font = NSFont.systemFont(ofSize: 13)
    private var lineHeight: CGFloat = 16
    private var indent: CGFloat = 0
    override var isFlipped: Bool { true }

    /// Fensterrahmen (Cocoa-Koordinaten) für Text ab `caret`, umbrochen auf die Breite des Felds.
    func layout(caret: CGRect, field: CGRect?, font f: CaretFont?) -> NSRect {
        lineHeight = max(10, caret.height)
        let size = f?.size ?? min(22, max(11, caret.height * 0.78))
        font = f.flatMap { NSFont(name: $0.name, size: $0.size) } ?? NSFont.systemFont(ofSize: size)
        // Breite: vom linken bis zum rechten Rand des Felds (mit Innenabstand), sonst 520 pt ab dem Cursor
        var left = caret.minX, right = caret.minX + 520
        if let fr = field, fr.width > 40, fr.minX <= caret.minX, fr.maxX >= caret.minX {
            left = fr.minX + min(16, max(4, caret.minX - fr.minX > 0 ? 6 : 0))
            right = fr.maxX - 8
            if right - caret.minX < 60 { right = caret.minX + 260 }   // fast am Rand: erste Zeile darf hinausragen
        }
        left = min(left, caret.minX)
        indent = caret.minX - left + 1
        let width = max(120, right - left)
        let rect = attributed().boundingRect(with: NSSize(width: width, height: 2000), options: [.usesLineFragmentOrigin])
        let height = max(lineHeight, ceil(rect.height))
        // Oberkante der Cursorzeile = Oberkante des Fensters
        return NSRect(x: left, y: caret.maxY - height, width: width, height: height)
    }

    private func attributed() -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = indent
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        p.lineBreakMode = .byWordWrapping
        // Text in der Zeile senkrecht mittig, wie im Feld
        let natural = font.ascender - font.descender
        let offset = max(0, (lineHeight - natural) / 2)
        return NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: p, .baselineOffset: offset,
            .foregroundColor: NSColor(white: 0.5, alpha: 0.95),
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        attributed().draw(with: bounds, options: [.usesLineFragmentOrigin])
    }
}

struct GhostView: View {
    @ObservedObject var model: GhostModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !model.label.isEmpty {
                Text(model.label)
                    .font(.system(size: max(9, model.fontSize - 4), weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            Text(model.text)
                .font(.system(size: model.fontSize))
                .foregroundStyle(.secondary)
                .lineLimit(model.label == "Draft" ? 14 : 3)
                .frame(maxWidth: 520, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text("⇥")
                .font(.system(size: max(10, model.fontSize - 3), weight: .semibold, design: .rounded))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(VisualEffectBackground(cornerRadius: 5))
        .fixedSize()
    }
}


/// Ergebnisse der (langsamen) Datei- und Mailsuche je Suchbegriffen, nur im Speicher.
actor DocCache {
    private var results: [String: [AssistantSnippet]] = [:]
    private var running: Set<String> = []

    func startIfNeeded(_ key: String, _ search: @escaping @Sendable () -> [AssistantSnippet]) {
        guard results[key] == nil, !running.contains(key) else { return }
        running.insert(key)
        Task.detached(priority: .utility) {
            let found = search()
            await self.store(key, found)
        }
    }

    private func store(_ key: String, _ found: [AssistantSnippet]) {
        running.remove(key)
        if results.count > 100 { results.removeAll() }
        results[key] = found
    }

    /// Wartet höchstens `upTo` Sekunden auf das Ergebnis, sonst leer (die Suche läuft weiter).
    func wait(_ key: String, upTo: TimeInterval) async -> [AssistantSnippet] {
        let deadline = Date().addingTimeInterval(upTo)
        while results[key] == nil, running.contains(key), Date() < deadline {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return results[key] ?? []
    }
}


enum DismissHash {
    static func of(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// esc-Sperre für Antworten: Prüfsumme → Zeitpunkt, in den Einstellungen gespeichert, läuft nach `duration` ab.
struct DismissedChats {
    static let duration: TimeInterval = 20 * 60
    private static let defaultsKey = "dismissedReplyChats2"
    private var until: [String: Double]

    init() {
        let now = Date().timeIntervalSince1970
        until = (UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: Double] ?? [:]).filter { $0.value > now }
    }

    func blocks(_ keys: [String]) -> Bool {
        let now = Date().timeIntervalSince1970
        return keys.contains { (until[$0] ?? 0) > now }
    }

    mutating func block(_ keys: [String]) {
        let end = Date().timeIntervalSince1970 + Self.duration
        for k in keys { until[k] = end }
        save()
    }

    mutating func unblock(_ keys: [String]) {
        for k in keys { until[k] = nil }
        save()
    }

    private mutating func save() {
        let now = Date().timeIntervalSince1970
        until = until.filter { $0.value > now }
        UserDefaults.standard.set(until, forKey: Self.defaultsKey)
    }
}
