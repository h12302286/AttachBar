import SwiftUI
import AppKit
import Carbon.HIToolbox
import Combine
import AttachBarCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private var statusItem: StatusItemController!
    private let settingsWindow = SettingsWindowController()
    private let indexer = ImageIndexer()
    private lazy var picker = QuickPickerController(indexer: indexer)
    private let assistant = AssistantController()
    private var hotKeys: [ShortcutTool: HotKey] = [:]
    private lazy var translator = Translator(assistant: assistant)
    private var translateObserver: AnyCancellable?
    private lazy var rewriter = Rewriter(assistant: assistant)
    private var rewriteObserver: AnyCancellable?
    private var chatsObserver: AnyCancellable?
    private lazy var inbox = InboxWindowController(assistant: assistant)
    private lazy var meetingPrep = MeetingPrepController(assistant: assistant)
    private lazy var recorder: MeetingRecorder = {
        let r = MeetingRecorder(assistant: assistant)
        r.prep = meetingPrep
        r.onFinished = { [weak self] rec in
            guard let self else { return }
            self.meetingPrep.composing = false
            self.meetingPrep.tab = .notes
            self.meetingPrep.openRecord = rec.id
            self.meetingsWindow.show()
        }
        return r
    }()
    private lazy var dictation = DictationController(assistant: assistant)
    private var dictationObserver: AnyCancellable?
    private lazy var meetingsWindow: MeetingPrepWindowController = {
        let w = MeetingPrepWindowController(controller: meetingPrep, recorder: recorder)
        w.openVoiceSettings = { [weak self] in
            guard let self else { return }
            self.settingsWindow.show(indexer: self.indexer, assistant: self.assistant, page: .voice)
        }
        return w
    }()
    private var connector: ConnectorServer?
    private var connectorObserver: AnyCancellable?
    private var keychainObserver: NSObjectProtocol?
    private var connectorTools: ConnectorTools?
    private var iconTimer: Timer?
    private var assistantTimer: Timer?
    private var prepareTimer: Timer?
    private var screenObserver: Any?
    private var chatTimer: Timer?
    private var previewKeep: [AnyObject] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? AppSettings.prepareSupportDir()
        // Nach einem Update fragt macOS einmal nach dem Schlüsselbund (im Hintergrund, die Oberfläche läuft weiter)
        if Keychain.isLocked { Keychain.unlock() }
        keychainObserver = NotificationCenter.default.addObserver(forName: Keychain.didUnlock, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { 
                self?.settings.objectWillChange.send()
                self?.assistant.resetProvider()
                self?.inbox.controller.forgetSuggestions()
            }
        }
        screenObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Keychain.screenUnlocked() }
        }
        MessageSources.DB.removeStaleCopies()
        // Das Installationsskript und die Abmeldung beenden per Signal: auch dann sichern und aufräumen
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { NSApp.terminate(nil) }
        term.resume()
        termSource = term
        statusItem = StatusItemController()
        statusItem.onOpenSettings = { [weak self] in
            guard let self else { return }
            self.settingsWindow.show(indexer: self.indexer, assistant: self.assistant)
        }
        statusItem.onOpenBar = { [weak self] in self?.picker.toggle() }
        AppWindows.shared.openMeetings = { [weak self] in self?.meetingsWindow.show() }
        AppWindows.shared.openInbox = { [weak self] in self?.inbox.show() }
        AppWindows.shared.openSettings = { [weak self] in self.map { $0.settingsWindow.show(indexer: $0.indexer, assistant: $0.assistant) } }
        statusItem.onOpenInbox = { [weak self] in self?.inbox.show() }
        statusItem.onOpenMeetings = { [weak self] in self?.meetingsWindow.show() }
        statusItem.onNotes = { [weak self] in self?.recorder.toggle() }
        statusItem.statusProvider = { [weak self] in self?.assistant.state.status ?? "" }

        // Einrichtung: beim ersten Start (oder wenn sie nie abgeschlossen wurde) und über das Menü
        let setup = SetupWindowController.shared.model
        setup.loadConversations = { [weak self] in await self?.inbox.controller.reload().all ?? [] }
        setup.onProviderChange = { [weak self] in self?.assistant.resetProvider() }
        setup.onFinish = { [weak self] in
            guard let self else { return }
            self.startReading()
            if self.settings.prepareReplies { self.inbox.controller.prepareInBackground() }
        }
        statusItem.onOpenSetup = { SetupWindowController.shared.show(step: .welcome) }
        if !settings.setupDone && !CommandLine.arguments.contains(where: { $0.hasSuffix("-preview") || $0.hasSuffix("-debug") }) {
            settings.hasSeenOnboarding = true
            SetupWindowController.shared.show()
        }

        ChromeExtensionCleanup.run()
        if settings.setupDone { startReading() }
        assistant.isBlocked = { [weak self] in
            guard let self else { return true }
            return self.picker.isVisible || self.dictation.isActive
        }
        assistant.activity.start()
        assistant.longMemory.start(activity: assistant.activity)

        // Claude-Connector: lokaler Socket für "AttachBar --mcp" (aus der Claude-App)
        // Nur wenn eingeschaltet: Wer AttachBar starten kann, könnte darüber sonst Chats lesen
        connectorObserver = settings.$claudeConnector.removeDuplicates().sink { [weak self] on in
            MainActor.assumeIsolated { self?.setConnector(on) }
        }

        // Kürzel je Werkzeug (frei wählbar im Menüleisten-Panel und in den Einstellungen)
        ShortcutStore.shared.onChange = { [weak self] in self?.registerShortcuts() }
        if CommandLine.arguments.contains("--open-inbox") { inbox.show() }
        // Übersetzen und Verbessern sind an- und abschaltbar ohne Neustart
        translateObserver = settings.$translateEnabled.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.registerShortcuts() }
        }
        chatsObserver = settings.$chatsEnabled.removeDuplicates().dropFirst().sink { [weak self] on in
            DispatchQueue.main.async { self?.inbox.controller.chatsSwitched(on) }
        }
        rewriteObserver = settings.$rewriteEnabled.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.registerShortcuts() }
        }
        if CommandLine.arguments.contains("--replies-debug") {
            // Erfundener Chat: zeigt, ob und warum das Erzeugen von Antworten scheitert
            Task { @MainActor in
                let now = Date()
                let c = Conversation(channel: .whatsapp, chatID: "debug", name: "Sam", isGroup: false, handle: "",
                                     messages: [InboxMessage(id: "1", sender: "Me", text: "kommst du heute noch vorbei?", date: now.addingTimeInterval(-600), isFromMe: true),
                                                InboxMessage(id: "2", sender: "Sam", text: "lass morgen bin grad beschäftigt", date: now, isFromMe: false)],
                                     ownHistory: ["kommst du heute noch vorbei?", "alles klar bis später", "haha ja passt"])
                let tone = ToneProfile.build(for: c)
                let user = InboxPrompt.user(c, tone: tone, myName: "Me", agenda: "", availability: "", memory: "")
                let studio: AssistantLLM? = self.settings.googleAPIKey.map { GeminiClient(apiKey: $0, model: GeminiClient.defaultModel, vertex: false) }
                for (label, llm) in [("smart", self.assistant.makeSmartLLM()), ("fast", self.assistant.makeLLM()), ("ai-studio", studio)] {
                    guard let llm else { print("\(label): none"); continue }
                    let t = Date()
                    do {
                        let raw = try await llm.complete(system: InboxPrompt.system, user: user, schema: InboxPrompt.schema, maxTokens: 1500)
                        let n = InboxPrompt.finish(raw, conversation: c, tone: tone, myName: "Me").count
                        print("\(label) \(llm.name): \(Int(Date().timeIntervalSince(t) * 1000)) ms, \(raw.count) chars, \(n) suggestions")
                        if n == 0 { print(raw.prefix(600)) }
                    } catch {
                        print("\(label) \(llm.name) ERROR after \(Int(Date().timeIntervalSince(t) * 1000)) ms: \(error)")
                    }
                }
                exit(0)
            }
        }
        if CommandLine.arguments.contains("--picker-preview") { PickerPreviewWindow.show() }
        // Menüleisten-Panel als Bild; mit "record" im Aufnahme-Zustand für "Meeting prep"
        if let i = CommandLine.arguments.firstIndex(of: "--menu-snapshot"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            let rec = CommandLine.arguments.contains("record")
            Task { @MainActor in
                if rec { ShortcutStore.shared.record(.meetings) }
                let noop = {}
                let view = MenuPanel(model: self.statusItem.model, settings: self.settings,
                                     act: MenuActions(settings: noop, setup: noop, picker: noop, inbox: noop, meetings: noop, notes: noop, grant: noop, quit: noop))
                    .background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: .darkAqua)
                w.contentView = host
                w.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(0.8))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                ShortcutStore.shared.stopRecording()
                exit(0)
            }
        }
        // Fenster als Bild, ohne es auf dem Bildschirm zu zeigen: --window-snapshot <png> inbox|settings|setup [Seite]; Inbox nur mit --demo
        if let i = CommandLine.arguments.firstIndex(of: "--window-snapshot"), i + 2 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1], what = CommandLine.arguments[i + 2]
            let page = i + 3 < CommandLine.arguments.count ? CommandLine.arguments[i + 3] : ""
            Task { @MainActor in
                var size = NSSize(width: 1120, height: 740)
                let view: AnyView
                switch what {
                case "settings":
                    size = NSSize(width: 780, height: 900)
                    let nav = SettingsNavigation()
                    nav.page = SettingsPage(rawValue: page) ?? .general
                    view = AnyView(SettingsView(indexer: self.indexer, assistant: self.assistant, assistantState: self.assistant.state, nav: nav))
                case "setup":
                    size = NSSize(width: 760, height: 620)
                    view = AnyView(SetupView(model: SetupWindowController.shared.model))
                default:
                    guard DemoData.isOn else { exit(1) }
                    view = AnyView(InboxView(model: self.inbox.controller))
                    await self.inbox.controller.reload()
                    if page == "followup" { self.inbox.controller.select(self.inbox.controller.followUps.first?.id) }
                }
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(origin: .zero, size: size)
                let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: .darkAqua)
                w.contentView = host
                w.orderBack(nil)
                try? await Task.sleep(for: .seconds(2.5))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                exit(0)
            }
        }
        if CommandLine.arguments.contains("--menu-preview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.statusItem.showPanel() }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--settings-preview") {
            let name = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : "general"
            settingsWindow.show(indexer: indexer, assistant: assistant, page: SettingsPage(rawValue: name) ?? .general, activate: false)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--setup-preview") {
            let n = i + 1 < CommandLine.arguments.count ? Int(CommandLine.arguments[i + 1]) ?? 0 : 0
            let m = SetupWindowController.shared.model
            if n == SetupController.Step.learn.rawValue {
                // Erfundenes Beispiel für Produktbilder
                m.learn = .finished(StyleSummary(messages: 4812, conversations: 186, people: 41, lines: [
                    .init("globe", "You mostly write in English."),
                    .init("text.alignleft", "You write short, to-the-point messages (typically 9 words)."),
                    .init("textformat.abc", "You often start in lowercase, chat style."),
                    .init("face.smiling", "18% of your messages have emojis, most often 😂 🙏 🎉."),
                    .init("hand.wave", "Usually you open with \"Hey\" and sign off with \"Cheers\"."),
                    .init("person.2", "AttachBar learned your tone with 41 people separately."),
                ]))
            }
            SetupWindowController.shared.showBehind(step: SetupController.Step(rawValue: n) ?? .welcome)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--rewrite-preview") {
            let s = NSScreen.main?.frame ?? .zero
            let text = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1]
                : "Hallo zusammen, ich wollte nochmal nachfragen ob ihr die unterlagen schon bekommen habt, wen nicht schicke ich sie gerne nochmal. Bescheid geben wäre super."
            let canned = CommandLine.arguments.contains("--canned") ? RewriteResult(language: "en",
                improved: "Hi, I wanted to follow up on the proposal. Did you have a chance to look at it? Happy to jump on a call this week if that's easier for you.",
                corrected: "Hey, I wanted to follow up on the proposal, did you have a chance to look at it? Happy to jump on a call this week if that's easier for you.",
                variants: [.init(label: "Shorter", text: "Quick follow-up on the proposal: have you had a chance to look? Happy to talk this week."),
                           .init(label: "More formal", text: "I wanted to follow up on the proposal. Have you had an opportunity to review it? I would be glad to arrange a call this week.")],
                notes: ["\"did you had\" → \"did you have\"", "Added missing apostrophe", "Split the run-on sentence"]) : nil
            // --low: Markierung knapp über dem Dock, Ergebnis kommt verzögert (wie bei einer echten Anfrage)
            let low = CommandLine.arguments.contains("--low")
            let vf = NSScreen.main?.visibleFrame ?? s
            let y = low ? vf.minY + (Double(ProcessInfo.processInfo.environment["PREVIEW_LOW"] ?? "") ?? 120) : s.midY + 100
            rewriter.preview(text: text, rect: CGRect(x: s.midX - 250, y: y, width: 500, height: 36), canned: canned, delay: low)
        }
        // Diagnose: --rewrite-debug "Text" gibt die verbesserte Fassung aus und beendet sich
        if let i = CommandLine.arguments.firstIndex(of: "--rewrite-debug"), i + 1 < CommandLine.arguments.count {
            let text = CommandLine.arguments[i + 1]
            Task { @MainActor in
                guard let llm = self.assistant.makeSmartLLM() ?? self.assistant.makeLLM() else { print("no model"); exit(1) }
                let started = Date()
                var problem = "no result"
                var found: RewriteResult?
                do { found = try await llm.rewrite(text, app: "Preview") } catch { problem = error.localizedDescription }
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                if let r = found {
                    print("[\(r.language), \(ms) ms, \(TextDiff.changedWords(old: text, new: r.improved)) changed words]\nIMPROVED:\n\(r.improved)\nCORRECTED:\n\(r.corrected)")
                    for v in r.variants { print("\(v.label.uppercased()):\n\(v.text)") }
                    print("NOTES: \(r.notes.joined(separator: " | "))")
                } else { print("FAILED \(problem)") }
                exit(0)
            }
        }
        if CommandLine.arguments.contains("--translate-preview") {
            let s = NSScreen.main?.frame ?? .zero
            let canned = CommandLine.arguments.contains("--canned") ? TranslationResult(source: "en", target: "de",
                translation: "die Unumkehrbarkeit", alternatives: ["die Irreversibilität", "die Unwiederbringlichkeit"],
                synonyms: ["irreversibility", "permanence", "finality"], meaning: "dass ein Schaden nicht mehr rückgängig zu machen ist",
                example: "The irremediability of the damage made the decision urgent.") : nil
            // --word <Wort>: ohne Satz drumherum, wie in Apps, die ihn nicht verraten
            let word = CommandLine.arguments.firstIndex(of: "--word").flatMap { CommandLine.arguments.dropFirst($0 + 1).first }
            translator.preview(text: word ?? "irremediability", context: word == nil ? "Rank risks by scale, scope and irremediability." : "",
                               rect: CGRect(x: s.midX - 60, y: s.midY + 100, width: 120, height: 18), canned: canned)
            // --to <Sprache>: wie im Menü der Karte gewählt
            if let to = CommandLine.arguments.firstIndex(of: "--to").flatMap({ CommandLine.arguments.dropFirst($0 + 1).first }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.translator.pick(to, target: true) }
            }
        }
        // Diagnose: --latency-debug misst Laden (Chats, Apple Mail, Outlook) und eine Antwort für den neuesten offenen
        // Chat (nur Zeiten und Anzahl, keine Inhalte; nichts wird gesendet)
        if CommandLine.arguments.contains("--latency-debug") {
            Task { @MainActor in
                func ms(_ d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }
                var t = Date()
                let names = ContactNames()
                print("Kontakte: \(ms(t)) ms"); t = Date()
                let chats = MessageSources.iMessages(names: names) + MessageSources.whatsApp(names: names)
                print("Chats laden: \(ms(t)) ms (\(chats.count))"); t = Date()
                let apple = AppleMail.load()
                print("Apple Mail: \(ms(t)) ms (\(apple.conversations.count))"); t = Date()
                let graph = await GraphMail.shared.conversations()
                print("Outlook: \(ms(t)) ms (\(graph.list.count))"); t = Date()
                let me = NSFullUserName().split(separator: " ").map(String.init)
                guard let c = chats.filter({ Inbox.needsReply($0, myNames: me) }).sorted(by: { ($0.last?.date ?? .distantPast) > ($1.last?.date ?? .distantPast) }).first else { print("kein offener Chat"); exit(0) }
                // Neuer Weg: Chat am Bildschirmtext erkennen, Antworten abwarten, dann ein zweites Mal (vorbereitet)
                let screen = "Chat\n" + (c.messages.last(where: { !$0.isFromMe })?.text ?? "")
                let ctrl = self.inbox.controller
                t = Date()
                let peek = await ctrl.chatPeek(screen: screen, window: "WhatsApp")
                print("Erkennen (kalt, inkl. Chats laden): \(ms(t)) ms, Treffer: \(peek != nil), schon fertig: \(peek?.items != nil)")
                if let p = peek, p.items == nil {
                    let items = await ctrl.chatWait(key: p.key)
                    print("Antworten da nach: \(ms(t)) ms (\(items?.count ?? 0))")
                }
                t = Date()
                let again = await ctrl.chatPeek(screen: screen, window: "WhatsApp")
                print("Zweites Mal (vorbereitet): \(ms(t)) ms, schon fertig: \(again?.items != nil)")
                exit(0)
                let tone = ToneProfile.build(for: c)
                let user = InboxPrompt.user(c, tone: tone, myName: NSFullUserName(), agenda: "", availability: "", memory: "")
                for (label, llm) in [("smart", self.assistant.makeSmartLLM()), ("fast", self.assistant.makeLLM())] {
                    guard let llm else { continue }
                    t = Date()
                    let raw = try? await llm.complete(system: InboxPrompt.system, user: user, schema: InboxPrompt.schema, maxTokens: 1500)
                    let n = raw.map { InboxPrompt.finish($0, conversation: c, tone: tone, myName: NSFullUserName()).count } ?? 0
                    print("Antworten \(label): \(ms(t)) ms (\(n) Vorschläge, Prompt \(user.count) Zeichen)")
                }
                exit(0)
            }
        }
        // Diagnose: --translate-debug "Wort" "Satz drumherum" gibt die Übersetzung aus und beendet sich
        if let i = CommandLine.arguments.firstIndex(of: "--translate-debug"), i + 1 < CommandLine.arguments.count {
            let args = CommandLine.arguments
            let text = args[i + 1], context = i + 2 < args.count ? args[i + 2] : ""
            Task { @MainActor in
                let (native, fallback) = TranslatePrompt.languages(setting: self.settings.translateTarget, preferred: Locale.preferredLanguages)
                guard let llm = (args.contains("--smart") ? self.assistant.makeSmartLLM() : nil) ?? self.assistant.makeLLM() else { print("no model"); exit(1) }
                let started = Date()
                var problem = "no result"
                var found: TranslationResult?
                do { 
                    let from = TranslatePrompt.source(of: text, context: context, likely: TranslatePrompt.likely(native: native, fallback: fallback, preferred: Locale.preferredLanguages), isWord: Translator.isWord)
                    found = try await llm.translate(text, context: context, app: "Preview", from: from, to: from == native ? fallback : native, native: native, fallback: fallback)
                }
                catch { problem = error.localizedDescription }
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                if let t = found {
                    print("\(text) [\(t.source)→\(t.target), \(ms) ms]\n  = \(t.translation)\n  alt: \(t.alternatives.joined(separator: " | "))\n  syn: \(t.synonyms.joined(separator: " | "))\n  meaning: \(t.meaning)\n  example: \(t.example)")
                } else { print("\(text.prefix(40)): FAILED \(problem)") }
                exit(0)
            }
        }
        // Vorschau der Antwort-Auswahl und des Leuchtens (erfundene Texte, nichts wird eingesetzt)
        if CommandLine.arguments.contains("--calendars-debug") {
            Task { @MainActor in
                _ = await self.assistant.calendar.requestAccess()
                let stats = self.assistant.calendar.calendarStats(contains: "roadmap")
                for c in self.assistant.calendar.writableCalendars() {
                    let st = stats[c.id]
                    print("\(c.kind) · \(c.title) · Konto: \(c.account) · next 14 days: \(st?.count ?? 0)\(st?.hit == true ? " · has Roadmap" : "")")
                }
                // --calendars-debug fix: Auswahl zurück auf automatisch (Uni, dann iCloud) und AttachBar-Termine umziehen
                if CommandLine.arguments.contains("fix") {
                    UserDefaults.standard.removeObject(forKey: "targetCalendarID")
                    print("Before: " + self.assistant.calendar.attachBarEventsText().joined(separator: " | "))
                    print("Changed \(self.assistant.calendar.moveAttachBarEvents()) event(s)")
                    print("After: " + self.assistant.calendar.attachBarEventsText().joined(separator: " | "))
                }
                print("Default: \(self.assistant.calendar.defaultCalendarName)")
                exit(0)
            }
        }
        // Assistentin: Plan für Nachrichten zeigen, ohne etwas auszuführen
        if let i = CommandLine.arguments.firstIndex(of: "--assistant-plan"), i + 1 < CommandLine.arguments.count {
            let msgs = Array(CommandLine.arguments[(i + 1)...])
            Task { @MainActor in
                _ = await self.assistant.calendar.requestAccess()
                guard let llm = self.assistant.makeSmartLLM() ?? self.assistant.makeLLM() else { print("no model"); exit(0) }
                for m in msgs {
                    let cmd = MeetingChat.command(m)
                    print("> \(m)\n  command: \(cmd.map { "\($0)" } ?? "nil")")
                    guard case .ask = cmd else { continue }
                    let user = AssistantChat.user(message: m, history: [], todos: [TodoItem(text: "Deck an Ben schicken")],
                                                  agenda: self.assistant.calendar.agenda(), waiting: [], pendingAppointments: [], memory: "")
                    let t0 = Date()
                    let raw = try? await llm.complete(system: AssistantChat.system, user: user, schema: AssistantChat.schema, maxTokens: 900)
                    let plan = raw.flatMap { AssistantChat.parse($0) }
                    print("  \(Int(Date().timeIntervalSince(t0) * 1000)) ms · reply: \(plan?.reply ?? "nil")")
                    for a in plan?.actions ?? [] {
                        if case .addEvent(let t, let s, let e, let l) = a {
                            print("  action: add_event \(t) · \(s.formatted(date: .complete, time: .shortened)) to \(e.formatted(date: .omitted, time: .shortened)) \(l)")
                        } else { print("  action: \(a)") }
                    }
                }
                exit(0)
            }
        }
        // Termin-Erkennung mit echten Chats und Mails testen (trägt nichts ein, sendet nichts)
        if CommandLine.arguments.contains("--appointments-debug") {
            Task { @MainActor in
                _ = await self.assistant.calendar.requestAccess()
                let snap = await self.inbox.controller.reload()
                let ctl = AppointmentController(assistant: self.assistant)
                ctl.dryRun = true
                ctl.conversations = { snap.all }
                let days = Double(ProcessInfo.processInfo.environment["AB_DAYS"] ?? "") ?? 3
                let cands = AppointmentDetect.candidates(snap.all, days: days)
                // Wo steht ein Video-Link oder "Google Meet"? (nur Metadaten, kein Inhalt)
                let words = ["meet.google", "google meet", "zoom.us", "teams.microsoft", "einladung", "invitation", "calendar invite"]
                for c in snap.all {
                    for m in c.messages where Date().timeIntervalSince(m.date) < days * 86400 {
                        let t = m.text.lowercased()
                        guard let w = words.first(where: { t.contains($0) }) else { continue }
                        let cand = cands.contains { $0.id == c.id }
                        print("hit '\(w)' · \(c.channel.label) · \(c.name) · \(m.date.formatted(date: .abbreviated, time: .shortened)) · fromMe \(m.isFromMe) · \(m.text.count) chars · time \(AppointmentDetect.mentionsTime(m.text)) · day \(AppointmentDetect.mentionsDay(m.text)) · candidate \(cand)")
                    }
                }
                let tomorrow = Calendar.current.startOfDay(for: Date().addingTimeInterval(86400))
                for e in self.assistant.calendar.meetings(from: tomorrow, to: tomorrow.addingTimeInterval(86400)) {
                    print("calendar tomorrow: \(e.start.formatted(date: .omitted, time: .shortened)) · \(e.calendar) · link \(e.joinLink != nil)")
                }
                print("Conversations: \(snap.all.count) · candidates: \(cands.count) (\(cands.map(\.channel.label).joined(separator: ", ")))")
                let t0 = Date()
                let found = await ctl.scan(force: true, now: Date(), days: days, max: 12)
                print("Found \(found.count) in \(Int(Date().timeIntervalSince(t0))) s" + (ctl.lastError.map { " · error: \($0)" } ?? ""))
                for a in found { print("- \(a.whenText) · \(a.title) · \(a.channel.label)" + (a.location.isEmpty ? "" : " · \(a.location)")) }
                exit(0)
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--appointment-snapshot"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            Task { @MainActor in
                let start = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date().addingTimeInterval(2 * 86400))!
                let a = AppointmentSuggestion(conversationID: "x", channel: .whatsapp, who: "Lena", title: "Kaffee mit Lena",
                                              start: start, end: start.addingTimeInterval(3600), location: "Café Prückel",
                                              quote: "Perfekt, Donnerstag 14 Uhr im Prückel, bis dann!")
                let host = NSHostingView(rootView: AppointmentCard(item: a, calendarName: "Kalender", add: {}, dismiss: {})
                    .frame(width: 310).padding(10).background(Color(nsColor: .windowBackgroundColor)))
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: .darkAqua)
                w.contentView = host
                w.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(0.8))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                exit(0)
            }
        }
        // Antwortkarte als Bild: --card-snapshot <png> mail|chat
        if let i = CommandLine.arguments.firstIndex(of: "--card-snapshot"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            let mail = CommandLine.arguments.contains("mail")
            Task { @MainActor in
                let m = ReplyOptionsModel()
                m.mail = mail
                m.width = 520
                m.locked = CommandLine.arguments.contains("locked")
                m.appeared = true
                m.name = mail ? "Petra Keller" : "Lena"
                m.items = mail
                    ? [.init(label: "Ja und danke", text: "vielen Dank für Ihre Rückmeldung. Die Anonymisierung über Interviewkürzel passt gut, so mache ich es.\n\nIch melde mich nach den nächsten Interviews wieder.\n\nLiebe Grüße\nAlex Berger"),
                       .init(label: "Rückfrage", text: "danke für die schnelle Antwort. Darf ich die Transkripte dann auch nur anonymisiert im Anhang beilegen?"),
                       .init(label: "Termin", text: "gerne bespreche ich das kurz in Ihrer Sprechstunde, passt Ihnen Donnerstag?")]
                    : [.init(label: "Celebrate", text: "glückwunsch du maschine 🎉 wie lief statistik?"),
                       .init(label: "Ask how", text: "und wie lief die klausur? erzähl!"),
                       .init(label: "Plan", text: "heute abend wird gefeiert, ich lad dich ein")]
                let host = NSHostingView(rootView: ReplyOptionsView(model: m))
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: .darkAqua)
                w.backgroundColor = NSColor(white: 0.12, alpha: 1)
                w.contentView = host
                w.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                exit(0)
            }
        }
        if CommandLine.arguments.contains("--options-preview") {
            let ui = ReplyOptionsController(), glow = GlowOverlay()
            previewKeep = [ui, glow]
            let s = NSScreen.main?.frame ?? .zero
            let field = CGRect(x: s.midX - 380, y: s.minY + 160, width: 760, height: 36)
            let english = CommandLine.arguments.contains("--canned")
            ui.show(english
                    ? [.init(label: "Celebrate", text: "Lena!! you passed stats 🎉 so proud of you, drinks tonight are on me"),
                       .init(label: "Ask how", text: "omg congrats! how was the second question, as bad as everyone said?"),
                       .init(label: "Plan", text: "we're celebrating tonight, 8pm at the usual place?")]
                    : [.init(label: "Celebrate", text: "Hey Lena,\nglückwunsch du maschine 🎉 wie lief statistik? Ich will alles hören, am besten heute Abend bei einem Getränk."),
                     .init(label: "Ask how", text: "und wie lief die klausur? erzähl! War die zweite Aufgabe so schwer wie alle gesagt haben?"),
                     .init(label: "Plan", text: "heute abend wird gefeiert, ich lad dich ein")],
                    name: "Lena", field: field, caret: nil)
            Task { @MainActor in
                if CommandLine.arguments.contains("--mouse-selftest") {
                    try? await Task.sleep(for: .seconds(1))
                    let r = await ui.selfTestMouse()
                    print("Mouse: hovered \(r.hovered.map(String.init) ?? "nil") · double-click picked \(r.picked.map(String.init) ?? "nil")")
                    exit(0)
                }
                if CommandLine.arguments.contains("--drag-selftest") {
                    try? await Task.sleep(for: .seconds(1))
                    let moved = ui.selfTestDrag(dx: -200, dy: 120)
                    let saved = UserDefaults.standard.array(forKey: "replyCardOffset") as? [Double] ?? []
                    print("Drag: Fenster verschoben um \(Int(moved.width)), \(Int(moved.height)) · gemerkt: \(saved.map { Int($0) })")
                    UserDefaults.standard.removeObject(forKey: "replyCardOffset")
                    exit(0)
                }
                try? await Task.sleep(for: .seconds(2)); ui.select(1)
                try? await Task.sleep(for: .seconds(3)); ui.hide(); glow.flash(around: field)
            }
        }
        // Apple Intelligence testen (erfundene Texte): Satzende, drei Chat-Antworten, Frage-Check
        if CommandLine.arguments.contains("--apple-debug") {
            Task { @MainActor in
                print("Apple Intelligence available: \(AppleIntelligence.isAvailable)")
                guard let llm = AppleIntelligence.make() else { exit(0) }
                for text in ["Hey Lena, wollen wir morgen nach der Vorlesung ", "Ich schick dir das Deck bis ",
                             "Danke für das Gespräch heute, ich ", "Thanks for the intro, I'd love to "] {
                    let t0 = Date()
                    let u = CompletionPrompt.user(text: text, app: "WhatsApp", window: "Lena", context: [])
                    let r1 = try? await llm.complete(system: CompletionPrompt.system, user: u, schema: LLMSchemas.completion, maxTokens: 80)
                    print("Completion (\(Int(Date().timeIntervalSince(t0) * 1000)) ms): \(text)| \(CompletionPrompt.parse(r1 ?? "", after: text) ?? "nil")")
                }
                for (who, msg) in [("Lena", "Ich hab die Statistik-Klausur bestanden!! 🎉"),
                                   ("Tom", "Hast du morgen um 15 Uhr Zeit für einen kurzen Call wegen dem Pitchdeck?"),
                                   ("Sarah", "Hey, sorry, I can't make it to dinner tonight, my flight got delayed 😩")] {
                    let t0 = Date()
                    let c = Conversation(channel: .whatsapp, chatID: "x", name: who, isGroup: false, handle: "",
                                         messages: [.init(id: "1", sender: who, text: msg, date: Date().addingTimeInterval(-300), isFromMe: false)])
                    let u2 = InboxPrompt.user(c, tone: ToneProfile(), myName: "Alex", agenda: "", availability: "", memory: "")
                    let r2 = try? await llm.complete(system: InboxPrompt.system, user: u2, schema: InboxPrompt.schema, maxTokens: 500)
                    let s2 = InboxPrompt.parse(r2 ?? "")
                    print("Replies to \(who) (\(Int(Date().timeIntervalSince(t0) * 1000)) ms, prompt \(u2.count) chars): \(s2.count)")
                    for x in s2 { print("  [\(x.label)] \(x.text)") }
                }
                exit(0)
            }
        }
        // Meetings-Fenster als Bild (zum Prüfen des Designs)
        if let i = CommandLine.arguments.firstIndex(of: "--meetings-preview"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            Task { @MainActor in
                _ = await self.assistant.calendar.requestAccess()
                self.meetingsWindow.show()
                let pick = CommandLine.arguments.dropFirst(i + 2).first ?? ""
                if pick == "new" { self.meetingPrep.composing = true }
                else if let m = self.meetingPrep.meetings.first(where: { pick.isEmpty ? true : $0.title.lowercased().contains(pick) }) {
                    self.meetingPrep.selection = m.id
                }
                try? await Task.sleep(for: .seconds(1.5))
                if let v = NSApp.windows.first(where: { $0.title == "Meetings" })?.contentView,
                   let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                print("saved")
                exit(0)
            }
        }
        // Meeting-Vorbereitung testen: Termine der nächsten Tage auflisten; mit Suchwort einen vorbereiten
        if let i = CommandLine.arguments.firstIndex(of: "--meeting-debug") {
            let word = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1].lowercased() : ""
            Task { @MainActor in
                _ = await self.assistant.calendar.requestAccess()
                await self.inbox.controller.reload()
                self.meetingPrep.refresh()
                let all = self.assistant.calendar.meetings(from: Date(), to: Date().addingTimeInterval(3 * 86400))
                print("Calendar events next 3 days: \(all.count), worth preparing: \(self.meetingPrep.meetings.filter { $0.start < Date().addingTimeInterval(3 * 86400) }.count)")
                for m in self.meetingPrep.meetings where m.start < Date().addingTimeInterval(3 * 86400) {
                    print("  \(m.start.formatted(date: .abbreviated, time: .shortened)) · \(m.title) · \(m.attendees.count) attendees · \(m.calendar)")
                }
                if !word.isEmpty, let m = self.meetingPrep.meetings.first(where: { $0.title.lowercased().contains(word) }) {
                    let t0 = Date()
                    let b = await self.meetingPrep.prepare(m)
                    print("Prepared in \(Int(Date().timeIntervalSince(t0))) s: \(b != nil) \(self.meetingPrep.error ?? "") · \(self.meetingPrep.lastCounts)")
                    if let b, i + 2 < CommandLine.arguments.count {
                        try? b.plainText(for: m).appending("\n\nQuellen: " + b.sources.joined(separator: "; "))
                            .write(toFile: CommandLine.arguments[i + 2], atomically: true, encoding: .utf8)
                    }
                }
                exit(0)
            }
        }
        // Frage-Check: Karte als Bilder (Suchen, Antwort) und ein Lauf über die echten Daten (nur Zählungen)
        if let i = CommandLine.arguments.firstIndex(of: "--question-preview"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            let ui = assistant.questionUI
            let s = NSScreen.main?.frame ?? .zero
            let field = CGRect(x: s.midX - 380, y: s.minY + 160, width: 760, height: 36)
            ui.showSearching(question: "Kannst du mir den Link zum Pitchdeck schicken?",
                             steps: [.init(id: "chats", label: "Chats and mails", symbol: "bubble.left.and.bubble.right"),
                                     .init(id: "links", label: "Saved links and memory", symbol: "link"),
                                     .init(id: "files", label: "Files", symbol: "doc.text.magnifyingglass"),
                                     .init(id: "think", label: "Does it answer the question?", symbol: "sparkles")],
                             pid: 0, field: field, caret: nil)
            Task { @MainActor in
                @MainActor func save(_ name: String) {
                    if let img = ui.snapshot(), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                       let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: out + "-" + name + ".png"))
                    }
                }
                try? await Task.sleep(for: .milliseconds(600))
                ui.step("chats", found: 2); ui.step("links", found: 1)
                try? await Task.sleep(for: .milliseconds(500))
                save("searching")
                ui.step("files", found: 0); ui.step("think", found: 1)
                ui.showAnswer(.init(text: "https://docsend.com/view/demo-deck", note: "Lena sent it in the Team chat on Dec 3.",
                                    source: "Chat · Team", open: URL(string: "https://docsend.com/view/demo-deck")),
                              field: field, caret: nil)
                try? await Task.sleep(for: .milliseconds(700))
                save("answer")
                print("Question preview saved")
                exit(0)
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--question-debug"), i + 1 < CommandLine.arguments.count {
            let q = CommandLine.arguments[i + 1]
            Task { @MainActor in
                await self.inbox.controller.reload()
                print("Detected as info question: \(QuestionCheck.question(in: q) != nil)")
                print("Conversations loaded: \(self.inbox.controller.allConversations.count)")
                guard let llm = self.assistant.makeSmartLLM() ?? self.assistant.makeLLM() else { print("No model"); exit(0) }
                let t0 = Date()
                let a = await self.assistant.answerQuestion(q, screen: "", app: "WhatsApp", llm: llm) { id, n in print("  step \(id): \(n)") }
                // Kalenderantworten sind keine Nachrichteninhalte: zur Kontrolle ausgeben
                if let a, a.source.hasPrefix("Calendar") { print("Calendar answer: \(a.text) · \(a.note)") }
                print("Answered: \(a != nil) · source kind: \(a?.source.split(separator: "·").first.map(String.init) ?? "-") · open: \(a?.open != nil) · \(Int(Date().timeIntervalSince(t0) * 1000)) ms · \(self.assistant.questionDebug)")
                exit(0)
            }
        }
        // Kurz nach dem Start einmal laden: so kennt AttachBar die eigenen Signatur-Links (LinkedIn …) auch für
        // Link-Felder in anderen Apps, ohne dass die Nachrichten-Zentrale offen war.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.settings.setupDone else { return }
            if self.settings.prepareReplies { self.inbox.controller.prepareInBackground() } else { self.inbox.controller.refresh() }
        }
        // Antworten auf neue Mails im Hintergrund vorbereiten (alle 3 Minuten nachsehen, je Mail nur einmal schreiben)
        assistant.inboxConversations = { [weak self] in self?.inbox.controller.allConversations ?? [] }
        meetingPrep.conversations = { [weak self] in self?.inbox.controller.allConversations ?? [] }
        meetingPrep.waiting = { [weak self] in self?.inbox.controller.conversations ?? [] }
        meetingPrep.drafts = { [weak self] c in await self?.inbox.controller.drafts(for: c) }
        let appointments = inbox.controller.appointments
        appointments.conversations = { [weak self] in self?.inbox.controller.allConversations ?? [] }
        meetingPrep.appointments = appointments
        appointments.onNew = { [weak self] found in
            Task { await Notifier.shared.appointments(found) }
            self?.meetingPrep.notifyAppointments(found)
        }
        appointments.onPending = { open in Task { await Notifier.shared.appointments(open) } }
        let notifier = Notifier.shared
        notifier.onAdd = { [weak appointments] id in
            appointments.flatMap { c in c.pending.first { $0.id == id }.map(c.add) } ?? false
        }
        notifier.onDismiss = { [weak appointments] id in
            if let c = appointments, let a = c.items.first(where: { $0.id == id }) { c.dismiss(a) }
        }
        notifier.lastError = { [weak appointments] in appointments?.lastError }
        notifier.onOpen = { [weak self] in self?.inbox.show() }
        if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) { notifier.start() }
        // Meeting-Assistentin (Chat mit sich selbst) nur in der einen echten Instanz
        if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) { meetingPrep.start(); appointments.start() }
        assistant.chatPeek = { [weak self] screen, window in
            await self?.inbox.controller.chatPeek(screen: screen, window: window)
        }
        assistant.chatWait = { [weak self] key in await self?.inbox.controller.chatWait(key: key) }
        assistant.chatError = { [weak self] in self?.inbox.controller.lastError }
        assistant.chatFailed = { [weak self] key in self?.inbox.controller.recentlyFailed(key) ?? false }
        // Chats: alle 5 s nachsehen, ob neue Nachrichten da sind, und Antworten schon vorab schreiben
        chatTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.settings.setupDone == true { self?.inbox.controller.prepareChats() } }
        }
        assistant.writeNotes = { [weak self] notes, after, name in
            guard let self else { return [] }
            return try await self.inbox.controller.written(notes, after: after, name: name)
        }
        assistant.mailStyle = { [weak self] in self?.inbox.controller.mailStyle(for: $0) ?? [] }
        assistant.preparedReply = { [weak self] before, after in
            await self?.inbox.controller.preparedReply(before: before, after: after)
        }
        prepareTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.settings.setupDone == true { self?.inbox.controller.prepareInBackground() } }
        }

        registerShortcuts()
        if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) {
            dictation.names = { [weak self] in
                // Teilnehmende von heute: diese Namen fallen am ehesten
                (self?.meetingPrep.meetings(day: 0) ?? []).flatMap { m in m.attendees.map(\.name) }.filter { !$0.isEmpty && !$0.contains("@") }
            }
            dictationObserver = settings.$dictationKey.map { _ in () }.merge(with: settings.$dictationEnabled.map { _ in () }).sink { [weak self] in
                DispatchQueue.main.async { self?.dictation.watchKey() }
            }
            recorder.startWatching()
        }

        // Vervollständigen braucht kurze Reaktionszeit: eigener, schnellerer Takt. Nur in genau einer Instanz:
        // Diagnose- und Vorschauläufe (Argumente mit "--") schreiben nie mit, und eine zweite normale Instanz
        // wartet kurz (die alte beendet sich vielleicht gerade) und beendet sich sonst selbst. Sonst stünden zwei
        // Vorschläge übereinander im Feld.
        if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) {
            Task { @MainActor [weak self] in
                for _ in 0..<20 {
                    if InstanceLock.acquire() {
                        self?.assistantTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                            MainActor.assumeIsolated { self?.assistant.poll() }
                        }
                        self?.assistantTimer?.tolerance = 0.02
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                NSApp.terminate(nil)
            }
        }
        // Icon aktualisieren, sobald das Recht erteilt wurde (ohne Neustart).
        iconTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.statusItem.updateIcon() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        AppWindows.shared.reopen()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) { recorder.autosave() }
        assistant.longMemory.saveNow()
        connector?.stop()
        MessageSources.DB.removeOwnCopies()
    }

    /// Alles, was Dateien, Kalender oder Nachrichten liest und dabei macOS-Dialoge auslösen kann. Beim ersten Start erst
    /// nach der Einrichtung: vorher weiß niemand, wofür die Rechte sind.
    private func startReading() {
        guard !reading else { return }
        reading = true
        if settings.assistantUseMail { MailIndex.shared.warm() }
        if settings.chatsEnabled { MessageSources.warmLinkSearch() }
        indexer.start()
        if settings.assistantEnabled { assistant.requestAccessIfNeeded() }
        assistant.prepareOnDevice()
        // Erkannte Termine melden: macOS fragt genau einmal
        if settings.appointmentDetect, !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) {
            Task { await Notifier.shared.requestAccess() }
        }
    }
    private var reading = false
    private var termSource: DispatchSourceSignal?

    private func setConnector(_ on: Bool) {
        connector?.stop()
        connector = nil
        guard on else { return }
        let tools = connectorTools ?? ConnectorTools(inbox: inbox, memory: assistant.longMemory)
        connectorTools = tools
        connector = ConnectorServer { data in await tools.handle(data) }
        connector?.start()
    }

    /// Schnellauswahl auf das gewählte Kürzel legen (altes Kürzel wird vorher freigegeben).
    /// Alle Werkzeug-Kürzel neu registrieren. Während ein Kürzel aufgenommen wird, sind alle aus.
    private func registerShortcuts() {
        let store = ShortcutStore.shared
        hotKeys.removeAll()   // zuerst freigeben, sonst schlägt dasselbe Kürzel beim Neuanmelden fehl
        guard store.recording == nil, !CommandLine.arguments.contains(where: { $0.hasSuffix("-preview") || $0.hasSuffix("-snapshot") }) else { return }
        for tool in ShortcutTool.allCases {
            if tool == .translate, !settings.translateEnabled { continue }
            if tool == .rewrite, !settings.rewriteEnabled { continue }
            if tool == .dictate, !settings.dictationEnabled { continue }
            guard let s = store.keys[tool] else { continue }
            if let hk = HotKey(keyCode: s.keyCode, modifiers: s.mods, id: tool.hotKeyID, action: { [weak self] in
                MainActor.assumeIsolated { self?.runTool(tool) }
            }) {
                hotKeys[tool] = hk
                store.errors[tool] = nil
            } else {
                store.errors[tool] = "\(s.label) is already used by another app. Click to pick another."
            }
        }
        statusItem.pickerShortcut = store.label(.picker)
    }

    private func runTool(_ tool: ShortcutTool) {
        switch tool {
        case .inbox: inbox.toggle()
        case .meetings: meetingsWindow.toggle()
        case .notes: recorder.toggle()
        case .dictate: dictation.toggle(); return
        case .picker: picker.toggle()
        case .translate: translator.trigger()
        case .rewrite: rewriter.trigger()
        }
        dictation.shortcutPressed()
    }
}


/// Sperrdatei: nur die Instanz, die sie hält, schlägt beim Tippen etwas vor. Das System gibt sie frei,
/// sobald der Prozess endet (auch bei einem Absturz).
enum InstanceLock {
    nonisolated(unsafe) private static var fd: Int32 = -1
    static func acquire() -> Bool {
        if fd >= 0 { return true }
        let dir = AppSettings.supportDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = open(dir.appendingPathComponent("assistant.lock").path, O_CREAT | O_RDWR, 0o644)
        guard f >= 0 else { return true }   // ohne Sperrdatei lieber laufen als gar nicht
        guard flock(f, LOCK_EX | LOCK_NB) == 0 else { close(f); return false }
        fd = f
        return true
    }
}
