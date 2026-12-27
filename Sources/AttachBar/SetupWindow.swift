import AppKit
import SwiftUI
import EventKit
import Contacts
import AttachBarCore

/// Einrichtung beim ersten Start: Willkommen, Rechte (live geprüft), KI-Anbieter, eigenen Schreibstil lernen,
/// Tastenkürzel. Lässt sich jederzeit über das Menü wieder öffnen.
@MainActor
final class SetupController: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, permissions, model, connect, learn, done }
    enum Learn: Equatable { case idle, running(String), finished(StyleSummary), failed(String) }

    @Published var step = Step.welcome
    @Published var accessibility = false
    @Published var diskAccess = false
    @Published var hasMessageDBs = false
    @Published var calendar = false
    @Published var contacts = false
    @Published var notifications = false
    /// Konten, aus denen die Kalender-App Termine hat (iCloud, Google, Exchange …), nur lokal angezeigt.
    @Published var calendarAccounts: [String] = []
    @Published var keyDraft = ""
    @Published var hasKey = false
    @Published var learn = Learn.idle
    @Published var launchAtLogin = AppSettings.shared.launchAtLogin
    let settings = AppSettings.shared

    /// Liest alle Chats und Mails (wie die Nachrichten-Zentrale); von der App gesetzt.
    var loadConversations: () async -> [Conversation] = { [] }
    var onFinish: () -> Void = {}
    var onProviderChange: () -> Void = {}
    private var timer: Timer?

    func startWatching() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
    func stopWatching() { timer?.invalidate(); timer = nil }

    func refresh() {
        accessibility = Permissions.isTrusted
        let im = MessageSources.access(MessageSources.iMessageDB), wa = MessageSources.access(MessageSources.whatsAppDB)
        let mail = AppleMail.access()
        hasMessageDBs = mail != .missing || (settings.chatsEnabled && (im != .missing || wa != .missing))
        // Ein Recht für alles: Lässt sich eine der Quellen lesen, ist es erteilt
        diskAccess = mail == .ok || im == .ok || wa == .ok
        calendar = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        contacts = CNContactStore.authorizationStatus(for: .contacts) == .authorized
        Task { let ok = await Notifier.shared.access() == .granted; if ok != notifications { notifications = ok } }
        if calendar, step == .connect {
            let names = Set(EKEventStore().calendars(for: .event).compactMap { c -> String? in
                guard let s = c.source, s.sourceType != .birthdays, s.sourceType != .subscribed else { return nil }
                return s.sourceType == .local ? "On my Mac" : s.title
            })
            calendarAccounts = names.sorted()
        }
        hasKey = keyIsSet
    }

    var keyIsSet: Bool {
        switch settings.assistantProvider {
        case "claude": return !(settings.claudeAPIKey ?? "").isEmpty
        case "gemini", "vertex": return !(settings.googleAPIKey ?? "").isEmpty
        default: return true
        }
    }

    func saveKey() {
        let k = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        if settings.assistantProvider == "claude" { settings.claudeAPIKey = k } else { settings.googleAPIKey = k }
        keyDraft = ""
        hasKey = keyIsSet
        onProviderChange()
    }

    func requestCalendar() {
        let store = EKEventStore()
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            Task { _ = try? await store.requestFullAccessToEvents(); refresh() }
        } else { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") }
    }

    func requestNotifications() {
        Task {
            if await Notifier.shared.access() == .denied { open("x-apple.systempreferences:com.apple.Notifications-Settings.extension") }
            else { await Notifier.shared.requestAccess(); refresh() }
        }
    }

    func requestContacts() {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            CNContactStore().requestAccess(for: .contacts) { _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.refresh() } }
            }
        } else { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") }
    }

    func open(_ url: String) { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }

    /// Liest die eigenen Nachrichten und fasst den Schreibstil zusammen (alles auf dem Mac).
    func startLearning() {
        guard learn == .idle || { if case .failed = learn { return true }; return false }() else { return }
        withAnimation { learn = .running("Reading your sent mails…") }
        Task {
            let all = await loadConversations()
            withAnimation { learn = .running("Learning how you write…") }
            let summary = await Task.detached(priority: .userInitiated) { () -> StyleSummary in
                let own = all.flatMap(\.ownHistory)
                return StyleSummary.make(own: own, perConversation: all.map(\.ownHistory.count),
                                         profile: ToneProfile.build(from: own))
            }.value
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { learn = .finished(summary) }
        }
    }

    func next() {
        guard let n = Step(rawValue: step.rawValue + 1) else { finish(); return }
        withAnimation(.easeInOut(duration: 0.25)) { step = n }
        if n == .connect { refresh() }
        if n == .learn { startLearning() }
    }
    func back() {
        guard let p = Step(rawValue: step.rawValue - 1) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { step = p }
    }
    func finish() {
        settings.setupDone = true
        if launchAtLogin != settings.launchAtLogin { settings.launchAtLogin = launchAtLogin }
        onFinish()
    }
}

@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    static let shared = SetupWindowController()
    let model = SetupController()
    private var window: NSWindow?

    func show(step: SetupController.Step? = nil) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SetupView(model: model)))
            w.title = "Welcome to AttachBar"
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
            let finish = model.onFinish
            model.onFinish = { [weak self] in finish(); self?.window?.close() }
        }
        if let step { model.step = step }
        model.startWatching()
        if let window { AppWindows.shared.present(window, stepsAside: false) }
    }

    func windowWillClose(_ notification: Notification) { model.stopWatching() }

    /// Diagnose: Fenster hinter allen anderen zeigen, ohne den Fokus zu nehmen (für Bildschirmfotos).
    func showBehind(step: SetupController.Step) {
        show(step: step)
        NSApp.deactivate()
        window?.orderBack(nil)
    }
}

// MARK: Ansicht

struct SetupView: View {
    @ObservedObject var model: SetupController

    var body: some View {
        VStack(spacing: 0) {
            dots.padding(.top, 22)
            Group {
                switch model.step {
                case .welcome: welcome
                case .permissions: permissions
                case .model: provider
                case .connect: connect
                case .learn: learnStep
                case .done: done
                }
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            .id(model.step)
            footer.padding(.horizontal, 28).padding(.bottom, 22)
        }
        .frame(width: 620, height: 600)
        .background(Backdrop().ignoresSafeArea())
        .tint(Look.violet)
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(SetupController.Step.allCases, id: \.self) { s in
                Capsule()
                    .fill(s == model.step ? AnyShapeStyle(LinearGradient(colors: Array(Glow.colors.prefix(3)), startPoint: .leading, endPoint: .trailing))
                                          : AnyShapeStyle(Look.tint.opacity(s.rawValue < model.step.rawValue ? 0.35 : 0.12)))
                    .frame(width: s == model.step ? 22 : 7, height: 7)
            }
        }
    }

    private func title(_ icon: String, _ text: String, _ sub: String) -> some View {
        VStack(spacing: 10) {
            Group {
                if icon == "logo" { AppLogo(size: 60) } else {
                    Image(systemName: icon)
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(LinearGradient(colors: Array(Glow.colors.prefix(4)), startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .padding(.top, icon == "logo" ? 10 : 26)
            Text(text).font(.system(size: 24, weight: .bold))
            Text(sub).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 18)
    }

    // 1. Willkommen
    private var welcome: some View {
        VStack(spacing: 0) {
            title("logo", "Welcome to AttachBar", "Answers your mails the way you write, and helps in every other app too.\nSetup takes about two minutes.")
            VStack(alignment: .leading, spacing: 12) {
                feature("envelope", Look.pink, "Mail replies in your tone", "Hit Reply in Outlook, Apple Mail or Gmail and three finished answers are there. Or type keywords and press ⌥R.")
                feature("tray.full", Look.blue, "Message Center", "Every mail that waits for your answer, and your own mails nobody answered yet (⌥⌘M).")
                feature("arrow.right.to.line", Look.violet, "Complete anything", "Gray suggestions after the cursor in any app. ⇥ accepts, esc hides.")
                feature("wand.and.sparkles", Look.orange, "Improve and translate", "Select text, press ⌥R to polish it or ⌥T to translate it.")
                feature("doc.on.doc", Look.teal, "The right file, instantly", "⌥ Space finds and attaches files and folders, including iCloud and OneDrive.")
            }
        }
    }

    private func feature(_ icon: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: icon, color: color, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // 2. Rechte
    private var permissions: some View {
        VStack(spacing: 0) {
            title("lock.shield", "Permissions", "AttachBar asks only for what it needs. You can change each one later in System Settings.")
            VStack(spacing: 8) {
                permission("Accessibility", "Required. Reads the text field you are typing in and inserts suggestions.",
                           ok: model.accessibility, required: true) {
                    Permissions.requestAccess(); Permissions.openAccessibilitySettings()
                }
                if model.hasMessageDBs {
                    permission("Full Disk Access", "To read Apple Mail for replies in your tone. Not needed if you only use Outlook. Turn on AttachBar in the list (use + if it is missing), then reopen AttachBar.",
                               ok: model.diskAccess, required: false) {
                        model.open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                    }
                }
                permission("Calendar", "So suggested times are really free.", ok: model.calendar, required: false) { model.requestCalendar() }
                permission("Notifications", "Tells you when a mail contains a new appointment.", ok: model.notifications, required: false) { model.requestNotifications() }
                permission("Contacts", "For names and addresses.", ok: model.contacts, required: false) { model.requestContacts() }
            }
        }
    }

    private func permission(_ name: String, _ why: String, ok: Bool, required: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : (required ? "exclamationmark.circle" : "circle"))
                .font(.system(size: 18)).foregroundStyle(ok ? .green : (required ? .orange : .secondary))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold))
                Text(why).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !ok { Button("Allow", action: action).buttonStyle(SoftButton()) }
        }
        .padding(12)
        .background(CardSurface(radius: 12))
    }

    // 3. KI-Anbieter
    private var provider: some View {
        VStack(spacing: 0) {
            title("cpu", "Choose your AI", "Apple Intelligence works right away for free. With your own key, Gemini (free tier) or Claude write stronger replies.")
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: Binding(get: { model.settings.assistantProvider },
                                              set: { model.settings.assistantProvider = $0; model.refresh(); model.onProviderChange() })) {
                    Text("Apple (free)").tag("apple")
                    Text("Gemini").tag("gemini")
                    Text("Vertex AI").tag("vertex")
                    Text("Claude").tag("claude")
                    Text("Local only").tag("local")
                }
                .pickerStyle(.segmented).labelsHidden()
                switch model.settings.assistantProvider {
                case "apple":
                    Text(AppleIntelligence.isAvailable
                         ? "Apple Intelligence writes on your Mac: free, no key, nothing leaves the Mac. You can add Gemini or Claude later for stronger replies."
                         : "Apple Intelligence isn't on yet: System Settings → Apple Intelligence & Siri. Or pick Gemini, which has a free tier.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                case "local":
                    Text("Nothing leaves your Mac. File suggestions and the Message Center work; written suggestions and replies need a model.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                default:
                    let claude = model.settings.assistantProvider == "claude"
                    let vertex = model.settings.assistantProvider == "vertex"
                    HStack {
                        SecureField(model.hasKey ? "Key saved in your Keychain" : (claude ? "Anthropic API key" : vertex ? "Google Cloud API key (Vertex AI)" : "Google AI Studio API key"),
                                    text: $model.keyDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { model.saveKey() }
                        Button("Save") { model.saveKey() }.disabled(model.keyDraft.isEmpty)
                    }
                    if model.hasKey {
                        Label("Ready", systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
                    }
                    Button(claude ? "Get a key at console.anthropic.com" : vertex ? "Create a key in the Google Cloud Console (Vertex AI API enabled)"
                           : "Get a free key at aistudio.google.com") {
                        model.open(claude ? "https://console.anthropic.com/settings/keys" : vertex ? "https://console.cloud.google.com/apis/credentials"
                                   : "https://aistudio.google.com/apikey")
                    }
                    .buttonStyle(.link).font(.system(size: 12))
                    Text("The key is stored in your macOS Keychain. To write a suggestion, AttachBar sends the relevant text (for example the mail you answer) to the provider you chose, nothing else.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // 4. Konten verbinden (alles optional)
    private var connect: some View {
        VStack(spacing: 0) {
            title("link", "Connect your accounts", "All optional. The more AttachBar can see, the better its suggestions. You can do this later in Settings → Connections.")
            ScrollView {
                VStack(spacing: 10) {
                    connectCard("calendar", "Calendar", done: model.calendar && !model.calendarAccounts.isEmpty) {
                        Text("AttachBar reads the calendars of the macOS Calendar app, so suggested times are really free. Google, Outlook and Exchange calendars appear there once you add the account under System Settings → Internet Accounts (sign in, turn on Calendars).")
                        if model.calendar {
                            Text(model.calendarAccounts.isEmpty ? "No calendar accounts found yet."
                                 : "Connected: " + model.calendarAccounts.joined(separator: ", "))
                                .foregroundStyle(model.calendarAccounts.isEmpty ? Color.orange : Color.green)
                        }
                        HStack {
                            if !model.calendar { Button("Allow calendar access") { model.requestCalendar() } }
                            Button("Add Google or Outlook account …") {
                                model.open("x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")
                            }
                        }
                    }
                    connectCard("envelope", "Mail (Microsoft 365)", done: !GraphMail.accounts.isEmpty) {
                        Text("Brings mails that wait for an answer into the Message Center and helps learn your style. Needs the Application (client) ID of an app registration in Microsoft Entra: portal.azure.com → App registrations → New registration, platform \"Mobile and desktop applications\" with redirect URI http://localhost.")
                        MailAccountsRow()
                    }
                    connectCard("sparkle", "Claude app", done: ClaudeDesktopConfig.isConnected) {
                        Text("Lets the Claude desktop app read open messages and your memory and draft replies in your tone.")
                        ClaudeConnectorRow()
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private func connectCard<Content: View>(_ icon: String, _ name: String, done: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : icon)
                .font(.system(size: 17)).foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 7) {
                Text(name).font(.system(size: 13, weight: .semibold))
                content()
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(CardSurface(radius: 12))
    }

    // 5. Schreibstil lernen
    private var learnStep: some View {
        VStack(spacing: 0) {
            title("waveform.and.person.filled", "Learning your style", "AttachBar reads your own sent messages, on this Mac, to write the way you do.")
            switch model.learn {
            case .idle:
                Button("Start") { model.startLearning() }.buttonStyle(AccentButton(large: true))
            case .running(let text):
                VStack(spacing: 14) {
                    ProgressView().controlSize(.regular)
                    Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .padding(.top, 30)
            case .failed(let msg):
                Text(msg).foregroundStyle(.secondary)
            case .finished(let s):
                if s.messages == 0 {
                    Text("No sent messages found yet. Allow Full Disk Access for Apple Mail, or connect your Outlook account, then run this again from the menu (Setup …). AttachBar also learns as you use it.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(s.messages.formatted()) of your messages in \(s.conversations.formatted()) conversations")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.faint)
                        ForEach(Array(s.lines.enumerated()), id: \.offset) { _, l in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: l.symbol).font(.system(size: 13)).foregroundStyle(Glow.colors[0]).frame(width: 20)
                                Text(l.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Glow.gradient(30), lineWidth: 1).opacity(0.6))
                }
            }
        }
    }

    // 6. Fertig
    private var done: some View {
        VStack(spacing: 0) {
            title("checkmark.seal", "You're all set", "AttachBar lives in the menu bar. Try it in any text field.")
            VStack(spacing: 7) {
                shortcut("⇥", "Accept a suggestion (⌥→ one word, esc hides)")
                shortcut("⌥ Space", "Find and attach a file or folder")
                shortcut("⌥⌘M", "Message Center")
                shortcut("⌥R", "Improve the selected text")
                shortcut("⌥T", "Translate the selected text")
            }
            Toggle("Open AttachBar when I log in", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox).padding(.top, 18)
        }
    }

    private func shortcut(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text(keys).font(.system(size: 12, weight: .semibold, design: .rounded))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .frame(minWidth: 74)
                .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.08)))
            Text(text).font(.system(size: 13))
            Spacer()
        }
    }

    private var footer: some View {
        HStack {
            if model.step != .welcome { Button("Back") { model.back() }.buttonStyle(SoftButton(large: true)) }
            Spacer()
            if model.step == .permissions, !model.accessibility {
                Text("Accessibility is required").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button(model.step == .done ? "Start using AttachBar" : model.step == .welcome ? "Get started" : "Continue") { model.next() }
                .buttonStyle(AccentButton(large: true))
                .keyboardShortcut(.defaultAction)
                .disabled(model.step == .learn && { if case .running = model.learn { return true }; return false }())
        }
    }
}

/// Diagnose: AttachBar --setup-frames <Ordner> speichert jeden Schritt als Bild (erfundene Stil-Zusammenfassung).
enum SetupFrames {
    @MainActor static func render(to dir: URL) {
        let m = SetupController()
        m.accessibility = true; m.hasMessageDBs = true; m.calendar = true
        m.learn = .finished(StyleSummary.make(
            own: ["hey wie gehts", "bin gleich da 😂", "lg und bis morgen", "ok passt", "hab ich dir geschickt 👍", "danke dir!"],
            perConversation: [12, 8, 3, 30], profile: ToneProfile.build(from: ["hey wie gehts dir", "bin gleich da 😂", "ok passt", "hey hab ich dir geschickt 👍", "danke dir!", "hey kommst du heute"])))
        for s in SetupController.Step.allCases {
            m.step = s
            let r = ImageRenderer(content: SetupView(model: m).background(Color(white: 0.15)).environment(\.colorScheme, .dark))
            r.scale = 1
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("setup\(s.rawValue).png"))
            }
        }
    }
}
