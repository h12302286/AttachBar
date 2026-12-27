import AppKit
import AttachBarCore

/// Text im Mailfeld einer anderen App markieren, um ihn zu ersetzen. Es wird immer nachgesehen, was wirklich markiert
/// ist, bevor etwas eingefügt wird: Sonst könnte die Mail an der falschen Stelle landen oder das Zitat überschreiben.
@MainActor
enum MailFieldText {
    private static func focused(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        return app.element(kAXFocusedUIElementAttribute)
    }

    private static func selected(_ el: AXUIElement) -> String { (el.attribute(kAXSelectedTextAttribute) as String?) ?? "" }

    static func hasSelection(pid: pid_t) -> Bool { focused(pid).map { !selected($0).isEmpty } ?? false }

    /// Gleich bis auf Leerraum und Zeilenumbrüche (Web-Felder liefern sie verschieden).
    static func same(_ a: String, _ b: String) -> Bool {
        func plain(_ s: String) -> String { s.filter { !$0.isWhitespace && $0 != "\u{200B}" && $0 != "\u{FEFF}" } }
        return !plain(a).isEmpty && plain(a) == plain(b)
    }

    /// Alles vor dem Cursor markieren. false: nicht möglich, die Markierung ist dann wieder aufgehoben.
    static func selectBeforeCaret(_ ctx: AnyFieldContext) async -> Bool {
        guard let el = focused(ctx.pid) else { return false }
        var caret = CFRange()
        if let v: AXValue = el.attribute(kAXSelectedTextRangeAttribute), AXValueGetValue(v, .cfRange, &caret), caret.length == 0 {
            var range = CFRange(location: 0, length: caret.location)
            if let v = AXValueCreate(.cfRange, &range), AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) == .success {
                try? await Task.sleep(for: .milliseconds(80))
                if same(selected(el), ctx.textBeforeCaret) { return true }
                if let back = AXValueCreate(.cfRange, &caret) { AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, back) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        // Wie von Hand: ⌘⇧↑ markiert bis zum Anfang
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ctx.pid else { return false }
        Keys.send(keyCode: 126, flags: [.maskCommand, .maskShift])
        try? await Task.sleep(for: .milliseconds(180))
        let now = selected(el)
        if same(now, ctx.textBeforeCaret) { return true }
        if !now.isEmpty { Keys.send(keyCode: 124, flags: []) }     // → : zurück ans Ende, nichts bleibt markiert
        return false
    }
}
