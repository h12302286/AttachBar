import SwiftUI
import AppKit
import AttachBarCore

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var indexer: ImageIndexer
    let assistant: AssistantController
    @ObservedObject var assistantState: AssistantState
    @State private var googleKeyDraft = ""
    @State private var hasGoogleKey = AppSettings.shared.googleAPIKey != nil
    @State private var anthropicKeyDraft = ""
    @State private var excludedDraft = AppSettings.shared.assistantExcluded.joined(separator: ", ")
    @State private var apiKeyDraft = ""
    @State private var hasAPIKey = AppSettings.shared.claudeAPIKey != nil
    @State private var spotlight = AppSettings.shared.spotlightEnabled
    @State private var hostBrowsers: [String] = []
    @State private var keywordDrafts: [String: String] = [:]
    @State private var saveMessage: String?
    @State private var launchAtLogin = AppSettings.shared.launchAtLogin
    @State private var trusted = Permissions.isTrusted
    @State private var bridgeCount = ExtensionBridge.shared.connectedBrowserPids.count

    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, v in
                        settings.launchAtLogin = v
                        launchAtLogin = settings.launchAtLogin
                    }
                Toggle("Also paste images as image data", isOn: $settings.pasteImagesAsData)
                Text("Only turn this on if Claude does not accept pasted image files.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Label(trusted ? "Accessibility: granted" : "Accessibility: missing",
                          systemImage: trusted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(trusted ? .green : .orange)
                    Spacer()
                    if !trusted { Button("Grant …") { Permissions.showOnboarding() } }
                }
            }

            Section("Image content") {
                Toggle("Analyze images locally (Apple Vision: objects, text, stickers)", isOn: $settings.visionEnabled)
                Text(indexer.status).font(.caption).foregroundStyle(.secondary)
                Toggle("Also have Claude describe them", isOn: $settings.claudeEnabled)
                    .onChange(of: settings.claudeEnabled) { _, _ in indexer.resetClaude() }
                if settings.claudeEnabled {
                    Text("The newest images (up to 40 per pass) are sent to Anthropic at reduced size. Descriptions are stored locally.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        SecureField(hasAPIKey ? "API key saved" : "Anthropic API key (sk-ant-…)", text: $apiKeyDraft)
                        Button("Save") {
                            settings.claudeAPIKey = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            apiKeyDraft = ""
                            hasAPIKey = settings.claudeAPIKey != nil
                            indexer.resetClaude()
                        }.disabled(apiKeyDraft.isEmpty)
                        if hasAPIKey {
                            Button("Delete") { settings.claudeAPIKey = nil; hasAPIKey = false }
                        }
                    }
                    TextField("Model", text: $settings.claudeModel)
                    if let s = indexer.claudeStatus { Text(s).font(.caption).foregroundStyle(.secondary) }
                }
            }

            Section("Writing assistant") {
                Toggle("Complete words and sentences (in all apps)", isOn: $settings.assistantEnabled)
                    .onChange(of: settings.assistantEnabled) { _, on in if on { assistant.requestAccessIfNeeded() } }
                Text("After a short pause in typing, the continuation appears in gray after the cursor. ⇥ accepts all of it, ⌥→ only the next word, esc hides it. Password fields are never read, text is never stored.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Write with", selection: $settings.assistantProvider) {
                    Text("Google Gemini (AI Studio)").tag("gemini")
                    Text("Google Cloud Vertex AI (uses GCP credits)").tag("vertex")
                    Text("Anthropic Claude").tag("claude")
                    Text("Local only (nothing leaves the Mac)").tag("local")
                }
                .onChange(of: settings.assistantProvider) { _, _ in assistant.resetProvider() }
                if settings.assistantProvider == "gemini" || settings.assistantProvider == "vertex" {
                    HStack {
                        SecureField(hasGoogleKey ? "Google API key saved"
                                    : settings.assistantProvider == "vertex" ? "API key from the Google Cloud Console"
                                    : "Google API key (AI Studio)", text: $googleKeyDraft)
                        Button("Save") {
                            settings.googleAPIKey = googleKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            googleKeyDraft = ""
                            hasGoogleKey = settings.googleAPIKey != nil
                            assistant.resetProvider()
                        }.disabled(googleKeyDraft.isEmpty)
                        if hasGoogleKey { Button("Delete") { settings.googleAPIKey = nil; hasGoogleKey = false } }
                    }
                    TextField("Model", text: $settings.geminiModel)
                    if settings.assistantProvider == "vertex" {
                        Text("Key from Console → APIs & Services → Credentials. The Vertex AI API must be enabled. Billed against your GCP credits.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if settings.assistantProvider == "claude" {
                    HStack {
                        SecureField(hasAPIKey ? "Anthropic API key saved" : "Anthropic API key (sk-ant-…)", text: $anthropicKeyDraft)
                        Button("Save") {
                            settings.claudeAPIKey = anthropicKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            anthropicKeyDraft = ""
                            hasAPIKey = settings.claudeAPIKey != nil
                            assistant.resetProvider()
                        }.disabled(anthropicKeyDraft.isEmpty)
                    }
                    TextField("Model", text: $settings.claudeModel)
                }
                if settings.assistantProvider != "local" {
                    Text("What gets sent: the last sentences before the cursor, the visible text of the current window, and matching context lines (events, reminders, contacts, files, mail, recently viewed windows). Nothing is stored on disk.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Suggest replies when a chat message arrives and the field is empty", isOn: $settings.assistantReplies)
                Toggle("Prepare replies to new mails in the background (reply in Outlook or Mail starts with a draft in your tone)", isOn: $settings.prepareReplies)
                Toggle("Stronger model for replies and tricky sentences (uses a bit more credit)", isOn: $settings.assistantSmart)
                Text("Knowledge for suggestions").font(.caption.weight(.semibold))
                Toggle("Visible text in the current window (chat history, open mail, web page)", isOn: $settings.assistantUseScreen)
                Toggle("Short-term memory: recently viewed windows, pages, copied text, and your own sent messages", isOn: $settings.assistantUseHistory)
                    .onChange(of: settings.assistantUseHistory) { _, on in if !on { assistant.activity.forget() } }
                Text("In memory only, expires after 20 minutes, cleared when the Mac locks. No keystroke logging.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("All open browser tabs (title and address; macOS asks once per browser)", isOn: $settings.assistantUseTabs)
                Toggle("Reminders", isOn: $settings.assistantUseReminders)
                    .onChange(of: settings.assistantUseReminders) { _, on in if on { assistant.requestAccessIfNeeded() } }
                Toggle("Search files (runs in the background)", isOn: $settings.assistantUseFiles)
                HStack {
                    Toggle("Calendar", isOn: $settings.assistantUseCalendar)
                        .onChange(of: settings.assistantUseCalendar) { _, on in if on { assistant.requestAccessIfNeeded() } }
                    if settings.assistantUseCalendar && !assistantState.calendarAccess {
                        Button("Allow access …") { openPrivacy("Privacy_Calendars"); assistant.requestAccessIfNeeded() }
                    }
                }
                HStack {
                    Toggle("Search Apple Mail (runs in the background)", isOn: $settings.assistantUseMail)
                    if settings.assistantUseMail {
                        Button("Full Disk Access …") { openPrivacy("Privacy_AllFiles") }
                    }
                }
                HStack {
                    Toggle("Contacts", isOn: $settings.assistantUseContacts)
                        .onChange(of: settings.assistantUseContacts) { _, on in if on { assistant.requestAccessIfNeeded() } }
                    if settings.assistantUseContacts && !assistantState.contactsAccess {
                        Button("Allow access …") { openPrivacy("Privacy_Contacts"); assistant.requestAccessIfNeeded() }
                    }
                }
                TextField("Never in these apps (bundle IDs)", text: $excludedDraft)
                    .onSubmit {
                        settings.assistantExcluded = excludedDraft.split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    }
                Text("Status: \(assistantState.status)").font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { assistantState.refreshAccess(calendar: assistant.calendar, contacts: assistant.contacts) }

            Section("Memory") {
                MemorySettingsView(memory: assistant.longMemory)
            }
            Section("Quick picker") {
                Picker("Shortcut", selection: $settings.pickerHotkey) {
                    ForEach(HotKeyPreset.all) { Text($0.label).tag($0.id) }
                }
                if let err = settings.hotkeyError {
                    Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                }
                Text("Opens a search window in any app. ↩ inserts the file: in the Open dialog, on web pages via the Chrome extension, otherwise by pasting (⌘V).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Translate") {
                Toggle("Translate selected text with ⌥T (in any app)", isOn: $settings.translateEnabled)
                Picker("Translate into", selection: $settings.translateTarget) {
                    Text("Automatic (your system language)").tag("auto")
                    ForEach(["de", "en", "fr", "es", "it", "nl", "pt", "pl", "tr", "sv"], id: \.self) { code in
                        Text(TranslatePrompt.names[code] ?? code).tag(code)
                    }
                }
                Text("Select a word or text and press ⌥T: best translation in context, alternatives, synonyms and meaning. ⇥ replaces the selection in text fields (otherwise copies), ⌥1 to ⌥3 takes an alternative, esc closes. Text already in your language is translated into English.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Improve writing") {
                Toggle("Improve selected text with ⌥R (in any app)", isOn: $settings.rewriteEnabled)
                Text("Select a sentence, a paragraph or a whole text and press ⌥R: better wording, spelling and grammar fixed, in the same language and tone. Changes are highlighted. ⇥ or ↩ replaces the selection (otherwise copies), ⌥1 keeps your wording and only fixes mistakes, ⌥2 and ⌥3 are a shorter version and one in another tone, esc closes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Chrome extension") {
                Text("Inserts files from the quick picker directly into upload fields on web pages. In Open dialogs, the quick picker selects the file itself.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Chrome extension", value: hostBrowsers.isEmpty ? "no Chromium browser found" : "registered with \(hostBrowsers.joined(separator: ", "))")
                LabeledContent("Active connections", value: bridgeCount == 0 ? "none (is the extension loaded?)" : "\(bridgeCount) \(bridgeCount == 1 ? "browser" : "browsers")")
                HStack {
                    Button("Show extension folder") {
                        NativeHostInstaller.copyExtension()
                        NSWorkspace.shared.activateFileViewerSelecting([NativeHostInstaller.extensionFolder])
                    }
                    Button("Register again") { hostBrowsers = NativeHostInstaller.install() }
                }
                Text("One-time setup: in Chrome, open chrome://extensions, turn on Developer mode, click \"Load unpacked\" and choose this folder.")
                    .font(.caption).foregroundStyle(.secondary)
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
                if let note = settings.rulesNotice {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if let err = settings.rulesError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Button("Save", action: saveKeywords)
                    Button("Open rules.json") { NSWorkspace.shared.open(settings.rulesURL) }
                    Button("Reload") { settings.reloadRulesIfChanged(force: true); keywordDrafts = [:] }
                    Button("Defaults") { try? settings.resetRules(); keywordDrafts = [:] }
                    Spacer()
                    if let saveMessage { Text(saveMessage).font(.caption).foregroundStyle(.secondary) }
                }
                Text("A word matches if it consists of a keyword plus an allowed ending (\(settings.rules.suffixes.filter { !$0.isEmpty }.joined(separator: ", "))). Categories, folders, and file types can be edited directly in rules.json.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 640, height: 760)
        .padding(.vertical, 8)
        .onAppear { hostBrowsers = NativeHostInstaller.install() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            trusted = Permissions.isTrusted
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

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(indexer: ImageIndexer, assistant: AssistantController) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(indexer: indexer, assistant: assistant, assistantState: assistant.state)))
            w.title = "AttachBar Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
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
        Toggle("Show suggestion as gray text right after the cursor (otherwise in a box)", isOn: $settings.assistantInlineGhost)
        ClaudeConnectorRow()
        MailAccountsRow()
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
        TextField("Search memory", text: $query)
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
        Text("Changes to this switch take effect after AttachBar restarts.").font(.caption).foregroundStyle(.secondary)
    }
}

/// Mail (Microsoft 365): Client-ID der eigenen App-Registrierung und angemeldete Konten.
struct MailAccountsRow: View {
    @State private var clientID = GraphMail.clientID
    @State private var accounts = GraphMail.accounts
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        Text("Mail (Microsoft 365) for the Message Center").font(.headline).padding(.top, 6)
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
