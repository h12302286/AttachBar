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
        case .mail: return await mail(body, conversation: c, draftOnly: false)
        }
    }

    /// Antwort oder Nachfrage in den Entwürfen von Outlook oder Apple Mail ablegen, ohne zu senden.
    @MainActor
    static func saveDraft(_ text: String, to c: Conversation) async -> Result {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard c.channel == .mail else { return .failed("Only mails can be saved as a draft") }
        guard !body.isEmpty else { return .failed("Empty text") }
        if DemoData.isOn { return .sent }
        return await mail(body, conversation: c, draftOnly: true)
    }

    @MainActor
    private static func mail(_ body: String, conversation c: Conversation, draftOnly: Bool) async -> Result {
        do {
            if c.isFollowUp {
                guard let mine = c.messages.last(where: \.isFromMe) else { return .failed("No mail to follow up on") }
                if c.chatID.hasPrefix(FollowUp.prefix + "apple|") {
                    let subject = MailMatch.normalizeSubject(c.subject) == c.subject.lowercased() ? "Re: " + c.subject : c.subject
                    let me = NSFullUserName()
                    try AppleMail.send(to: c.handle, subject: subject, text: body, from: c.account, more: c.others,
                                       quoted: .init(fromName: me, fromAddress: c.account, date: mine.date, to: ["\(c.name) <\(c.handle)>"] + c.others,
                                                     subject: c.subject, text: mine.text), saveOnly: draftOnly)
                } else {
                    try await GraphMail.shared.reply(to: mine.id, account: c.account, text: body, all: false, recipients: [c.handle] + c.others, draftOnly: draftOnly)
                }
                return .sent
            }
            guard let last = c.messages.last(where: { !$0.isFromMe }) else { return .failed("No mail to reply to") }
            if c.chatID.hasPrefix("applemail|") {
                try AppleMail.reply(c, text: body, saveOnly: draftOnly)
            } else {
                try await GraphMail.shared.reply(to: last.id, account: c.account, text: body, all: !c.others.isEmpty, draftOnly: draftOnly)
            }
            return .sent
        } catch {
            return .failed("\(error)")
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
        // Danach zurück dorthin, wo man gerade war (das Senden kommt erst nach 5 Sekunden)
        let back = NSWorkspace.shared.frontmostApplication ?? .current
        AppWindows.shared.hold = true
        defer { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { AppWindows.shared.hold = false } }
        SendLog.reset()
        SendLog.add("whatsapp send: group \(c.isGroup), number \(c.handle.filter(\.isNumber).count) digits, lid \(c.chatID.hasSuffix("@lid"))")
        let probe = String(text.prefix(24))
        let hasNumber = !c.isGroup && !c.handle.isEmpty && c.handle.filter(\.isNumber).count <= 15

        // WhatsApp starten bzw. nach vorne holen
        if NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first == nil {
            NSWorkspace.shared.open(URL(string: "whatsapp://")!)
        }
        var app: NSRunningApplication?
        for _ in 0..<50 {
            app = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first
            if let app, !app.isActive { app.activate() }
            if app?.isActive == true { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let app, app.isActive else {
            copy(text)
            return .pasteNeeded("WhatsApp didn't open. The text is on the clipboard.")
        }

        /// Fertig, wenn oben genau dieser Chat steht und das Eingabefeld da ist.
        func confirmed() -> AXUIElement? {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.3)
            guard let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute),
                  let f = composeField(in: w), chatHeader(in: w, field: f, matches: c) else { return nil }
            return f
        }
        func wait(_ seconds: Double) async -> AXUIElement? {
            for _ in 0..<Int(seconds * 10) {
                if let f = confirmed() { return f }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return confirmed()
        }

        // 1. Chat schon offen?  2. In der Chatliste links anklicken (geht auch für Gruppen und Chats ohne Nummer).
        // 3. Mit Nummer: über den Link.  Getippt wird erst, wenn oben genau dieser Chat steht.
        var ready: (pid: pid_t, field: AXUIElement)?
        if let f = confirmed() {
            SendLog.add("chat already open"); ready = (app.processIdentifier, f)
        } else if openFromChatList(c, pid: app.processIdentifier), let f = await wait(3) {
            SendLog.add("opened from chat list"); ready = (app.processIdentifier, f)
        } else if hasNumber {
            var comps = URLComponents()
            comps.scheme = "whatsapp"
            comps.host = "send"
            // Nur die Nummer: den Text setzt AttachBar selbst (WhatsApp 26 übernimmt ihn aus dem Link nicht)
            comps.queryItems = [URLQueryItem(name: "phone", value: c.handle.filter(\.isNumber))]
            if let url = comps.url {
                SendLog.add("not in chat list, opening link")
                NSWorkspace.shared.open(url)
                if let f = await wait(6) { ready = (app.processIdentifier, f) }
            }
        } else {
            SendLog.add("not in visible chat list and no number")
        }
        guard let ready else {
            copy(text)
            return .pasteNeeded("Couldn't open the chat with \(c.name) in WhatsApp (not in the visible chat list). The text is on the clipboard: open the chat, press ⌘V, then Return.")
        }

        // Text ins Feld. Direkt nach dem Öffnen baut WhatsApp das Feld neu auf: kurz warten, das Feld jedes Mal neu
        // suchen und es bis zu dreimal versuchen (erst per Bedienungshilfe, dann Klick ins Feld und Einfügen).
        try? await Task.sleep(nanoseconds: 400_000_000)
        var field = ready.field
        func current() -> AXUIElement? {
            let ax = AXUIElementCreateApplication(ready.pid)
            AXUIElementSetMessagingTimeout(ax, 0.3)
            guard let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute),
                  let f = composeField(in: w), chatHeader(in: w, field: f, matches: c) else { return nil }
            return f
        }
        func hasText() -> Bool { (field.textContent ?? "").contains(probe) }
        for attempt in 1...3 where !hasText() {
            guard let f = current() else { SendLog.add("attempt \(attempt): chat no longer confirmed"); break }
            field = f
            if (f.textContent ?? "").isEmpty == false { f.set(kAXValueAttribute, "" as CFString) }   // alter Entwurf
            AXUIElementSetAttributeValue(f, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            f.set(kAXValueAttribute, text as CFString)
            try? await Task.sleep(nanoseconds: 250_000_000)
            SendLog.add("attempt \(attempt) AX set: \(hasText())")
            if hasText() { break }
            if frontmostIsWhatsApp(), let fr = f.axFrame {
                let saved = NSPasteboard.general.string(forType: .string)
                click(at: CGPoint(x: fr.midX, y: fr.midY))
                try? await Task.sleep(nanoseconds: 200_000_000)
                copy(text)
                if frontmostIsWhatsApp() { postKey(9, flags: .maskCommand) }
                try? await Task.sleep(nanoseconds: 400_000_000)
                if let saved { copy(saved) }
                SendLog.add("attempt \(attempt) paste: \(hasText())")
            }
            if !hasText() { try? await Task.sleep(nanoseconds: 400_000_000) }
        }
        guard hasText() else {
            copy(text)
            return .pasteNeeded("WhatsApp didn't accept the text. It's on the clipboard: press ⌘V, then Return.")
        }

        // Senden: Return an WhatsApp; kommt das nicht an, als echte Taste, solange WhatsApp vorne ist
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        pressReturn(pid: ready.pid)
        try? await Task.sleep(nanoseconds: 600_000_000)
        SendLog.add("after Return to app: text still there \(hasText())")
        if hasText(), frontmostIsWhatsApp() {
            postKey(36, flags: [])
            try? await Task.sleep(nanoseconds: 600_000_000)
            SendLog.add("after real Return: text still there \(hasText())")
        }
        let sent = !hasText()
        back.activate()
        return sent ? .sent : .pasteNeeded("The text is in WhatsApp but wasn't sent: press Return.")
    }

    /// Klickt den Chat in der Chatliste links an (nur sichtbare Einträge). true, wenn genau ein Eintrag passte.
    /// Die Einträge heißen "Name, letzte Nachricht, Uhrzeit …"; gezählt wird nur ein Name am Anfang.
    static func openFromChatList(_ c: Conversation, pid: pid_t) -> Bool {
        var n = 0
        return openFromChatList(c, pid: pid, press: true, count: &n)
    }

    static func openFromChatList(_ c: Conversation, pid: pid_t, press: Bool, count: inout Int) -> Bool {
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        guard let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute) else { return false }
        let fieldX = composeField(in: w)?.axFrame?.minX ?? ((w.axFrame?.minX ?? 0) + 400)
        let name = c.name.lowercased().trimmingCharacters(in: .whitespaces)
        guard name.count >= 2 else { return false }
        var hits: [AXUIElement] = []
        var queue = [w], seen = 0
        while !queue.isEmpty, seen < 5000 {
            let el = queue.removeFirst(); seen += 1
            if let f = el.axFrame, f.maxX < fieldX, f.height >= 40, f.height <= 120, f.width > 150 {
                var actions: CFArray?
                AXUIElementCopyActionNames(el, &actions)
                if ((actions as? [String]) ?? []).contains(kAXPressAction) {
                    let texts = [el.attribute(kAXDescriptionAttribute) as String?, el.attribute(kAXTitleAttribute) as String?]
                        .compactMap { $0?.lowercased().trimmingCharacters(in: .whitespaces) }
                        .map { String($0.unicodeScalars.filter { !(0x200E...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) }) }
                    if texts.contains(where: { $0 == name || $0.hasPrefix(name + ",") || $0.hasPrefix(name + " ,") }) {
                        hits.append(el)
                        continue
                    }
                }
            }
            queue.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        count = hits.count
        if press { SendLog.add("chat list matches: \(hits.count)") }
        guard hits.count == 1 else { return false }
        return press ? AXUIElementPerformAction(hits[0], kAXPressAction as CFString) == .success : true
    }

    static func listMatches(_ c: Conversation, pid: pid_t) -> Int {
        var n = 0
        _ = openFromChatList(c, pid: pid, press: false, count: &n)
        return n
    }

    /// Eingabefeld des offenen Chats: das unterste beschreibbare Textfeld im Fenster (nicht die Suche oben links).
    static func composeField(in window: AXUIElement) -> AXUIElement? {
        var queue = [window], seen = 0
        var best: (el: AXUIElement, y: CGFloat)?
        while !queue.isEmpty, seen < 3000 {
            let el = queue.removeFirst(); seen += 1
            if el.role == "AXTextArea", let f = el.axFrame, f.width > 150 {
                var settable = DarwinBoolean(false)
                AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable)
                if settable.boolValue, f.minY > (best?.y ?? -.infinity) { best = (el, f.minY) }
            }
            queue.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        return best?.el
    }

    /// Ist oben genau dieser Chat offen? Verglichen wird nur der Chattitel, nie die Mitgliederzeile darunter
    /// (dort steht in jeder Gruppe "…, You", das hat einmal den eigenen Chat mit einer Gruppe verwechselt).
    static func chatHeader(in window: AXUIElement, field: AXUIElement, matches c: Conversation) -> Bool {
        guard let title = chatTitle(in: window, field: field) else { return false }
        return ChatHeaderMatch.matches(title: title, name: c.name, number: c.handle)
    }

    /// Titel des offenen Chats: die Beschreibung des Kopfzeilen-Knopfs oben links über dem Verlauf (Name, darunter
    /// als Wert der Status oder die Mitglieder). Die Anruf-Knöpfe liegen weiter rechts.
    static func chatTitle(in window: AXUIElement, field: AXUIElement) -> String? {
        guard let wf = window.axFrame, let ff = field.axFrame else { return nil }
        var queue = [window], seen = 0
        var best: (title: String, x: CGFloat)?
        while !queue.isEmpty, seen < 3000 {
            let el = queue.removeFirst(); seen += 1
            if el.role == "AXButton", let f = el.axFrame, f.minY >= wf.minY, f.minY < wf.minY + 40, f.height < 60,
               f.minX >= ff.minX - 60, f.minX <= ff.minX + 60, let d = el.attribute(kAXDescriptionAttribute) as String?, !d.isEmpty,
               f.minX < (best?.x ?? .infinity) {
                best = (d, f.minX)
            }
            queue.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        return best?.title
    }

    /// Diagnose (--wa-header-probe): Texte der Kopfzeile mit Position, dazu das Urteil der Prüfung für den eigenen Chat.
    @MainActor
    static func headerProbe() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first else { print("not running"); return }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute), let wf = w.axFrame else { print("no window"); return }
        let field = composeField(in: w)
        print("compose field: \(field != nil)")
        let fx = field?.axFrame?.minX ?? wf.minX + wf.width * 0.43
        var queue = [w], seen = 0
        while !queue.isEmpty, seen < 4000 {
            let el = queue.removeFirst(); seen += 1
            if el.role == "AXButton", let f = el.axFrame, f.minY >= wf.minY, f.minY < wf.minY + 40, f.height < 60, f.minX >= fx - 60 {
                for (k, v) in [("desc", el.attribute(kAXDescriptionAttribute) as String?), ("title", el.attribute(kAXTitleAttribute) as String?),
                               ("value", el.attribute(kAXValueAttribute) as String?)] {
                    guard let v, !v.isEmpty else { continue }
                    print("\(el.role ?? "?") \(k) y \(Int(f.minY - wf.minY)) x \(Int(f.minX - fx)) h \(Int(f.height)) w \(Int(f.width)): \(v.prefix(80))")
                }
            }
            queue.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        let d = UserDefaults.standard
        let me = Conversation(channel: .whatsapp, chatID: d.string(forKey: "meetingChatJID") ?? "", name: d.string(forKey: "meetingChatName") ?? "",
                              isGroup: false, handle: d.string(forKey: "meetingChatNumber") ?? "", messages: [])
        if let field { print("title found: \(chatTitle(in: w, field: field) != nil) · self chat open: \(chatHeader(in: w, field: field, matches: me))") }
    }

    /// Diagnose (--wa-self-probe): eigenen Chat per Link öffnen und zeigen, wie Kopfzeile und Listeneintrag heißen.
    /// Gibt nur Namensteile aus (bis zum ersten Komma), keine Nachrichten.
    static func selfProbe(number: String) async {
        NSWorkspace.shared.open(URL(string: "whatsapp://send?phone=\(number.filter(\.isNumber))")!)
        try? await Task.sleep(for: .seconds(3))
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first else { print("not running"); return }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute), let wf = w.axFrame else { print("no window"); return }
        let fx = composeField(in: w)?.axFrame?.minX ?? wf.minX + 400
        var queue = [w], seen = 0
        while !queue.isEmpty, seen < 4000 {
            let el = queue.removeFirst(); seen += 1
            if let f = el.axFrame {
                for v in [el.attribute(kAXDescriptionAttribute) as String?, el.attribute(kAXTitleAttribute) as String?] {
                    guard let v, !v.isEmpty else { continue }
                    let head = String(v.split(separator: ",").first ?? "").prefix(60)
                    if f.minY < wf.minY + 110, f.minX >= fx - 40 { print("header \(el.role ?? "?"): \(head)") }
                    let l = head.lowercased()
                    if f.maxX < fx, l.contains("you") || l.contains("du") || l.contains("ich") || l.contains("(") { print("list \(el.role ?? "?"): \(head)") }
                }
            }
            queue.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
    }

    /// Die zuletzt gesendete eigene Nachricht im offenen Chat anpinnen (Kontextmenü "Pin", Dauer möglichst lang).
    /// `marker`: Text, den die Nachricht enthalten muss (Sicherheit: nie eine falsche Nachricht anpinnen).
    @discardableResult
    static func pinLastMessage(marker: String) async -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first else { return false }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute), let wf = w.axFrame,
              let field = composeField(in: w), let ff = field.axFrame else { SendLog.add("pin: no window"); return false }
        // Nur im eigenen Chat anpinnen
        guard let title = chatTitle(in: w, field: field),
              ChatHeaderMatch.matches(title: title, name: "You", number: UserDefaults.standard.string(forKey: "meetingChatNumber") ?? "")
        else { SendLog.add("pin: own chat not open"); return false }
        var queue = [w], seen = 0
        var best: (AXUIElement, CGRect)?
        while !queue.isEmpty, seen < 6000 {
            let el = queue.removeFirst(); seen += 1
            if let f = el.axFrame, f.minX >= ff.minX - 60, f.minY > wf.minY + 60, f.maxY < ff.minY, f.height > 20 {
                var names: CFArray?
                AXUIElementCopyActionNames(el, &names)
                if ((names as? [String]) ?? []).contains("AXShowMenu"), best.map({ f.maxY > $0.1.maxY }) ?? true { best = (el, f) }
            }
            queue.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        guard let (msg, _) = best else { SendLog.add("pin: no message found"); return false }
        let desc = ((msg.attribute(kAXDescriptionAttribute) as String?) ?? "") + ((msg.attribute(kAXValueAttribute) as String?) ?? "")
        guard desc.contains(marker) else { SendLog.add("pin: last message is not the list"); return false }
        AXUIElementPerformAction(msg, "AXShowMenu" as CFString)
        try? await Task.sleep(for: .milliseconds(600))
        func clean(_ t: String) -> String {
            String(t.unicodeScalars.filter { !(0x200E...0x200F).contains($0.value) }).trimmingCharacters(in: .whitespaces)
        }
        func find(_ root: AXUIElement, role: String, where ok: (String) -> Bool) -> AXUIElement? {
            var q = [root], n = 0
            while !q.isEmpty, n < 5000 {
                let el = q.removeFirst(); n += 1
                if el.role == role, let t = (el.attribute(kAXTitleAttribute) as String?) ?? (el.attribute(kAXDescriptionAttribute) as String?),
                   ok(clean(t)) { return el }
                q.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
            }
            return nil
        }
        guard let item = find(ax, role: "AXMenuItem", where: { $0 == "Pin" || $0 == "Anpinnen" || $0 == "Fixieren" }) else {
            SendLog.add("pin: no Pin menu item")
            if frontmostIsWhatsApp() { postKey(53, flags: []) }
            return false
        }
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        try? await Task.sleep(for: .milliseconds(900))
        // Dialog: Dauer wählen (am längsten) und bestätigen; bei voller Liste "Ersetzen"
        if let longest = find(ax, role: "AXRadioButton", where: { $0.contains("30") }) ?? find(ax, role: "AXButton", where: { $0.contains("30") }) {
            AXUIElementPerformAction(longest, kAXPressAction as CFString)
            try? await Task.sleep(for: .milliseconds(300))
        }
        for _ in 0..<2 {
            if let confirm = find(ax, role: "AXButton", where: { ["Pin", "Anpinnen", "Fixieren", "Replace", "Ersetzen", "OK"].contains($0) }) {
                AXUIElementPerformAction(confirm, kAXPressAction as CFString)
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
        // Für die Diagnose: welche Schaltflächen ein Dialog noch zeigt (nur Beschriftungen)
        var labels: [String] = []
        var q = [ax], n = 0
        while !q.isEmpty, n < 3000 {
            let el = q.removeFirst(); n += 1
            if el.role == "AXButton" || el.role == "AXRadioButton", let t = el.attribute(kAXTitleAttribute) as String?, !t.isEmpty, labels.count < 12 {
                labels.append(clean(t))
            }
            q.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        SendLog.add("pin: done, buttons now: \(labels.joined(separator: " | "))")
        return true
    }

    /// Diagnose (--wa-pin-probe): im eigenen Chat das Kontextmenü der letzten Nachricht öffnen, die Einträge
    /// ausgeben und mit esc wieder schließen. Sendet und ändert nichts. Gibt keine Nachrichtentexte aus.
    static func pinProbe(number: String) async {
        NSWorkspace.shared.open(URL(string: "whatsapp://send?phone=\(number.filter(\.isNumber))")!)
        try? await Task.sleep(for: .seconds(3))
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first else { print("not running"); return }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute), let wf = w.axFrame,
              let field = composeField(in: w), let ff = field.axFrame else { print("no window/field"); return }
        var queue = [w], seen = 0
        var candidates: [(AXUIElement, CGRect, String)] = []
        while !queue.isEmpty, seen < 6000 {
            let el = queue.removeFirst(); seen += 1
            if let f = el.axFrame, f.minX >= ff.minX - 60, f.minY > wf.minY + 60, f.maxY < ff.minY, f.height < 400, f.height > 20 {
                var names: CFArray?
                AXUIElementCopyActionNames(el, &names)
                let acts = (names as? [String]) ?? []
                if acts.contains("AXShowMenu") {
                    let d = (el.attribute(kAXDescriptionAttribute) as String?) ?? ""
                    candidates.append((el, f, "\(el.role ?? "?") desc \(d.count) chars, first word: \(d.split(separator: " ").first ?? "")"))
                }
            }
            queue.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        print("menu-capable elements in message area: \(candidates.count)")
        for c in candidates.suffix(6) { print("  y=\(Int(c.1.minY)) h=\(Int(c.1.height)) \(c.2)") }
        guard let last = candidates.max(by: { $0.1.maxY < $1.1.maxY }) else { return }
        AXUIElementPerformAction(last.0, "AXShowMenu" as CFString)
        try? await Task.sleep(for: .milliseconds(700))
        // Menüs hängen am App-Element
        var items: [String] = []
        var q2: [AXUIElement] = [ax], n = 0
        while !q2.isEmpty, n < 4000 {
            let el = q2.removeFirst(); n += 1
            if el.role == "AXMenuItem", let t = el.attribute(kAXTitleAttribute) as String?, !t.isEmpty { items.append(t) }
            q2.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        print("menu items: \(items.joined(separator: " | "))")
        if frontmostIsWhatsApp() { postKey(53, flags: []) }
    }

    static func frontmostIsWhatsApp() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == whatsAppBundle
    }

    /// Echte Taste an die vorderste App (nur aufrufen, wenn WhatsApp vorne ist).
    static func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Mausklick an eine Bildschirmposition (Koordinaten wie bei Bedienungshilfen: oben links = 0,0).
    static func click(at p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }

    @MainActor
    static func probeField() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first else {
            print("WhatsApp not running"); return
        }
        print("WhatsApp active: \(app.isActive), bundle version: \(Bundle(url: app.bundleURL!)?.infoDictionary?["CFBundleShortVersionString"] ?? "?")")
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        if let f = ax.element(kAXFocusedUIElementAttribute) {
            print("focused: role \(f.role ?? "?"), frame \(f.axFrame.map { "\(Int($0.width))x\(Int($0.height)) at y \(Int($0.minY))" } ?? "-"), text \(f.textContent.map { "\($0.count) chars" } ?? "unreadable")")
        } else { print("focused: none") }
        var windows: [AXUIElement] = ax.attribute(kAXWindowsAttribute) ?? []
        if windows.isEmpty, let w = ax.element(kAXFocusedWindowAttribute) ?? ax.element(kAXMainWindowAttribute) { windows = [w] }
        print("windows: \(windows.count)")
        for w in windows.prefix(2) {
            var queue = [w], seen = 0
            while !queue.isEmpty, seen < 4000 {
                let el = queue.removeFirst(); seen += 1
                let role = el.role ?? ""
                if ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role) {
                    var settable = DarwinBoolean(false)
                    AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable)
                    let sub: String = el.attribute(kAXSubroleAttribute) ?? ""
                    let desc: String = el.attribute(kAXDescriptionAttribute) ?? ""
                    let ph: String = el.attribute("AXPlaceholderValue") ?? ""
                    print("  \(role)/\(sub) frame \(el.axFrame.map { "\(Int($0.width))x\(Int($0.height)) at x \(Int($0.minX)) y \(Int($0.minY))" } ?? "-") text \(el.textContent.map { "\($0.count) chars" } ?? "unreadable") settable \(settable.boolValue) desc \(desc.count) chars placeholder \(ph.count) chars")
                }
                let children: [AXUIElement] = el.attribute(kAXChildrenAttribute) ?? []
                queue.append(contentsOf: children)
            }
            print("  scanned \(seen) elements")
            // Chatliste links: Elemente mit Aktion, deren Beschreibung einen Chatnamen enthält
            if let field = composeField(in: w), let ff = field.axFrame {
                let all = MessageSources.whatsApp(names: ContactNames())
                let names = all.map { $0.name.lowercased() }.filter { $0.count >= 3 }
                var q = [w], n = 0, rows = 0, withName = 0
                var roles: [String: Int] = [:]
                while !q.isEmpty, n < 5000 {
                    let el = q.removeFirst(); n += 1
                    if let f = el.axFrame, f.maxX < ff.minX, f.height >= 40, f.height <= 120, f.width > 150 {
                        var actions: CFArray?
                        AXUIElementCopyActionNames(el, &actions)
                        let acts = (actions as? [String]) ?? []
                        let texts = [el.attribute(kAXDescriptionAttribute) as String?, el.attribute(kAXTitleAttribute) as String?, el.attribute(kAXValueAttribute) as String?].compactMap { $0?.lowercased() }
                        let hit = names.contains { nm in texts.contains { $0.contains(nm) } }
                        rows += 1; if hit { withName += 1 }
                        roles["\(el.role ?? "?")/\(acts.contains("AXPress") ? "press" : "-")/\(hit ? "name" : "-")", default: 0] += 1
                    }
                    q.append(contentsOf: (el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? [])
                }
                print("  sidebar candidates \(rows), with a chat name \(withName), elements scanned \(n)")
                for (k, v) in roles.sorted(by: { $0.value > $1.value }) { print("    \(k): \(v)") }
            }
            // Welche Chats sich über die Liste öffnen ließen (nur zählen, nichts anklicken)
            if let app2 = NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundle).first {
                let all = MessageSources.whatsApp(names: ContactNames())
                var ok = 0
                for c in all where listMatches(c, pid: app2.processIdentifier) == 1 { ok += 1 }
                print("  chats that the visible list would open: \(ok) of \(all.count)")
            }
            if let field = composeField(in: w) {
                let convs = MessageSources.whatsApp(names: ContactNames()).filter { !$0.isGroup }
                let hits = convs.filter { chatHeader(in: w, field: field, matches: $0) }
                print("  compose field found · header matches \(hits.count) of \(convs.count) direct chats")
            } else { print("  compose field NOT found") }
            // Kopfzeile: Texte oben im Fenster, abgeglichen mit den Namen aller Chats (nur Treffer zählen)
            let names = Set(MessageSources.whatsApp(names: ContactNames()).map { $0.name.lowercased() })
            guard let wf = w.axFrame else { continue }
            var q2 = [w], n2 = 0
            while !q2.isEmpty, n2 < 4000 {
                let el = q2.removeFirst(); n2 += 1
                if let f = el.axFrame, f.minY < wf.minY + 110, f.minX > wf.minX + 250 {
                    let role = el.role ?? ""
                    for (k, v) in [("value", el.attribute(kAXValueAttribute) as String?), ("title", el.attribute(kAXTitleAttribute) as String?),
                                   ("desc", el.attribute(kAXDescriptionAttribute) as String?)] {
                        guard let v, !v.isEmpty else { continue }
                        let hit = names.contains(v.lowercased()) || names.contains { !$0.isEmpty && v.lowercased().contains($0) && $0.count >= 3 }
                        print("  top \(role) \(k) \(v.count) chars at x \(Int(f.minX)) y \(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) nameHit \(hit)")
                    }
                }
                let children: [AXUIElement] = el.attribute(kAXChildrenAttribute) ?? []
                q2.append(contentsOf: children)
            }
        }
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

/// Schritte des letzten WhatsApp-Sendens (ohne Inhalte) in send.log im Support-Ordner, zur Fehlersuche.
enum SendLog {
    static var url: URL { AppSettings.supportDir.appendingPathComponent("send.log") }
    static func reset() { try? "".write(to: url, atomically: true, encoding: .utf8) }
    static func add(_ line: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        guard let h = try? FileHandle(forWritingTo: url) else { try? (stamp + " " + line + "\n").write(to: url, atomically: true, encoding: .utf8); return }
        h.seekToEndOfFile(); h.write(Data((stamp + " " + line + "\n").utf8)); try? h.close()
    }
}
