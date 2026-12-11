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
    private var hotKey: HotKey?
    private var inboxHotKey: HotKey?
    private var translateHotKey: HotKey?
    private lazy var translator = Translator(assistant: assistant)
    private var translateObserver: AnyCancellable?
    private var rewriteHotKey: HotKey?
    private lazy var rewriter = Rewriter(assistant: assistant)
    private var rewriteObserver: AnyCancellable?
    private lazy var inbox = InboxWindowController(assistant: assistant)
    private var connector: ConnectorServer?
    private var connectorTools: ConnectorTools?
    private var hotkeyObserver: AnyCancellable?
    private var iconTimer: Timer?
    private var assistantTimer: Timer?
    private var prepareTimer: Timer?
    private var chatTimer: Timer?
    private var previewKeep: [AnyObject] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Schlüssel einmal im Hintergrund laden (ein Schlüsselbund-Dialog darf die Oberfläche nicht blockieren)
        DispatchQueue.global(qos: .userInitiated).async { Keychain.warmUp(["google-api-key", "anthropic-api-key"]) }
        statusItem = StatusItemController()
        statusItem.onOpenSettings = { [weak self] in
            guard let self else { return }
            self.settingsWindow.show(indexer: self.indexer, assistant: self.assistant)
        }
        statusItem.onOpenBar = { [weak self] in self?.picker.toggle() }
        statusItem.onOpenInbox = { [weak self] in self?.inbox.show() }
        statusItem.statusProvider = { [weak self] in self?.assistant.state.status ?? "" }

        // Einrichtung: beim ersten Start (oder wenn sie nie abgeschlossen wurde) und über das Menü
        let setup = SetupWindowController.shared.model
        setup.loadConversations = { [weak self] in await self?.inbox.controller.reload().all ?? [] }
        setup.onProviderChange = { [weak self] in self?.assistant.resetProvider() }
        setup.onFinish = { [weak self] in
            guard let self else { return }
            if self.settings.prepareReplies { self.inbox.controller.prepareInBackground() }
        }
        statusItem.onOpenSetup = { SetupWindowController.shared.show(step: .welcome) }
        if !settings.setupDone && !CommandLine.arguments.contains(where: { $0.hasSuffix("-preview") || $0.hasSuffix("-debug") }) {
            settings.hasSeenOnboarding = true
            SetupWindowController.shared.show()
        }

        NativeHostInstaller.install()
        ExtensionBridge.shared.onOpenPicker = { [weak self] in
            guard let self, !self.picker.isVisible else { return }
            self.picker.open()
        }
        ExtensionBridge.shared.start()
        indexer.start()
        assistant.isBlocked = { [weak self] in
            guard let self else { return true }
            return self.picker.isVisible
        }
        if settings.assistantEnabled { assistant.requestAccessIfNeeded() }
        assistant.activity.start()
        assistant.longMemory.start(activity: assistant.activity)

        // Claude-Connector: lokaler Socket für "AttachBar --mcp" (aus der Claude-App)
        if settings.claudeConnector {
            let tools = ConnectorTools(inbox: inbox, memory: assistant.longMemory)
            connectorTools = tools
            connector = ConnectorServer { data in await tools.handle(data) }
            connector?.start()
        }

        // ⌥⌘M öffnet die Nachrichten-Zentrale
        inboxHotKey = HotKey(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(optionKey | cmdKey), id: 2) { [weak self] in
            MainActor.assumeIsolated { self?.inbox.toggle() }
        }
        if CommandLine.arguments.contains("--open-inbox") { inbox.show() }
        // ⌥T übersetzt die Markierung (an- und abschaltbar ohne Neustart)
        translateObserver = settings.$translateEnabled.removeDuplicates().sink { [weak self] on in
            guard let self else { return }
            self.translateHotKey = on ? HotKey(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(optionKey), id: 3) { [weak self] in
                MainActor.assumeIsolated { self?.translator.trigger() }
            } : nil
        }
        // ⌥R formuliert die Markierung besser und prüft die Rechtschreibung
        rewriteObserver = settings.$rewriteEnabled.removeDuplicates().sink { [weak self] on in
            guard let self else { return }
            self.rewriteHotKey = on ? HotKey(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey), id: 4) { [weak self] in
                MainActor.assumeIsolated { self?.rewriter.trigger() }
            } : nil
        }
        if CommandLine.arguments.contains("--replies-debug") {
            // Erfundener Chat: zeigt, ob und warum das Erzeugen von Antworten scheitert
            Task { @MainActor in
                let now = Date()
                let c = Conversation(channel: .whatsapp, chatID: "debug", name: "Sam", isGroup: false, handle: "",
                                     messages: [InboxMessage(id: "1", sender: "Me", text: "kommst du heute noch vorbei?", date: now.addingTimeInterval(-600), isFromMe: true),
                                                InboxMessage(id: "2", sender: "Sam", text: "lass morgen bin grad beschäftigt", date: now, isFromMe: false)],
                                     ownHistory: ["kommst du heute noch vorbei?", "alles klar bis später", "haha ja passt"])
                let tone = ToneProfile.build(from: c.ownHistory)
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
            rewriter.preview(text: text, rect: CGRect(x: s.midX - 250, y: s.midY + 100, width: 500, height: 36), canned: canned)
        }
        // Diagnose: --rewrite-debug "Text" gibt die verbesserte Fassung aus und beendet sich
        if let i = CommandLine.arguments.firstIndex(of: "--rewrite-debug"), i + 1 < CommandLine.arguments.count {
            let text = CommandLine.arguments[i + 1]
            Task { @MainActor in
                guard let llm = self.assistant.makeSmartLLM() ?? self.assistant.makeLLM() else { print("no model"); exit(1) }
                let started = Date()
                let raw = try? await llm.complete(system: RewritePrompt.system(wantsVariants: text.count <= RewritePrompt.variantLimit),
                                                  user: RewritePrompt.user(text: text, app: "Preview"),
                                                  schema: RewritePrompt.schema, maxTokens: RewritePrompt.maxTokens(for: text))
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                if let r = raw.flatMap({ RewritePrompt.parse($0, original: text) }) {
                    print("[\(r.language), \(ms) ms, \(TextDiff.changedWords(old: text, new: r.improved)) changed words]\nIMPROVED:\n\(r.improved)\nCORRECTED:\n\(r.corrected)")
                    for v in r.variants { print("\(v.label.uppercased()):\n\(v.text)") }
                    print("NOTES: \(r.notes.joined(separator: " | "))")
                } else { print("FAILED \(raw ?? "nil")") }
                exit(0)
            }
        }
        if CommandLine.arguments.contains("--translate-preview") {
            let s = NSScreen.main?.frame ?? .zero
            let canned = CommandLine.arguments.contains("--canned") ? TranslationResult(source: "en", target: "de",
                translation: "die Unumkehrbarkeit", alternatives: ["die Irreversibilität", "die Unwiederbringlichkeit"],
                synonyms: ["irreversibility", "permanence", "finality"], meaning: "dass ein Schaden nicht mehr rückgängig zu machen ist",
                example: "The irremediability of the damage made the decision urgent.") : nil
            translator.preview(text: "irremediability", context: "Rank risks by scale, scope and irremediability.",
                               rect: CGRect(x: s.midX - 60, y: s.midY + 100, width: 120, height: 18), canned: canned)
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
                let tone = ToneProfile.build(from: c.ownHistory)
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
                let raw = try? await llm.complete(system: TranslatePrompt.system(native: native, fallback: fallback),
                                                  user: TranslatePrompt.user(text: text, context: context, app: "Preview"),
                                                  schema: TranslatePrompt.schema, maxTokens: TranslatePrompt.isShort(text) ? 400 : 3000)
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                if let t = raw.flatMap({ TranslatePrompt.parse($0, selection: text) }) {
                    print("\(text) [\(t.source)→\(t.target), \(ms) ms]\n  = \(t.translation)\n  alt: \(t.alternatives.joined(separator: " | "))\n  syn: \(t.synonyms.joined(separator: " | "))\n  meaning: \(t.meaning)\n  example: \(t.example)")
                } else { print("\(text): FAILED \(raw ?? "nil")") }
                exit(0)
            }
        }
        // Vorschau der Antwort-Auswahl und des Leuchtens (erfundene Texte, nichts wird eingesetzt)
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
        // Kurz nach dem Start einmal laden: so kennt AttachBar die eigenen Signatur-Links (LinkedIn …) auch für
        // Link-Felder in anderen Apps, ohne dass die Nachrichten-Zentrale offen war.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self else { return }
            if self.settings.prepareReplies { self.inbox.controller.prepareInBackground() } else { self.inbox.controller.refresh() }
        }
        // Antworten auf neue Mails im Hintergrund vorbereiten (alle 3 Minuten nachsehen, je Mail nur einmal schreiben)
        assistant.chatPeek = { [weak self] screen, window in
            await self?.inbox.controller.chatPeek(screen: screen, window: window)
        }
        assistant.chatWait = { [weak self] key in await self?.inbox.controller.chatWait(key: key) }
        assistant.chatError = { [weak self] in self?.inbox.controller.lastError }
        assistant.chatFailed = { [weak self] key in self?.inbox.controller.recentlyFailed(key) ?? false }
        // Chats: alle 5 s nachsehen, ob neue Nachrichten da sind, und Antworten schon vorab schreiben
        chatTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.inbox.controller.prepareChats() }
        }
        assistant.preparedReply = { [weak self] before, after in
            await self?.inbox.controller.preparedReply(before: before, after: after)
        }
        prepareTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.inbox.controller.prepareInBackground() }
        }

        hotkeyObserver = settings.$pickerHotkey.removeDuplicates().sink { [weak self] id in
            self?.registerHotKey(HotKeyPreset.find(id))
        }

        // Vervollständigen braucht kurze Reaktionszeit: eigener, schnellerer Takt.
        assistantTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.assistant.poll() }
        }
        assistantTimer?.tolerance = 0.02
        // Icon aktualisieren, sobald das Recht erteilt wurde (ohne Neustart).
        iconTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.statusItem.updateIcon() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        assistant.longMemory.saveNow()
    }

    /// Schnellauswahl auf das gewählte Kürzel legen (altes Kürzel wird vorher freigegeben).
    private func registerHotKey(_ preset: HotKeyPreset) {
        hotKey = nil
        hotKey = HotKey(keyCode: preset.keyCode, modifiers: preset.modifiers) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.picker.toggle()
            }
        }
        settings.hotkeyError = hotKey == nil ? "\(preset.label) is already in use by another app." : nil
        statusItem.pickerShortcut = preset.label
    }
}
