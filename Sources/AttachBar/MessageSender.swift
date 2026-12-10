import AppKit
import AttachBarCore

/// Verschickt eine Antwort im richtigen Kanal. iMessage über die Messages-App (AppleScript), WhatsApp über den
/// offiziellen Link "whatsapp://send" plus Enter im Eingabefeld, nachdem geprüft wurde, dass genau dieser Text dort steht.
enum MessageSender {
    enum Result: Equatable {
        case sent
        /// Konnte nicht direkt senden: Text liegt in der Zwischenablage, der Chat ist offen, bitte einfügen.
        case pasteNeeded(String)
        case failed(String)
    }

    static let whatsAppBundle = "net.whatsapp.WhatsApp"

    @MainActor
    static func send(_ text: String, to c: Conversation) async -> Result {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return .failed("Empty text") }
        // Demo mode never sends anything
        if DemoData.isOn { return .sent }
        switch c.channel {
        case .imessage: return iMessage(body, chatGUID: c.chatID)
        case .whatsapp: return await whatsApp(body, conversation: c)
        case .mail:
            guard let last = c.messages.last(where: { !$0.isFromMe }) else { return .failed("No mail to reply to") }
            if c.chatID.hasPrefix("applemail|") {
                do { try AppleMail.reply(c, text: body); return .sent } catch { return .failed("\(error)") }
            }
            do {
                try await GraphMail.shared.reply(to: last.id, account: c.account, text: body, all: !c.others.isEmpty)
                return .sent
            } catch {
                return .failed("\(error)")
            }
        }
    }

    // MARK: iMessage

    static func iMessage(_ text: String, chatGUID: String) -> Result {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let script = """
        tell application "Messages"
            send "\(esc(text))" to chat id "\(esc(chatGUID))"
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "unknown"
            return .failed("Messages: \(msg)")
        }
        return .sent
    }

    // MARK: WhatsApp

    @MainActor
    static func whatsApp(_ text: String, conversation c: Conversation) async -> Result {
        let back = NSRunningApplication.current
        guard !c.isGroup, !c.handle.isEmpty else {
            // Gruppen haben keinen Direkt-Link: Chat in WhatsApp selbst öffnen, Text liegt bereit
            copy(text)
            NSWorkspace.shared.open(URL(string: "whatsapp://")!)
            return .pasteNeeded("Text copied: open the chat “\(c.name)” in WhatsApp, press ⌘V, then Return.")
        }
        var comps = URLComponents()
        comps.scheme = "whatsapp"
        comps.host = "send"
        comps.queryItems = [URLQueryItem(name: "phone", value: c.handle.filter(\.isNumber)),
                            URLQueryItem(name: "text", value: text)]
        guard let url = comps.url else { return .failed("Invalid number") }
        NSWorkspace.shared.open(url)

        // Warten, bis WhatsApp vorne ist und genau dieser Text im Eingabefeld steht (höchstens 5 s)
        let probe = String(text.prefix(24))
        var ready: (pid: pid_t, field: AXUIElement)?
        for _ in 0..<50 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first,
                  app.isActive else { continue }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.3)
            if let f = ax.element(kAXFocusedUIElementAttribute), let v = f.textContent, v.contains(probe) {
                ready = (app.processIdentifier, f)
                break
            }
        }
        guard let ready else {
            copy(text)
            return .pasteNeeded("WhatsApp didn't accept the text. It's on the clipboard: press ⌘V, then Return.")
        }
        pressReturn(pid: ready.pid)
        // Kontrolle: Feld ist danach leer (= gesendet)
        try? await Task.sleep(nanoseconds: 600_000_000)
        let after = ready.field.textContent ?? ""
        back.activate()
        return after.contains(probe) ? .pasteNeeded("The text is in WhatsApp but wasn't sent: press Return.") : .sent
    }

    static func pressReturn(pid: pid_t) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down)
            e?.flags = []
            e?.postToPid(pid)
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
