import AppKit

/// Menüleisten-Icon mit Menü: Status, Pause, Schnellauswahl, Einstellungen, Beenden.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let settings = AppSettings.shared

    var onOpenSettings: () -> Void = {}
    var onOpenSetup: () -> Void = {}
    var onOpenBar: () -> Void = {}
    var onOpenInbox: () -> Void = {}
    /// Anzeige des Kürzels im Menü, z. B. "⌥ Leertaste".
    var pickerShortcut = "⌥ Space"
    /// Liefert eine Zeile für den Status (ohne Textinhalt, nur Metadaten).
    var statusProvider: () -> String = { "" }

    override init() {
        super.init()
        menu.delegate = self
        item.menu = menu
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: statusProvider(), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if !Permissions.isTrusted {
            menu.addItem(withTitle: "Grant Accessibility permission …", action: #selector(grant), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())

        let pause = NSMenuItem(title: "Pause", action: #selector(togglePause), keyEquivalent: "p")
        pause.state = settings.isPaused ? .on : .off
        pause.target = self
        menu.addItem(pause)

        let open = NSMenuItem(title: "Open quick picker (\(pickerShortcut))", action: #selector(openBar), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        let inbox = NSMenuItem(title: "Message Center (⌥⌘M)", action: #selector(openInbox), keyEquivalent: "")
        inbox.target = self
        menu.addItem(inbox)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings …", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Setup …", action: #selector(openSetup), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit AttachBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func togglePause() {
        settings.isPaused.toggle()
        updateIcon()
    }
    @objc private func grant() { Permissions.showOnboarding() }
    @objc private func openSettings() { onOpenSettings() }
    @objc private func openSetup() { onOpenSetup() }
    @objc private func openBar() { onOpenBar() }
    @objc private func openInbox() { onOpenInbox() }
}
