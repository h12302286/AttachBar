import AppKit
import SwiftUI

/// Was das Menüleisten-Panel anzeigt (wird beim Öffnen und jede Sekunde aufgefrischt).
@MainActor
final class MenuModel: ObservableObject {
    @Published var status = ""
    @Published var trusted = Permissions.isTrusted
    @Published var pickerShortcut = "⌥ Space"
}

struct MenuActions {
    var settings: () -> Void
    var setup: () -> Void
    var picker: () -> Void
    var inbox: () -> Void
    var meetings: () -> Void
    var notes: () -> Void
    var grant: () -> Void
    var quit: () -> Void
}

/// Menüleisten-Icon. Ein Klick öffnet ein Panel: Status, Pause, Werkzeuge an/aus, Schnellzugriffe.
@MainActor
final class StatusItemController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var panel: StatusPanel!
    private let settings = AppSettings.shared
    let model = MenuModel()
    private var refreshTimer: Timer?

    var onOpenSettings: () -> Void = {}
    var onOpenSetup: () -> Void = {}
    var onOpenBar: () -> Void = {}
    var onOpenInbox: () -> Void = {}
    var onOpenMeetings: () -> Void = {}
    var onNotes: () -> Void = {}
    /// Anzeige des Kürzels der Schnellauswahl, z. B. "⌥ Space".
    var pickerShortcut: String {
        get { model.pickerShortcut }
        set { model.pickerShortcut = newValue }
    }
    /// Liefert eine Zeile für den Status (ohne Textinhalt, nur Metadaten).
    var statusProvider: () -> String = { "" }

    override init() {
        super.init()
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let actions = MenuActions(
            settings: { [weak self] in self?.run { $0.onOpenSettings() } },
            setup: { [weak self] in self?.run { $0.onOpenSetup() } },
            picker: { [weak self] in self?.run { $0.onOpenBar() } },
            inbox: { [weak self] in self?.run { $0.onOpenInbox() } },
            meetings: { [weak self] in self?.run { $0.onOpenMeetings() } },
            notes: { [weak self] in self?.run { $0.onNotes() } },
            grant: { [weak self] in self?.run { _ in Permissions.showOnboarding() } },
            quit: { NSApp.terminate(nil) })
        panel = StatusPanel(MenuPanel(model: model, settings: settings, act: actions)) { [weak item] in
            guard let w = item?.button?.window, w.frame.width > 1, NSScreen.screens.contains(where: { $0.frame.intersects(w.frame) }) else { return nil }
            return w.frame
        }
        panel.onClose = { [weak self] in
            ShortcutStore.shared.stopRecording()
            self?.refreshTimer?.invalidate(); self?.refreshTimer = nil
        }
        updateIcon()
    }

    func updateIcon() {
        item.button?.image = MenuBarLogo.image(paused: settings.isPaused)
        item.button?.appearsDisabled = settings.isPaused || !Permissions.isTrusted
    }

    /// Panel schließen, dann die Aktion ausführen (Fenster öffnen sich sonst hinter dem Panel).
    private func run(_ action: @escaping (StatusItemController) -> Void) {
        panel.close()
        DispatchQueue.main.async { [weak self] in if let self { action(self) } }
    }

    @objc private func togglePanel() {
        if panel.isVisible { panel.close() } else { showPanel() }
    }

    func showPanel() {
        refresh()
        panel.open()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
    var panelFrame: NSRect? { panel.isVisible ? panel.frame : nil }

    private func refresh() {
        model.status = statusProvider()
        model.trusted = Permissions.isTrusted
        updateIcon()
    }
}

// MARK: - Panel

extension Brand {
    /// Farbverlauf des Leuchtrands (Antwortkarte, ⌥R, ⌥T).
    static let glow = LinearGradient(colors: [Color(red: 0.55, green: 0.42, blue: 1.0), Color(red: 0.93, green: 0.40, blue: 0.70),
                                                  Color(red: 1.0, green: 0.62, blue: 0.35)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
    static func providerName(_ id: String) -> String {
        switch id {
        case "vertex": "Vertex AI"
        case "claude": "Claude"
        case "local": "On-device"
        default: "Gemini"
        }
    }
}

struct MenuPanel: View {
    @ObservedObject var model: MenuModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys = ShortcutStore.shared
    let act: MenuActions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !model.trusted { permissionBanner }
            KeychainBanner()
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                FeatureTile(symbol: "text.cursor", title: "Complete", detail: "⇥ in any app", isOn: $settings.assistantEnabled)
                FeatureTile(symbol: "envelope", title: "Mail replies", detail: "in Outlook, Mail, Gmail", isOn: $settings.assistantReplies)
                FeatureTile(symbol: "character.bubble", title: "Translate", detail: "select text, press", isOn: $settings.translateEnabled, tool: .translate)
                FeatureTile(symbol: "wand.and.stars", title: "Improve", detail: "select text, press", isOn: $settings.rewriteEnabled, tool: .rewrite)
                if DictationController.isSupported {
                    FeatureTile(symbol: "mic", title: "Dictate", detail: settings.dictationKey == .off ? "press" : "hold", isOn: $settings.dictationEnabled)
                        .overlay(alignment: .bottomTrailing) { DictationKeyChip(settings: settings).padding(8) }
                    FeatureTile(symbol: "waveform", title: "Meeting notes", detail: "asks when a call starts", isOn: $settings.offerNotes)
                }
            }
            .disabled(settings.isPaused)
            .opacity(settings.isPaused ? 0.45 : 1)
            VStack(spacing: 0) {
                ActionRow(tool: .inbox, action: act.inbox)
                ActionRow(tool: .meetings, action: act.meetings)
                if DictationController.isSupported { ActionRow(tool: .notes, action: act.notes) }
                ActionRow(tool: .picker, action: act.picker)
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.tint.opacity(0.05)))
            if keys.recording != nil {
                Text("Press the new shortcut · esc cancels · ⌫ removes it")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else if let err = keys.errors.values.first {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5)).foregroundStyle(.orange)
            }
            footer
        }
        .padding(14)
        .frame(width: 340)
        .background(Backdrop())
        .tint(Look.violet)
    }

    private var header: some View {
        HStack(spacing: 10) {
            AppLogo(size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("AttachBar").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusLine).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(statusLine)
                }
            }
            Spacer(minLength: 8)
            Button { settings.isPaused.toggle() } label: {
                Label(settings.isPaused ? "Resume" : "Pause", systemImage: settings.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(settings.isPaused ? AnyShapeStyle(Brand.glow) : AnyShapeStyle(Look.tint.opacity(0.08))))
                    .foregroundStyle(settings.isPaused ? .white : .primary)
            }
            .buttonStyle(.plain)
            .help(settings.isPaused ? "Turn AttachBar back on" : "Pause all suggestions")
        }
    }

    private var statusLine: String {
        if settings.isPaused { return "Paused" }
        if !model.trusted { return "Needs Accessibility permission" }
        let s = model.status.isEmpty ? "Ready" : model.status
        return "\(s) · \(Brand.providerName(settings.assistantProvider))"
    }

    private var statusColor: Color {
        settings.isPaused ? .gray
            : !model.trusted || model.status.hasPrefix("Error") || model.status.hasPrefix("No replies") || model.status == "No API key" ? .orange
            : .green
    }

    private var permissionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Accessibility is off").font(.system(size: 12, weight: .semibold))
                Text("AttachBar cannot see text fields yet.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Allow", action: act.grant).controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.12)))
    }

    private var footer: some View {
        HStack(spacing: 4) {
            FooterButton(symbol: "gearshape", title: "Settings", action: act.settings)
            FooterButton(symbol: "sparkle.magnifyingglass", title: "Setup", action: act.setup)
            Spacer()
            FooterButton(symbol: "power", title: "Quit", action: act.quit)
        }
    }
}

/// Werkzeug als Kachel: ganze Fläche schaltet an/aus.
struct FeatureTile: View {
    let symbol: String
    let title: String
    let detail: String
    @Binding var isOn: Bool
    /// Mit Werkzeug: das Kürzel steht anklickbar unten rechts in der Kachel.
    var tool: ShortcutTool? = nil
    @State private var hover = false

    var body: some View {
        Button { isOn.toggle() } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isOn ? AnyShapeStyle(Brand.glow) : AnyShapeStyle(Color.secondary))
                        .frame(width: 22, height: 22, alignment: .leading)
                    Spacer()
                    Capsule()
                        .fill(isOn ? AnyShapeStyle(Brand.glow) : AnyShapeStyle(Look.tint.opacity(0.15)))
                        .frame(width: 26, height: 15)
                        .overlay(Circle().fill(.white).padding(2).shadow(radius: 0.5), alignment: isOn ? .trailing : .leading)
                        .animation(.spring(duration: 0.25), value: isOn)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Look.tint.opacity(hover ? 0.09 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isOn ? AnyShapeStyle(Brand.glow.opacity(0.55)) : AnyShapeStyle(Color.clear), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            if let tool { ShortcutField(tool: tool, compact: true).padding(8) }
        }
        .onHover { hover = $0 }
        .help(isOn ? "Turn \(title) off" : "Turn \(title) on")
    }
}

/// Diktiertaste direkt in der Kachel wählen: eine Taste zum Halten oder ein eigenes Kürzel.
struct DictationKeyChip: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var store = ShortcutStore.shared

    var body: some View {
        if store.recording == .dictate { ShortcutField(tool: .dictate, compact: true) } else {
            Menu {
                Section("Hold to speak") {
                    Picker("Key", selection: Binding(get: { settings.dictationKey }, set: { settings.dictationKey = $0; if $0 != .off { settings.dictationEnabled = true } })) {
                        ForEach(DictationKey.allCases) { Text($0 == .off ? "No key" : $0.label).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                Section("Press to start and stop") {
                    // Erst wenn das Menü zu ist, sonst landet der nächste Tastendruck noch dort
                    Button(store.label(.dictate).isEmpty ? "Record a shortcut …" : "Shortcut: \(store.label(.dictate)) …") {
                        DispatchQueue.main.async { settings.dictationEnabled = true; store.record(.dictate) }
                    }
                    if !store.label(.dictate).isEmpty { Button("Remove shortcut") { store.set(.dictate, nil) } }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(chip)
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
                }
                .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Look.tint.opacity(0.07)))
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Choose the key you dictate with")
            .accessibilityLabel("Dictation key: \(chip)")
        }
    }

    private var chip: String {
        if settings.dictationKey != .off { return settings.dictationKey.short }
        return store.label(.dictate).isEmpty ? "Choose" : store.label(.dictate)
    }
}

struct ActionRow: View {
    let tool: ShortcutTool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: tool.symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18)
                    Text(tool.title).font(.system(size: 13))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ShortcutField(tool: tool, compact: true)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Look.tint.opacity(hover ? 0.08 : 0)))
        .onHover { hover = $0 }
    }
}

struct FooterButton: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12))
                .foregroundStyle(hover ? .primary : .secondary)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Look.tint.opacity(hover ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
