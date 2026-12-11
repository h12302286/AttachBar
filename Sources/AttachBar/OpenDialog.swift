import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Ein geöffneter "Öffnen"-Dialog (Datei auswählen) in irgendeiner App.
struct OpenDialogContext {
    let pid: pid_t
    let dialog: AXUIElement
    /// Rahmen des Dialogs in Cocoa-Koordinaten.
    let frame: CGRect
    /// Text, aus dem sich erraten lässt, was gesucht wird (Fenster-/Seitentitel, Dialogtitel).
    let hint: String
    /// Stabiler Schlüssel, um "mit esc geschlossen" pro Dialog zu merken.
    let key: String
}

/// Erkennt Öffnen-Dialoge per Accessibility API, ohne Tastatur zu lesen.
@MainActor
final class OpenDialogMonitor {
    /// Beschriftungen von Speichern-Dialogen: die sollen nicht als Upload gelten.
    private static let saveTitles: Set<String> = ["sichern", "speichern", "save", "export", "exportieren", "ersetzen", "replace"]
    private var cache: (element: AXUIElement, isOpen: Bool)?

    func detect() -> OpenDialogContext? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = app.element(kAXFocusedWindowAttribute) else { return nil }

        var candidates: [AXUIElement] = []
        if let children: [AXUIElement] = window.attribute(kAXChildrenAttribute) {
            candidates += children.filter { $0.role == kAXSheetRole }
        }
        candidates.append(window)

        for el in candidates where isOpenPanel(el) {
            guard let frame = el.axFrame?.flippedToCocoa else { continue }
            let windowTitle: String = window.attribute(kAXTitleAttribute) ?? ""
            let dialogTitle: String = el.attribute(kAXTitleAttribute) ?? ""
            let hint = [front.localizedName ?? "", windowTitle, dialogTitle].joined(separator: " ")
            let key = "\(front.processIdentifier)|\(Int(frame.minX))|\(Int(frame.minY))|\(windowTitle)"
            return OpenDialogContext(pid: front.processIdentifier, dialog: el, frame: frame, hint: hint, key: key)
        }
        return nil
    }

    private func isOpenPanel(_ el: AXUIElement) -> Bool {
        if let c = cache, CFEqual(c.element, el) { return c.isOpen }
        let result = computeIsOpenPanel(el)
        cache = (el, result)
        return result
    }

    private func computeIsOpenPanel(_ el: AXUIElement) -> Bool {
        let role = el.role
        let subrole: String? = el.attribute(kAXSubroleAttribute)
        guard role == kAXSheetRole || subrole == kAXDialogSubrole || subrole == kAXStandardWindowSubrole else { return false }
        guard let defaultButton = el.element(kAXDefaultButtonAttribute),
              el.element(kAXCancelButtonAttribute) != nil else { return false }
        let title = (defaultButton.attribute(kAXTitleAttribute) as String? ?? "").lowercased()
        if Self.saveTitles.contains(title) { return false }
        // Speichern-Dialoge haben ein Namensfeld "Sichern unter"; Öffnen-Dialoge eine Dateiliste.
        return containsFileBrowser(el)
    }

    private func containsFileBrowser(_ root: AXUIElement) -> Bool {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 500 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            if let r = el.role, r == kAXOutlineRole || r == kAXBrowserRole || r == "AXCollectionView" {
                return true
            }
            if depth < 9, let kids: [AXUIElement] = el.attribute(kAXChildrenAttribute) {
                queue += kids.map { ($0, depth + 1) }
            }
        }
        return false
    }
}

/// Wählt eine Datei im Öffnen-Dialog aus: ⌘⇧G, Pfad eintragen, Return, dann "Öffnen".
@MainActor
enum OpenDialogFiller {
    static func select(_ url: URL, in ctx: OpenDialogContext) async {
        await goTo(url.path, in: ctx)
        pressDefault(ctx)
    }

    /// Mehrere Dateien: in den gemeinsamen Ordner springen und die Zeilen in der Listen-/Spaltenansicht markieren.
    /// Geht das nicht (andere Ordner, Symbolansicht, Dialog erlaubt nur eine Datei), wird die erste Datei gewählt.
    static func select(_ urls: [URL], in ctx: OpenDialogContext) async {
        guard let first = urls.first else { return }
        guard urls.count > 1 else { await select(first, in: ctx); return }
        let folder = first.deletingLastPathComponent().standardizedFileURL
        if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == folder }) {
            await goTo(folder.path, in: ctx)
            try? await Task.sleep(for: .milliseconds(300))
            if selectRows(named: Set(urls.map(\.lastPathComponent)), in: ctx.dialog) {
                try? await Task.sleep(for: .milliseconds(200))
                pressDefault(ctx)
                return
            }
        }
        NSLog("AttachBar: Mehrfachauswahl im Öffnen-Dialog nicht möglich, wähle die erste Datei")
        await select(first, in: ctx)
    }

    /// ⌘⇧G, Pfad eintragen, Return: springt zur Datei (markiert sie) bzw. in den Ordner.
    private static func goTo(_ path: String, in ctx: OpenDialogContext) async {
        let app = AXUIElementCreateApplication(ctx.pid)

        // 1. "Gehe zu Ordner" öffnen
        Keys.send(keyCode: Keys.code(for: "g") ?? CGKeyCode(kVK_ANSI_G), flags: [.maskCommand, .maskShift])
        try? await Task.sleep(for: .milliseconds(350))

        // 2. Pfad eintragen: bevorzugt direkt per Accessibility, sonst tippen
        var filled = false
        if let field = app.element(kAXFocusedUIElementAttribute),
           let role = field.role, role == kAXTextFieldRole || role == kAXComboBoxRole {
            field.set(kAXValueAttribute, path as CFString)
            filled = (field.attribute(kAXValueAttribute) as String?) == path
        }
        if !filled {
            Keys.send(keyCode: Keys.code(for: "a") ?? CGKeyCode(kVK_ANSI_A), flags: .maskCommand)
            Keys.type(path)
        }
        try? await Task.sleep(for: .milliseconds(150))

        // 3. Return
        Keys.send(keyCode: CGKeyCode(kVK_Return), flags: [])
        try? await Task.sleep(for: .milliseconds(600))
    }

    /// 4. "Öffnen"/"Hochladen" drücken
    private static func pressDefault(_ ctx: OpenDialogContext) {
        if let button = ctx.dialog.element(kAXDefaultButtonAttribute) {
            let enabled: Bool = button.attribute(kAXEnabledAttribute) ?? true
            if enabled { AXUIElementPerformAction(button, kAXPressAction as CFString) }
        }
    }

    /// Markiert in der Dateiliste des Dialogs alle Zeilen mit diesen Namen. true, wenn alle markiert sind.
    private static func selectRows(named names: Set<String>, in dialog: AXUIElement) -> Bool {
        var queue: [(AXUIElement, Int)] = [(dialog, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 800 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            if let r = el.role, r == kAXOutlineRole || r == kAXTableRole || r == kAXListRole,
               let rows: [AXUIElement] = el.attribute(kAXRowsAttribute) ?? el.attribute(kAXChildrenAttribute) {
                // Der Dialog blendet Endungen evtl. aus: Name mit oder ohne Endung zählt.
                let stems = Set(names.map { ($0 as NSString).deletingPathExtension })
                let hits = rows.filter { row in rowName(row).map { names.contains($0) || stems.contains($0) } ?? false }
                if hits.count == names.count {
                    el.set(kAXSelectedRowsAttribute, hits as CFArray)
                    let now: [AXUIElement] = el.attribute(kAXSelectedRowsAttribute) ?? []
                    if now.count == names.count { return true }
                    el.set(kAXSelectedChildrenAttribute, hits as CFArray)
                    let kids: [AXUIElement] = el.attribute(kAXSelectedChildrenAttribute) ?? []
                    if kids.count == names.count { return true }
                }
            }
            if depth < 12, let kids: [AXUIElement] = el.attribute(kAXChildrenAttribute) {
                queue += kids.map { ($0, depth + 1) }
            }
        }
        return false
    }

    /// Dateiname einer Zeile: erster Text in der Zeile (Name-Spalte).
    private static func rowName(_ row: AXUIElement) -> String? {
        var queue: [(AXUIElement, Int)] = [(row, 0)]
        while !queue.isEmpty {
            let (el, depth) = queue.removeFirst()
            if let r = el.role, r == kAXTextFieldRole || r == kAXStaticTextRole,
               let v: String = el.attribute(kAXValueAttribute), !v.isEmpty { return v }
            if depth < 4, let kids: [AXUIElement] = el.attribute(kAXChildrenAttribute) {
                queue += kids.map { ($0, depth + 1) }
            }
        }
        return nil
    }
}

/// Synthetische Tastendrücke, markiert damit der eigene Event-Tap sie nie abfängt.
enum Keys {
    static func send(keyCode: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        src?.userData = KeyInterceptor.syntheticMarker
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    static func type(_ text: String) {
        let src = CGEventSource(stateID: .combinedSessionState)
        src?.userData = KeyInterceptor.syntheticMarker
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e?.post(tap: .cghidEventTap)
            }
            i += 16
        }
    }

    /// Mehrzeiliger Text: Zeilen tippen, dazwischen ⇧↩ (Zeilenumbruch, schickt nie ab, auch nicht in Chats).
    static func typeLines(_ text: String) {
        let lines = text.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            if !line.isEmpty { type(line) }
            if i < lines.count - 1 { send(keyCode: 36, flags: .maskShift) }
        }
    }

    /// Text ins Feld vorne einsetzen. Kurze Texte werden getippt; längere oder mehrzeilige über die Zwischenablage
    /// eingefügt (⌘V), weil getippte Zeichen in Electron-Apps (WhatsApp, Slack, Claude …) bei langen Texten
    /// verloren gehen oder durcheinandergeraten. Die alte Zwischenablage kommt danach zurück.
    @MainActor static func insert(_ text: String) {
        guard !text.isEmpty else { return }
        if text.count <= 24 && !text.contains("\n") { type(text); return }
        paste(text)
    }

    @MainActor static func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved = (pb.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Zwischenablage-Manager sollen den eingefügten Text nicht speichern
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        pb.writeObjects([item])
        let mine = pb.changeCount
        send(keyCode: code(for: "v") ?? CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        Task { @MainActor in
            // Die App liest die Zwischenablage asynchron; erst danach die alte zurücklegen
            try? await Task.sleep(for: .milliseconds(700))
            guard pb.changeCount == mine else { return }     // inzwischen selbst etwas kopiert: nicht überschreiben
            pb.clearContents()
            if !saved.isEmpty {
                pb.writeObjects(saved.map { pairs in
                    let i = NSPasteboardItem()
                    for (t, d) in pairs { i.setData(d, forType: t) }
                    return i
                })
            }
        }
    }

    /// Sucht die Taste, die im aktuellen Tastaturlayout das Zeichen erzeugt (QWERTZ, QWERTY, Dvorak …).
    static func code(for char: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        let target = String(char)
        return data.withUnsafeBytes { raw -> CGKeyCode? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let st = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
                if st == noErr, len > 0, String(utf16CodeUnits: chars, count: len) == target { return CGKeyCode(code) }
            }
            return nil
        }
    }
}
