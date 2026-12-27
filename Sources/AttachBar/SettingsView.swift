import SwiftUI
import AppKit
import AttachBarCore

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, model, writing, voice, shortcuts, knowledge, memory, connections, files
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .model: "AI model"
        case .writing: "Writing"
        case .voice: "Voice & meetings"
        case .shortcuts: "Shortcuts"
        case .knowledge: "Knowledge"
        case .memory: "Memory"
        case .connections: "Connections"
        case .files: "Files & images"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .model: "cpu.fill"
        case .writing: "text.cursor"
        case .voice: "mic.fill"
        case .shortcuts: "command"
        case .knowledge: "books.vertical.fill"
        case .memory: "brain.head.profile"
        case .connections: "link"
        case .files: "folder.fill"
        }
    }
    var color: Color {
        switch self {
        case .general: .gray
        case .model: .purple
        case .writing: .blue
        case .voice: .red
        case .shortcuts: .indigo
        case .knowledge: .orange
        case .memory: .pink
        case .connections: .green
        case .files: .teal
        }
    }
    var subtitle: String {
        switch self {
        case .general: "Startup, pause and the permissions AttachBar needs."
        case .model: "Which AI writes your suggestions, and what is sent to it."
        case .writing: "Mail replies in your tone and completion while you type."
        case .voice: "Speak instead of typing, and get notes from your calls."
        case .shortcuts: "Your own shortcut for every tool."
        case .knowledge: "What AttachBar may look at to make suggestions fit."
        case .memory: "What is remembered on this Mac, and for how long."
        case .connections: "Claude app and Microsoft 365 mail."
        case .files: "Image analysis, folders and keywords for the quick picker."
        }
    }
}

/// Farbiges Symbol wie in den Systemeinstellungen.
struct PageIcon: View {
    let page: SettingsPage
    var size: CGFloat = 20
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(page.color.gradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: page.symbol).font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white))
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var page: SettingsPage = .general
}

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var keys = ShortcutStore.shared
    @ObservedObject var indexer: ImageIndexer
    let assistant: AssistantController
    @ObservedObject var assistantState: AssistantState
    @ObservedObject var nav: SettingsNavigation
    @State private var googleKeyDraft = ""
    @State private var hasGoogleKey = AppSettings.shared.googleAPIKey != nil
    @State private var anthropicKeyDraft = ""
    @State private var excludedDraft = AppSettings.shared.assistantExcluded.joined(separator: ", ")
    @State private var apiKeyDraft = ""
    @State private var hasAPIKey = AppSettings.shared.claudeAPIKey != nil
    @State private var spotlight = AppSettings.shared.spotlightEnabled
    @State private var keywordDrafts: [String: String] = [:]
    @State private var saveMessage: String?
    @State private var launchAtLogin = AppSettings.shared.launchAtLogin
    @State private var trusted = Permissions.isTrusted
    @State private var diskAccess = false

    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { nav.page }, set: { if let p = $0 { nav.page = p } })) {
                ForEach(SettingsPage.allCases) { page in
                    Label { Text(page.title) } icon: { PageIcon(page: page) }
                        .padding(.vertical, 2)
                        .tag(page)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop(side: true).ignoresSafeArea())
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Form {
                Section {
                    HStack(spacing: 12) {
                        PageIcon(page: nav.page, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(nav.page.title).font(.title2.weight(.semibold))
                            Text(nav.page.subtitle).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                page(nav.page)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Backdrop().ignoresSafeArea())
            .id(nav.page)
            .navigationTitle(nav.page.title)
        }
        .frame(minWidth: 780, idealWidth: 780, minHeight: 560, idealHeight: 620)
        .tint(Look.violet)
        .onAppear {
            assistantState.refreshAccess(calendar: assistant.calendar, contacts: assistant.contacts)
            refreshPermissions()
            // Schlüssel werden beim Start im Hintergrund geladen: Stand beim Öffnen neu lesen
            hasGoogleKey = settings.googleAPIKey != nil
            hasAPIKey = settings.claudeAPIKey != nil
        }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didUnlock)) { _ in
            hasGoogleKey = settings.googleAPIKey != nil
            hasAPIKey = settings.claudeAPIKey != nil
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in refreshPermissions() }
    }

    private func refreshPermissions() {
        trusted = Permissions.isTrusted
        diskAccess = AppleMail.access() == .ok || MessageSources.access(MessageSources.iMessageDB) == .ok || MessageSources.access(MessageSources.whatsAppDB) == .ok
    }

    @ViewBuilder private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .general: generalPage
        case .model: modelPage
        case .writing: writingPage
        case .voice: VoiceSettingsView(settings: settings)
        case .shortcuts: shortcutsPage
        case .knowledge: knowledgePage
        case .memory: Section { MemorySettingsView(memory: assistant.longMemory) }
        case .connections: connectionsPage
        case .files: filesPage
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func permissionRow(_ title: String, _ detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                caption(detail)
            }
            Spacer()
            if !granted { Button("Allow …", action: action) }
        }
    }

    // MARK: Pages

    @ViewBuilder private var generalPage: some View {
        Section {
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, v in
                    settings.launchAtLogin = v
                    launchAtLogin = settings.launchAtLogin
                }
            Toggle("Pause AttachBar", isOn: $settings.isPaused)
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Hide windows when I switch to another app", isOn: $settings.windowsStepAside)
                caption("Meetings and Message Center step aside. Click AttachBar in the Dock to bring them back.")
            }
        }
        Section("Permissions") {
            permissionRow("Accessibility", "Needed to see text fields and insert suggestions.", granted: trusted) { Permissions.showOnboarding() }
            permissionRow("Full Disk Access", settings.chatsEnabled ? "Reads Apple Mail, WhatsApp and Messages for replies in your tone." : "Reads Apple Mail for replies in your tone.", granted: diskAccess) { openPrivacy("Privacy_AllFiles") }
            permissionRow("Calendar", "Suggested times are really free.", granted: assistantState.calendarAccess) {
                openPrivacy("Privacy_Calendars"); assistant.requestAccessIfNeeded()
            }
            permissionRow("Contacts", "Names, addresses and birthdays.", granted: assistantState.contactsAccess) {
                openPrivacy("Privacy_Contacts"); assistant.requestAccessIfNeeded()
            }
        }
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Setup")
                    caption("Walk through permissions, the AI model and learning your style again.")
                }
                Spacer()
                Button("Run setup again …") { SetupWindowController.shared.show(step: .welcome) }
            }
        }
    }

    @ViewBuilder private var modelPage: some View {
        Section {
            Picker("Write with", selection: $settings.assistantProvider) {
                Text("Apple Intelligence (free, on this Mac)").tag("apple")
                Text("Google Gemini (AI Studio)").tag("gemini")
                Text("Google Cloud Vertex AI").tag("vertex")
                Text("Anthropic Claude").tag("claude")
                Text("Local only (nothing leaves the Mac)").tag("local")
            }
            .onChange(of: settings.assistantProvider) { _, _ in assistant.resetProvider() }
            if settings.assistantProvider == "gemini" || settings.assistantProvider == "vertex" {
                KeyField(title: settings.assistantProvider == "vertex" ? "Google Cloud API key" : "Google AI Studio API key",
                         placeholder: "Paste your key", saved: $hasGoogleKey, draft: $googleKeyDraft,
                         save: { settings.googleAPIKey = $0; assistant.resetProvider() },
                         delete: { settings.googleAPIKey = nil; assistant.resetProvider() })
                TextField("Model", text: $settings.geminiModel)
                if settings.assistantProvider == "vertex" {
                    caption("Key from Console → APIs & Services → Credentials. The Vertex AI API must be enabled. Billed against your GCP credits.")
                }
            }
            if settings.assistantProvider == "claude" {
                KeyField(title: "Anthropic API key", placeholder: "sk-ant-…", saved: $hasAPIKey, draft: $anthropicKeyDraft,
                         save: { settings.claudeAPIKey = $0; assistant.resetProvider() },
                         delete: { settings.claudeAPIKey = nil; assistant.resetProvider() })
                TextField("Model", text: $settings.claudeModel)
            }
            if settings.assistantProvider == "apple" {
                caption(AppleIntelligence.isAvailable
                        ? "Runs on your Mac with Apple's own model: free, no key, nothing leaves the Mac. Gemini or Claude write better replies if you add a key later."
                        : "Apple Intelligence isn't ready on this Mac. Turn it on in System Settings → Apple Intelligence & Siri, or choose Gemini (free tier).")
            } else if settings.assistantProvider != "local" {
                caption("Without a key, AttachBar falls back to Apple Intelligence on this Mac.")
            }
            Toggle("Stronger model for replies and tricky sentences (uses a bit more credit)", isOn: $settings.assistantSmart)
            LabeledContent("Status", value: assistantState.status)
        }
        if settings.assistantProvider != "local" && settings.assistantProvider != "apple" {
            Section("What gets sent") {
                caption("The last sentences before the cursor, the visible text of the current window, and matching context lines (events, reminders, contacts, files, mail, recently viewed windows). With dictation or meeting notes: the recognized text, never the audio. Nothing is stored on disk by AttachBar for this.")
            }
        }
    }

    @ViewBuilder private var writingPage: some View {
        Section("Completion") {
            Toggle("Complete words and sentences in all apps", isOn: $settings.assistantEnabled)
                .onChange(of: settings.assistantEnabled) { _, on in if on { assistant.requestAccessIfNeeded() } }
            caption("After a short pause in typing, the continuation appears in gray after the cursor. ⇥ accepts all of it, ⌥→ only the next word, esc hides it. Password fields are never read, text is never stored.")
            Toggle("Show the suggestion right after the cursor (otherwise in a small box)", isOn: $settings.assistantInlineGhost)
            TextField("Never in these apps (bundle IDs, comma-separated)", text: $excludedDraft)
                .onSubmit {
                    settings.assistantExcluded = excludedDraft.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }
        }
        Section("Mail") {
            Toggle("Suggest three replies when you answer a mail", isOn: $settings.assistantReplies)
            caption("In Outlook, Apple Mail, Spark, Superhuman, Mimestream and Gmail. ↑↓ to choose, ↩ or ⇥ to insert, esc to dismiss. Or type a few keywords and press \(rewriteKey): AttachBar writes the finished mail from them.")
            Toggle("Prepare replies to new mails in the background", isOn: $settings.prepareReplies)
            caption("Replying in Outlook or Mail then starts with a draft in your tone.")
            Toggle("Spot appointments you agreed on and suggest them for your calendar", isOn: $settings.appointmentDetect)
            TargetCalendarPicker(calendar: assistant.calendar)
            caption("You get a notification on this Mac with “Add to calendar”. Nothing is added without your OK: confirm there, in the Message Center or reply “ja” to your WhatsApp assistant.")
            NotificationHint()
        }
        Section("Chats (optional)") {
            Toggle("Also help in WhatsApp and Messages", isOn: $settings.chatsEnabled)
            caption("Off by default. When on, AttachBar reads these chats on this Mac, shows three replies above the empty field and lists open chats in the Message Center.")
            if settings.chatsEnabled {
                Toggle("Before you ask a question in a chat, check whether the answer is already on your Mac", isOn: $settings.questionCheck)
                caption("Only real questions for information (a link, a file, a date, a number), not small talk. Searches chats, mails, saved links, memory and files.")
            }
        }
    }

    private var rewriteKey: String { let k = ShortcutStore.shared.label(.rewrite); return k.isEmpty ? "the Improve shortcut" : k }

    @ViewBuilder private var shortcutsPage: some View {
        Section("Shortcuts") {
            ForEach(ShortcutTool.allCases) { tool in
                LabeledContent {
                    ShortcutField(tool: tool)
                } label: {
                    Label(tool.title, systemImage: tool.symbol)
                }
                if let err = keys.errors[tool] {
                    Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                }
            }
            HStack {
                caption("Click a shortcut, then press the new keys. esc cancels, ⌫ removes it.")
                Spacer()
                Button("Reset") { keys.resetAll() }.controlSize(.small)
            }
        }
        Section("Quick picker") {
            caption("Opens a search window in any app. ↩ inserts the file: in the Open dialog, otherwise by pasting (⌘V).")
        }
        Section("Translate") {
            Toggle("Translate selected text with the shortcut", isOn: $settings.translateEnabled)
            Picker("Translate into", selection: $settings.translateTarget) {
                Text("Automatic (your system language)").tag("auto")
                ForEach(TranslatePrompt.choices(first: ["de", "en"]), id: \.self) { code in
                    Text(TranslatePrompt.names[code] ?? code).tag(code)
                }
            }
            TranslationHint(settings: settings)
            caption("Best translation in context, alternatives, synonyms and meaning. ⇥ replaces the selection in text fields (otherwise copies), ⌥1 to ⌥3 takes an alternative. Text already in your language is translated into English. Click the languages in the card to choose others.")
        }
        Section("Improve writing") {
            Toggle("Improve selected text with the shortcut", isOn: $settings.rewriteEnabled)
            caption("Better wording, spelling and grammar fixed, in the same language and tone. Changes are highlighted. ↑↓ to choose, ↩ or ⇥ replaces the selection, ⌥1 only fixes mistakes, ⌥2 and ⌥3 are a shorter version and one in another tone.")
        }
        Section("Always available") {
            LabeledContent("Message Center", value: "⌥⌘M")
            LabeledContent("Accept a completion", value: "⇥")
            LabeledContent("Accept the next word", value: "⌥→")
        }
    }

    @ViewBuilder private var knowledgePage: some View {
        Section("On screen and recently seen") {
            Toggle("Visible text in the current window (chat history, open mail, web page)", isOn: $settings.assistantUseScreen)
            Toggle("Short-term memory: recently viewed windows, pages, copied text and your own sent messages", isOn: $settings.assistantUseHistory)
                .onChange(of: settings.assistantUseHistory) { _, on in if !on { assistant.activity.forget() } }
            caption("In memory only, expires after 20 minutes, cleared when the Mac locks. No keystroke logging.")
            Toggle("All open browser tabs (title and address; macOS asks once per browser)", isOn: $settings.assistantUseTabs)
        }
        Section("Your data on this Mac") {
            HStack {
                Toggle("Calendar", isOn: $settings.assistantUseCalendar)
                    .onChange(of: settings.assistantUseCalendar) { _, on in if on { assistant.requestAccessIfNeeded() } }
                if settings.assistantUseCalendar && !assistantState.calendarAccess {
                    Button("Allow access …") { openPrivacy("Privacy_Calendars"); assistant.requestAccessIfNeeded() }
                }
            }
            HStack {
                Toggle("Contacts", isOn: $settings.assistantUseContacts)
                    .onChange(of: settings.assistantUseContacts) { _, on in if on { assistant.requestAccessIfNeeded() } }
                if settings.assistantUseContacts && !assistantState.contactsAccess {
                    Button("Allow access …") { openPrivacy("Privacy_Contacts"); assistant.requestAccessIfNeeded() }
                }
            }
            Toggle("Reminders", isOn: $settings.assistantUseReminders)
                .onChange(of: settings.assistantUseReminders) { _, on in if on { assistant.requestAccessIfNeeded() } }
            Toggle("Search files (runs in the background)", isOn: $settings.assistantUseFiles)
            HStack {
                Toggle("Search Apple Mail (runs in the background)", isOn: $settings.assistantUseMail)
                if settings.assistantUseMail && !diskAccess {
                    Button("Full Disk Access …") { openPrivacy("Privacy_AllFiles") }
                }
            }
        }
    }

    @ViewBuilder private var connectionsPage: some View {
        Section("Claude app") { ClaudeConnectorRow() }
        Section("Mail (Microsoft 365)") { MailAccountsRow() }
    }

    @ViewBuilder private var filesPage: some View {
        Section("Image content") {
            Toggle("Analyze images locally (Apple Vision: objects, text, stickers)", isOn: $settings.visionEnabled)
            caption(indexer.status)
            Toggle("Also have Claude describe them", isOn: $settings.claudeEnabled)
                .onChange(of: settings.claudeEnabled) { _, _ in indexer.resetClaude() }
            if settings.claudeEnabled {
                caption("The newest images (up to 40 per pass) are sent to Anthropic at reduced size. Descriptions are stored locally.")
                KeyField(title: "Anthropic API key", placeholder: "sk-ant-…", saved: $hasAPIKey, draft: $apiKeyDraft,
                         save: { settings.claudeAPIKey = $0; indexer.resetClaude() },
                         delete: { settings.claudeAPIKey = nil })
                TextField("Model", text: $settings.claudeModel)
                if let s = indexer.claudeStatus { caption(s) }
            }
            Toggle("Also paste images as image data", isOn: $settings.pasteImagesAsData)
            caption("Only turn this on if an app does not accept pasted image files.")
        }
        Section("Folders") {
            Toggle("Search the whole Mac with Spotlight (last \(settings.rules.spotlight.days) days)", isOn: $spotlight)
                .onChange(of: spotlight) { _, v in settings.spotlightEnabled = v }
            LabeledContent("Screenshots", value: settings.folders.screenshots.path)
            LabeledContent("Downloads", value: settings.folders.downloads.path)
            HStack {
                LabeledContent("Pinned", value: settings.pinnedFolder?.path ?? "none")
                Button("Choose …", action: choosePinned)
                if settings.pinnedFolder != nil {
                    Button("Remove") { settings.pinnedFolder = nil }
                }
            }
        }
        Section("Keywords (comma-separated)") {
            ForEach(settings.rules.categories) { cat in
                TextField(cat.title, text: binding(for: cat))
            }
            if let note = settings.rulesNotice { caption(note) }
            if let err = settings.rulesError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Save", action: saveKeywords)
                Button("Open rules.json") { NSWorkspace.shared.open(settings.rulesURL) }
                Button("Reload") { settings.reloadRulesIfChanged(force: true); keywordDrafts = [:] }
                Button("Defaults") { try? settings.resetRules(); keywordDrafts = [:] }
                Spacer()
                if let saveMessage { caption(saveMessage) }
            }
            caption("A word matches if it consists of a keyword plus an allowed ending (\(settings.rules.suffixes.filter { !$0.isEmpty }.joined(separator: ", "))). Categories, folders and file types can be edited directly in rules.json.")
        }
    }

    private func binding(for cat: RulesConfig.Category) -> Binding<String> {
        Binding(
            get: { keywordDrafts[cat.id] ?? cat.keywords.joined(separator: ", ") },
            set: { keywordDrafts[cat.id] = $0 }
        )
    }

    private func saveKeywords() {
        var rules = settings.rules
        for i in rules.categories.indices {
            if let draft = keywordDrafts[rules.categories[i].id] {
                rules.categories[i].keywords = draft.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        }
        do {
            try settings.saveRules(rules)
            keywordDrafts = [:]
            saveMessage = "Saved"
        } catch {
            saveMessage = "Error: \(error.localizedDescription)"
        }
    }

    private func choosePinned() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Pin"
        if panel.runModal() == .OK, let url = panel.url { settings.pinnedFolder = url }
    }
}

/// API-Schlüssel: zeigt klar, ob einer im Schlüsselbund liegt; der Wert selbst wird nie angezeigt.
struct KeyField: View {
    let title: String
    let placeholder: String
    @Binding var saved: Bool
    @Binding var draft: String
    let save: (String) -> Void
    let delete: () -> Void
    @State private var replacing = false

    var body: some View {
        LabeledContent(title) {
            if Keychain.isLocked && !replacing {
                HStack(spacing: 8) {
                    Label("Keychain access needed", systemImage: "lock.fill").foregroundStyle(.orange).font(.callout)
                    Button("Allow …") { Keychain.unlock(asked: true) }
                }
            } else if saved && !replacing {
                HStack(spacing: 8) {
                    Label(Keychain.isInKeychain ? "Saved in Keychain" : "Saved in a private file", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green).font(.callout)
                    Button("Replace") { replacing = true }
                    Button("Delete", role: .destructive) { delete(); saved = false }
                }
            } else {
                HStack(spacing: 8) {
                    SecureField(placeholder, text: $draft)
                        .labelsHidden()
                        .frame(maxWidth: 260)
                        .onSubmit(commit)
                    Button("Save", action: commit).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if replacing { Button("Cancel") { replacing = false; draft = "" } }
                }
            }
        }
    }

    private func commit() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        save(key)
        draft = ""
        saved = true
        replacing = false
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    let nav = SettingsNavigation()

    func show(indexer: ImageIndexer, assistant: AssistantController, page: SettingsPage? = nil, activate: Bool = true) {
        if let page { nav.page = page }
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(indexer: indexer, assistant: assistant,
                                                                  assistantState: assistant.state, nav: nav))
            let w = EscClosingWindow(contentViewController: host)
            w.title = "AttachBar Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.setContentSize(NSSize(width: 780, height: 620))
            w.isReleasedWhenClosed = false
            w.center()
            w.setFrameAutosaveName("AttachBarSettings")
            window = w
        }
        if activate {
            if let window { AppWindows.shared.present(window, stepsAside: false) }
        } else {
            window?.orderBack(nil)
        }
    }

    var windowNumber: Int? { window?.windowNumber }
}


/// Das Gedächtnis einsehen und kontrollieren: was gespeichert ist, wie lange, einzeln oder ganz löschen.
struct MemorySettingsView: View {
    @ObservedObject var memory: MemoryController
    @ObservedObject private var settings = AppSettings.shared
    @State private var query = ""
    @State private var confirmForget = false

    private var filtered: [MemoryItem] {
        let items = memory.store.items.sorted { $0.lastSeen > $1.lastSeen }
        guard !query.isEmpty else { return Array(items.prefix(60)) }
        let q = query.lowercased()
        return Array(items.filter { ($0.text + " " + $0.source + " " + $0.url).lowercased().contains(q) }.prefix(60))
    }

    var body: some View {
        Toggle("Long-term memory: remember links, your own messages, accepted suggestions, and facts", isOn: $settings.assistantUseMemory)
        Text("Stored only on this Mac, encrypted (AES-256). Each request sends only the few matching entries to the language model. Private windows, sign-in and search pages, password fields, and excluded apps are never stored.")
            .font(.caption).foregroundStyle(.secondary)
        Picker("Forget after", selection: $settings.memoryRetentionDays) {
            Text("30 days").tag(30)
            Text("90 days").tag(90)
            Text("1 year").tag(365)
        }
        .onChange(of: settings.memoryRetentionDays) { _, d in memory.setRetention(d) }
        Toggle("Extract facts from pages you read (Apple on-device model: \(memory.onDeviceModel))", isOn: $settings.memoryFacts)
        let counts = Dictionary(grouping: memory.store.items, by: \.kind).mapValues(\.count)
        Text("\(memory.store.items.count) entries: " + MemoryItem.Kind.allCases.map { "\(counts[$0] ?? 0) \($0.label)" }.joined(separator: ", "))
            .font(.caption)
        TextField("Search memory", text: $query, prompt: Text("Links, facts, messages …"))
        ForEach(filtered) { item in
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.text).lineLimit(2)
                    Text("\(item.kind.label) · \(item.source) · \(item.lastSeen.formatted(date: .abbreviated, time: .shortened))\(item.used > 0 ? " · used \(item.used)×" : "")")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { memory.remove(item.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Forget this entry")
            }
        }
        Button("Forget everything …", role: .destructive) { confirmForget = true }
            .confirmationDialog("Delete the entire memory? This cannot be undone.", isPresented: $confirmForget) {
                Button("Delete everything", role: .destructive) { memory.forgetAll() }
            }
    }
}

/// Claude-Connector: an/aus und Eintrag in der Claude-App.
struct ClaudeConnectorRow: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var connected = ClaudeDesktopConfig.isConnected
    @State private var message = ""

    var body: some View {
        Toggle("Claude connector: your Claude app can read open messages, tone profiles, and memory, and send replies (with 5 s to undo)", isOn: $settings.claudeConnector)
        HStack {
            Button(connected ? "Disconnect from the Claude app" : "Connect to the Claude app") {
                do {
                    try ClaudeDesktopConfig.set(connected: !connected)
                    connected = ClaudeDesktopConfig.isConnected
                    message = connected ? "Connected. Quit and reopen the Claude app, then \"attachbar\" appears under Connectors."
                                        : "Disconnected. Restart the Claude app."
                } catch {
                    message = "\(error)"
                }
            }
            .disabled(!settings.claudeConnector)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        Text("Only turn this on if you use it: while it is on, programs on this Mac can ask AttachBar for your mails and chats.").font(.caption).foregroundStyle(.secondary)
    }
}

/// Mail (Microsoft 365): Client-ID der eigenen App-Registrierung und angemeldete Konten.
struct MailAccountsRow: View {
    @State private var clientID = GraphMail.clientID
    @State private var accounts = GraphMail.accounts
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        TextField("Application (client) ID from the app registration", text: $clientID)
            .onSubmit { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespaces), forKey: "graphClientID") }
            .onChange(of: clientID) { _, v in UserDefaults.standard.set(v.trimmingCharacters(in: .whitespaces), forKey: "graphClientID") }
        ForEach(accounts, id: \.email) { a in
            HStack {
                Image(systemName: "envelope.fill").foregroundStyle(.orange)
                Text(a.email)
                Spacer()
                Button("Sign out") { GraphMail.remove(a.email); accounts = GraphMail.accounts }
            }
        }
        HStack {
            Button(busy ? "Waiting for sign-in in the browser …" : "Add mail account") {
                busy = true
                message = ""
                Task {
                    do {
                        let a = try await GraphMail.shared.signIn()
                        message = "\(a.email) is connected."
                    } catch {
                        message = "\(error)"
                    }
                    accounts = GraphMail.accounts
                    busy = false
                }
            }
            .disabled(busy || clientID.trimmingCharacters(in: .whitespaces).isEmpty)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        Text("Reads the Focused Inbox and Sent Items from the last few days. Only what you send from the Message Center is sent. You stay signed in until you sign out.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Kalender, in den AttachBar Termine einträgt (erkannte Termine, WhatsApp-Assistentin).
struct TargetCalendarPicker: View {
    let calendar: CalendarSource
    @AppStorage("targetCalendarID") private var target = ""

    var body: some View {
        let list = calendar.writableCalendars().filter { c in
            !["birthdays", "geburtstage", "holidays", "feiertage"].contains { c.title.lowercased().contains($0) }
        }
        Picker("Add appointments to", selection: $target) {
            Text("Automatic: university account, else iCloud").tag("")
            ForEach(list, id: \.id) { c in
                Text(c.kind == "Exchange" ? "\(c.title) · Outlook (\(c.account))" : "\(c.title) · \(c.account == "Default" ? "On my Mac" : c.account)").tag(c.id)
            }
        }
        .onChange(of: target) { _, _ in _ = calendar.moveAttachBarEvents() }
    }
}

/// Sind Mitteilungen ausgeschaltet, kommt ein erkannter Termin wieder unbemerkt an: das hier zeigen.
private struct NotificationHint: View {
    @State private var denied = false
    var body: some View {
        Group {
            if denied {
                HStack {
                    Label("Notifications are off for AttachBar.", systemImage: "bell.slash").font(.system(size: 12)).foregroundStyle(.orange)
                    Spacer()
                    Button("Open System Settings") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(u) }
                    }
                }
            }
        }
        .task { denied = await Notifier.shared.access() == .denied }
    }
}

/// Ohne Cloud-Schlüssel: übersetzt Apples Übersetzer, oder fehlen die Sprachen noch?
private struct TranslationHint: View {
    @ObservedObject var settings: AppSettings
    @State private var missing = false
    var body: some View {
        Group {
            if missing {
                Text("For fast offline translation, download the languages in System Settings → General → Language & Region → Translation Languages.")
                    .font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: settings.translateTarget + settings.assistantProvider) {
            guard ["apple", "local"].contains(settings.assistantProvider) else { missing = false; return }
            let (native, fallback) = TranslatePrompt.languages(setting: settings.translateTarget, preferred: Locale.preferredLanguages)
            missing = await SystemTranslator.shared.state(from: fallback, to: native) == .needsDownload
        }
    }
}
