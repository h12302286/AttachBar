import AppKit
import ApplicationServices

/// Momentaufnahme des fokussierten Claude-Eingabefelds. Lebt nur im Speicher.
struct FocusContext: Equatable {
    enum Host: Equatable { case claudeApp, browser(String) }
    let pid: pid_t
    let host: Host
    let text: String
    /// Rahmen des Eingabefelds in Cocoa-Koordinaten, falls lesbar.
    let fieldFrame: CGRect?
    /// Rahmen des Fensters in Cocoa-Koordinaten, falls lesbar.
    let windowFrame: CGRect?
}

/// Liest per Accessibility API das fokussierte Eingabefeld, aber nur in Claude oder einem Browser-Tab auf claude.ai.
/// Kein Event-Tap, kein Keylogging: es wird nur auf Abfrage der aktuelle Feldinhalt gelesen.
@MainActor
final class FocusMonitor {
    static let claudeBundleIDs: Set<String> = ["com.anthropic.claudefordesktop"]
    static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.mozilla.firefox", "app.zen-browser.zen"
    ]
    static let chromiumLike: Set<String> = [
        "com.anthropic.claudefordesktop", "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera"
    ]
    static let textRoles: Set<String> = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"]

    /// Prozesse, bei denen der Web-Accessibility-Baum schon eingeschaltet wurde.
    private var enabledPIDs = Set<pid_t>()

    /// Liefert den Kontext, wenn Claude bzw. ein claude.ai-Tab vorne ist und ein Textfeld fokussiert ist.
    func read() -> FocusContext? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bundleID = front.bundleIdentifier else { return nil }
        let isClaude = Self.claudeBundleIDs.contains(bundleID)
        let isBrowser = Self.browserBundleIDs.contains(bundleID)
        guard isClaude || isBrowser else { return nil }

        // Ohne laufende Ereignisschleife (Testaufrufe) meldet macOS die App vorne ohne Prozessnummer: dann aus dem Fokus
        var pid = front.processIdentifier
        if pid <= 0, let e = Self.systemFocused(pid: nil) { AXUIElementGetPid(e, &pid) }
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        enableWebAccessibility(app, pid: pid, bundleID: bundleID)

        guard let focused = app.element(kAXFocusedUIElementAttribute) else { return nil }
        guard isTextInput(focused) else { return nil }

        let window = app.element(kAXFocusedWindowAttribute)
        if isBrowser && !isOnClaudeAI(focused: focused, window: window) { return nil }

        let text = focused.textContent ?? ""
        return FocusContext(
            pid: pid,
            host: isClaude ? .claudeApp : .browser(bundleID),
            text: String(text.suffix(4000)),
            fieldFrame: focused.axFrame?.flippedToCocoa,
            windowFrame: window?.axFrame?.flippedToCocoa
        )
    }

    /// Chromium und Electron (Claude Desktop) bauen den Web-Accessibility-Baum erst auf,
    /// wenn ein Hilfsprogramm danach fragt. AXManualAccessibility schaltet ihn ohne Nebenwirkungen ein.
    /// Für den Assistenten: in jeder App einmal einschalten (Electron-Apps wie Slack, Teams, Discord,
    /// WhatsApp). Bei nativen Apps wird das Attribut einfach ignoriert.
    func enableWebAccessibilityIfNeeded(_ app: AXUIElement, pid: pid_t, bundleID: String) {
        guard !enabledPIDs.contains(pid) else { return }
        app.set("AXManualAccessibility", kCFBooleanTrue)
        enabledPIDs.insert(pid)
    }

    private func enableWebAccessibility(_ app: AXUIElement, pid: pid_t, bundleID: String) {
        guard Self.chromiumLike.contains(bundleID), !enabledPIDs.contains(pid) else { return }
        app.set("AXManualAccessibility", kCFBooleanTrue)
        enabledPIDs.insert(pid)
    }

    private func isTextInput(_ el: AXUIElement) -> Bool {
        if let role = el.role, Self.textRoles.contains(role) { return true }
        // contenteditable wird manchmal als AXGroup mit editierbarem Wert gemeldet
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable)
        return settable.boolValue
    }

    /// Prüft die URL der Web-Ansicht (AXWebArea → AXURL); Fallback: Fenstertitel.
    private func isOnClaudeAI(focused: AXUIElement, window: AXUIElement?) -> Bool {
        var el: AXUIElement? = focused
        for _ in 0..<40 {
            guard let current = el else { break }
            if current.role == "AXWebArea" {
                if let url: URL = current.attribute(kAXURLAttribute) { return Self.isClaudeURL(url) }
                if let s: String = current.attribute(kAXURLAttribute), let url = URL(string: s) { return Self.isClaudeURL(url) }
                break
            }
            el = current.parent
        }
        // Fallback: claude.ai setzt Tab-Titel "Claude" bzw. "<Chat> - Claude"
        guard let title: String = window?.attribute(kAXTitleAttribute) else { return false }
        return title.hasPrefix("Claude") || title.contains(" - Claude") || title.contains(" – Claude")
    }

    static func isClaudeURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "claude.ai" || host.hasSuffix(".claude.ai")
    }
}

/// Fokussiertes Textfeld in irgendeiner App (für den Schreibassistenten). Lebt nur im Speicher.
struct AnyFieldContext: Equatable {
    let pid: pid_t
    let bundleID: String
    let appName: String
    let windowTitle: String
    /// Text bis zum Cursor (nur dort wird eingefügt).
    let textBeforeCaret: String
    /// Beschriftung des Felds ("Web address (URL)", "An:", "Suchen"), falls die App sie liefert.
    var fieldLabel: String = ""
    /// Accessibility-Rolle des Felds (AXTextField = einzeilig, AXTextArea = Fließtext).
    var fieldRole: String = ""
    /// Text nach dem Cursor (z. B. die zitierte Mail unter der Antwort), gekürzt.
    var textAfterCaret: String = ""
    /// Steht der Cursor am Ende des Felds?
    let caretAtEnd: Bool
    let fieldFrame: CGRect?
    /// Rechteck des Cursors (Cocoa-Koordinaten), falls die App es liefert.
    let caretRect: CGRect?
    /// Schrift an der Cursorstelle (Name, Größe), falls die App sie liefert. Damit sieht der Vorschlag aus wie Text im Feld.
    var caretFont: CaretFont? = nil
    /// Nach dem Cursor steht in derselben Zeile nichts mehr (dann kann der Vorschlag direkt dahinter stehen).
    var lineEndsAtCaret: Bool {
        (textAfterCaret.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .trimmingCharacters(in: .whitespaces).isEmpty
    }
}

struct CaretFont: Equatable { let name: String; let size: CGFloat }

extension FocusMonitor {
    /// Liest das fokussierte Textfeld der App vorne, in jeder App. Passwortfelder und ausgeschlossene Apps nie.
    func readAny(excluded: Set<String>) -> AnyFieldContext? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bundleID = front.bundleIdentifier,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !excluded.contains(bundleID) else { return nil }
        var pid = front.processIdentifier
        if pid <= 0, let e = Self.systemFocused(pid: nil) { AXUIElementGetPid(e, &pid) }
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        enableWebAccessibilityIfNeeded(app, pid: pid, bundleID: bundleID)

        // Manche Apps beantworten die Frage nach dem Fokus nur systemweit (dann muss das Feld zur App vorne gehören)
        guard let focused = app.element(kAXFocusedUIElementAttribute) ?? Self.systemFocused(pid: pid) else { return nil }
        let subrole: String? = focused.attribute(kAXSubroleAttribute)
        if subrole == "AXSecureTextField" || focused.role == "AXSecureTextField" { return nil }
        guard let role = focused.role, Self.textRoles.contains(role) || isEditable(focused) else { return nil }
        if let count: Int = focused.attribute(kAXNumberOfCharactersAttribute), count > 200_000 { return nil }

        let full = focused.textContent ?? ""
        let ns = full as NSString
        var caret = ns.length
        if let rangeValue: AXValue = focused.attribute(kAXSelectedTextRangeAttribute) {
            var r = CFRange()
            if AXValueGetValue(rangeValue, .cfRange, &r), r.location >= 0, r.location <= ns.length { caret = r.location }
        }
        let before = ns.substring(to: caret)
        let field = focused.axFrame?.flippedToCocoa
        let window = app.element(kAXFocusedWindowAttribute) ?? focused.element(kAXWindowAttribute)
        return AnyFieldContext(
            pid: pid, bundleID: bundleID, appName: front.localizedName ?? bundleID,
            windowTitle: window?.attribute(kAXTitleAttribute) ?? "",
            textBeforeCaret: String(before.suffix(4000)),
            fieldLabel: Self.label(of: focused),
            fieldRole: subrole == "AXSearchField" ? "AXSearchField" : role,
            textAfterCaret: String(ns.substring(from: caret).prefix(4000)),
            caretAtEnd: caret >= ns.length - 1,
            fieldFrame: field,
            caretRect: caretRect(focused, location: caret, text: ns, field: field),
            caretFont: caretFont(focused, location: caret, length: ns.length)
        )
    }

    /// Beschriftung: Titel, Beschreibung, Platzhalter oder das verknüpfte Label daneben.
    static func label(of el: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute as String] {
            if let s: String = el.attribute(attr), !s.isEmpty, s.count < 80 { return s }
        }
        if let t = el.element(kAXTitleUIElementAttribute), let s: String = t.attribute(kAXValueAttribute), s.count < 80 { return s }
        return ""
    }

    private func isEditable(_ el: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable)
        return settable.boolValue
    }

    /// Bildschirmposition des Cursors über AXBoundsForRange (Zeichen vor dem Cursor, sonst danach).
    /// Geprüft: Ein Rechteck, das nicht im Feld liegt oder so hoch wie das ganze Feld ist (manche Web-Apps), zählt nicht.
    /// Steht vor dem Cursor ein Zeilenumbruch, gilt das Rechteck an der Cursorstelle selbst (neue Zeile).
    private func caretRect(_ el: AXUIElement, location: Int, text: NSString, field: CGRect?) -> CGRect? {
        let afterNewline = location > 0 && location <= text.length
            && CharacterSet.newlines.contains(UnicodeScalar(text.character(at: location - 1)) ?? " ")
        let order: [(Int, Int)] = afterNewline ? [(location, 0), (location, 1)] : [(max(0, location - 1), 1), (location, 0)]
        guard let rect = rawCaretRect(el, order: order, caret: location) else { return nil }
        guard rect.height >= 6, rect.height <= 80 else { return nil }
        if let f = field, f.height > 4 {
            guard f.insetBy(dx: -12, dy: -12).contains(CGPoint(x: rect.minX, y: rect.midY)) else { return nil }
            if f.height > 60, rect.height > f.height * 0.8 { return nil }
        }
        return rect
    }

    private func rawCaretRect(_ el: AXUIElement, order: [(Int, Int)], caret: Int) -> CGRect? {
        for (loc, len) in order {
            var range = CFRange(location: loc, length: len)
            guard let rv = AXValueCreate(.cfRange, &range) else { continue }
            var out: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, rv, &out) == .success,
                  let v = out, CFGetTypeID(v) == AXValueGetTypeID() else { continue }
            var rect = CGRect.zero
            AXValueGetValue(v as! AXValue, .cgRect, &rect)
            if rect.width >= 0, rect.height > 2, rect.origin != .zero {
                // Zeichen vor dem Cursor: rechte Kante; Zeichen an der Cursorstelle oder leerer Bereich: linke Kante
                if len == 1, loc < caret { rect.origin.x += rect.width }
                rect.size.width = 1
                return rect.flippedToCocoa
            }
        }
        return nil
    }
}

extension FocusMonitor {
    /// Schrift des Zeichens vor dem Cursor über das AX-Attributstring (AXFont: Name und Größe).
    func caretFont(_ el: AXUIElement, location: Int, length: Int) -> CaretFont? {
        guard length > 0 else { return nil }
        var range = CFRange(location: max(0, min(location, length) - 1), length: 1)
        guard let rv = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXAttributedStringForRangeParameterizedAttribute as CFString, rv, &out) == .success,
              let attr = out as? NSAttributedString, attr.length > 0 else { return nil }
        let key = NSAttributedString.Key("AXFont")
        guard let font = attr.attribute(key, at: 0, effectiveRange: nil) as? [String: Any],
              let size = (font["AXFontSize"] as? NSNumber).map({ CGFloat($0.doubleValue) }), size >= 6, size <= 72 else { return nil }
        let name = font["AXFontName"] as? String ?? ""
        return CaretFont(name: name, size: size)
    }
}

extension FocusMonitor {
    static func systemFocused(pid: pid_t?) -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.2)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &v) == .success, let el = v,
              CFGetTypeID(el) == AXUIElementGetTypeID() else { return nil }
        let e = el as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(e, &owner) == .success, pid == nil || owner == pid else { return nil }
        return e
    }
}
