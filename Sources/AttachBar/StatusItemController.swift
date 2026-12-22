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
    var grant: () -> Void
    var quit: () -> Void
}

/// Menüleisten-Icon. Ein Klick öffnet ein Panel: Status, Pause, Werkzeuge an/aus, Schnellzugriffe.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let settings = AppSettings.shared
    let model = MenuModel()
    private var refreshTimer: Timer?
    private var outsideClick: Any?
    /// App, die vor dem Öffnen vorne war: bekommt den Fokus zurück, wenn das Panel ohne Fenster schließt.
    private var previousApp: NSRunningApplication?

    var onOpenSettings: () -> Void = {}
    var onOpenSetup: () -> Void = {}
    var onOpenBar: () -> Void = {}
    var onOpenInbox: () -> Void = {}
    var onOpenMeetings: () -> Void = {}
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
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let actions = MenuActions(
            settings: { [weak self] in self?.run { $0.onOpenSettings() } },
            setup: { [weak self] in self?.run { $0.onOpenSetup() } },
            picker: { [weak self] in self?.run { $0.onOpenBar() } },
            inbox: { [weak self] in self?.run { $0.onOpenInbox() } },
            meetings: { [weak self] in self?.run { $0.onOpenMeetings() } },
            grant: { [weak self] in self?.run { _ in Permissions.showOnboarding() } },
            quit: { NSApp.terminate(nil) })
        let host = NSHostingController(rootView: MenuPanel(model: model, settings: settings, act: actions))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        updateIcon()
    }

    func updateIcon() {
        let name = settings.isPaused ? "paperclip.badge.ellipsis" : "paperclip"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "AttachBar")
            ?? NSImage(systemSymbolName: "paperclip", accessibilityDescription: "AttachBar")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.appearsDisabled = settings.isPaused || !Permissions.isTrusted
    }

    /// Panel schließen, dann die Aktion ausführen (Fenster öffnen sich sonst hinter dem Panel).
    private func run(_ action: @escaping (StatusItemController) -> Void) {
        popover.performClose(nil)
        DispatchQueue.main.async { [weak self] in if let self { action(self) } }
    }

    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil) } else { showPanel() }
    }

    func showPanel() {
        guard let button = item.button else { return }
        refresh()
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        // Aktiv werden, damit der erste Klick im Panel zählt und esc es schließt
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func refresh() {
        model.status = statusProvider()
        model.trusted = Permissions.isTrusted
        updateIcon()
    }

    func popoverDidShow(_ notification: Notification) {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // Als Menüleisten-App wird AttachBar nicht aktiv: Klicks in andere Apps schließen das Panel hier.
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.popover.performClose(nil) }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        ShortcutStore.shared.stopRecording()
        refreshTimer?.invalidate(); refreshTimer = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        // Nur zurückgeben, wenn kein AttachBar-Fenster geöffnet wurde (Einstellungen, Message Center …)
        let previous = previousApp
        previousApp = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let ownWindow = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
            if NSApp.isActive && !ownWindow { previous?.activate() }
        }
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
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                FeatureTile(symbol: "text.cursor", title: "Complete", detail: "⇥ in any app", isOn: $settings.assistantEnabled)
                FeatureTile(symbol: "bubble.left.and.text.bubble.right", title: "Replies", detail: "in WhatsApp, Messages", isOn: $settings.assistantReplies)
                FeatureTile(symbol: "character.bubble", title: "Translate", detail: "select text, press", isOn: $settings.translateEnabled, tool: .translate)
                FeatureTile(symbol: "wand.and.stars", title: "Improve", detail: "select text, press", isOn: $settings.rewriteEnabled, tool: .rewrite)
            }
            .disabled(settings.isPaused)
            .opacity(settings.isPaused ? 0.45 : 1)
            VStack(spacing: 0) {
                ActionRow(tool: .inbox, action: act.inbox)
                ActionRow(tool: .meetings, action: act.meetings)
                ActionRow(tool: .picker, action: act.picker)
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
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
    }

    private var header: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Brand.glow)
                .frame(width: 34, height: 34)
                .overlay(Image(systemName: "sparkles").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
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
                    .background(Capsule().fill(settings.isPaused ? AnyShapeStyle(Brand.glow) : AnyShapeStyle(Color.primary.opacity(0.08))))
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
                        .fill(isOn ? AnyShapeStyle(Brand.glow) : AnyShapeStyle(Color.primary.opacity(0.15)))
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
                    .fill(Color.primary.opacity(hover ? 0.09 : 0.05))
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
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0)))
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
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
