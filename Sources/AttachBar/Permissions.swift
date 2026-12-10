import AppKit
import ApplicationServices

@MainActor
enum Permissions {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Trägt die App in die Liste "Bedienungshilfen" ein und zeigt den Systemdialog.
    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    /// Zeigt die Einrichtung beim Schritt "Rechte" (erklärt, warum die App welches Recht braucht).
    static func showOnboarding() {
        SetupWindowController.shared.show(step: .permissions)
    }

    /// Alter Hinweis als einfacher Dialog (nicht mehr verwendet, bleibt für Notfälle ohne Fenster).
    static func showAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "AttachBar needs Accessibility access"
        alert.informativeText = """
        To suggest matching files, AttachBar reads the text of the currently focused \
        input field, but only in Claude (the app or claude.ai in the browser).

        With the same permission it pastes the chosen file with ⌘V and, only while the \
        suggestion bar is open, intercepts the keys ↑ ↓ ⇥ and esc. Return is never intercepted.

        Nothing is stored, logged, or transmitted.

        Click "Open System Settings" and turn on AttachBar under \
        Privacy & Security → Accessibility.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn {
            requestAccess()
            openAccessibilitySettings()
        }
    }
}
