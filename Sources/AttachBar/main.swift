import AppKit
import AttachBarCore
import Combine

setvbuf(stdout, nil, _IONBF, 0)   // Diagnose-Ausgaben sofort schreiben

// Aufnahme fürs Produktvideo: nur eine Szene mit erfundenem Chat, sonst nichts (kein Menü, keine Tastenabfrage).
if CommandLine.arguments.contains("--demo-video") { DemoVideo.run() }

// Claude-Connector: die Claude-App startet "AttachBar --mcp" (MCP über stdin/stdout, sonst keine Ausgabe).
if CommandLine.arguments.contains("--mcp") { MCPBridge.run() }

// Die Chrome-Erweiterung gibt es nicht mehr. Startet eine alte Registrierung uns noch, sofort beenden.
if CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("chrome-extension://") })
    || CommandLine.arguments.contains("--native-host") {
    exit(0)
}

// Diagnosen lesen echte Chats, Mails und Kalender mit den Rechten von AttachBar. In veröffentlichten Fassungen gibt es
// sie deshalb nicht, sonst könnte jedes Programm auf dem Mac darüber an diese Daten kommen.
// Zum Entwickeln: DIAGNOSTICS=1 scripts/build-app.sh
#if !DIAGNOSTICS
let publicFlags: Set<String> = ["--demo", "--open-inbox"]
if let flag = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("--") && !publicFlags.contains($0) }) {
    print("Unknown option \(flag). Diagnostics need a build with DIAGNOSTICS=1.")
    exit(2)
}
#endif

#if DIAGNOSTICS
if CommandLine.arguments.contains(where: { $0.hasPrefix("--voice-") }) { MainActor.assumeIsolated { VoiceBench.run() } }
if CommandLine.arguments.contains("--idle-check") { MainActor.assumeIsolated { IdleCheck.run() } }
#endif

// Diagnose: Zustand von Schlüsselbund und verschlüsselten Dateien, nur Namen und Anzahlen, ohne Dialog.
if CommandLine.arguments.contains("--storage-check") {
    print("folder: \(AppSettings.supportDir.lastPathComponent)")
    print("keychain: \(Keychain.isLocked ? "locked" : "open"), in keychain: \(Keychain.isInKeychain)")
    print("google key: \(Keychain.get("google-api-key") != nil), memory key: \(Keychain.get("memory-key") != nil)")
    switch SealedStore.load([TodoItem].self, "todos") {
    case .locked: print("todos: locked")
    case .none: print("todos: none")
    case .value(let l): print("todos: \(l.count)")
    }
    print("memory: \(MainActor.assumeIsolated { MemoryController.stats() })")
    exit(0)
}

if CommandLine.arguments.contains("--wa-pin-probe") {
    Task { @MainActor in
        await MessageSender.pinProbe(number: UserDefaults.standard.string(forKey: "meetingChatNumber") ?? "")
        exit(0)
    }
    RunLoop.main.run()
}

// Diagnose: AttachBar --wa-header-probe zeigt die Kopfzeile des gerade offenen WhatsApp-Chats (nur die obersten
// 70 Punkte: Chatname, Mitglieder, Status; keine Nachrichten). Nichts wird angeklickt oder gesendet.
if CommandLine.arguments.contains("--wa-header-probe") {
    MainActor.assumeIsolated { MessageSender.headerProbe() }
    exit(0)
}

if CommandLine.arguments.contains("--wa-self-probe") {
    Task { @MainActor in
        await MessageSender.selfProbe(number: UserDefaults.standard.string(forKey: "meetingChatNumber") ?? "")
        exit(0)
    }
    RunLoop.main.run()
}

// Diagnose: AttachBar --link-debug "Text" zeigt Suchbegriffe, Mail-Treffer (Anzahl) und die Links darin (nur Links).
if let i = CommandLine.arguments.firstIndex(of: "--link-debug"), i + 1 < CommandLine.arguments.count {
    LinkDebug.run(CommandLine.arguments[i + 1])
}

// Diagnose: AttachBar --assistant-debug "Text" zeigt, welche Fundstellen der Assistent lokal findet (ohne Netz).
if let i = CommandLine.arguments.firstIndex(of: "--assistant-debug"), i + 1 < CommandLine.arguments.count {
    AssistantDebug.run(CommandLine.arguments[i + 1])
}

// Diagnose: AttachBar --complete-debug "Text" ["Text" …] testet die Vervollständigung einmal (mit Kalender).
if let i = CommandLine.arguments.firstIndex(of: "--complete-debug"), i + 1 < CommandLine.arguments.count {
    CompletionDebug.run(Array(CommandLine.arguments[(i + 1)...]))
}

// Diagnose: AttachBar --find-debug "Text" ["Text" …] zeigt, welche Dateien die Vorschläge beim Tippen bringen
// (Absicht, Suchbegriffe, Punkte, Grund). Mit --search sucht es wie das Suchfeld der Schnellauswahl.
if let i = CommandLine.arguments.firstIndex(of: "--find-debug"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated {
        let settings = AppSettings.shared
        let rules = settings.rules
        let index = ImageIndex.readSnapshot()
        let df = DateFormatter(); df.dateFormat = "dd.MM. HH:mm"
        for text in CommandLine.arguments[(i + 1)...] where !text.hasPrefix("--") {
            let t0 = Date()
            let found: [Candidate]
            if CommandLine.arguments.contains("--search") {
                let dirs: [Candidate] = CandidateFinder.searchFolders(text, folders: settings.folders, rules: rules, limit: 4)
                let files: [Candidate] = CandidateFinder.search(text, folders: settings.folders, context: SearchContext(rules: rules, index: index), limit: 8)
                found = dirs + files
                print("\n» \(text)  [Suchfeld, \(dirs.count) Ordner]")
            } else {
                let intent = KeywordIntentClassifier(rules: rules).classifySync(text, categories: rules.categories)
                let cat = intent.flatMap { rules.category(id: $0.categoryID) } ?? rules.fallback
                let q = ContentQuery(text: text, rules: rules)
                found = CandidateFinder.find(category: cat, folders: settings.folders,
                                             context: SearchContext(rules: rules, query: q, index: index), limit: 6)
                print("\n» \(text)  [\(cat.id)] Begriffe: \(q.terms.map { $0.joined(separator: "/") })")
            }
            print("  \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            for c in found {
                let info = index[c.url.path]
                print(String(format: "  %4.1f  ", c.score) + "\(df.string(from: c.modified))  \(c.isFolder ? "[Ordner]" : (c.hint ?? "-"))  \(c.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))"
                      + (info == nil ? "  (nicht im Index)" : ""))
            }
        }
    }
    exit(0)
}

// Diagnose: AttachBar --folder-debug <Ordner> [Suchtext] zeigt, was die Schnellauswahl in einem geöffneten Ordner listet.
if let i = CommandLine.arguments.firstIndex(of: "--folder-debug"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated {
        let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        let text: String = i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : ""
        let t0 = Date()
        let found: [Candidate] = CandidateFinder.contents(of: folder, query: text, rules: AppSettings.shared.rules)
        print("\(found.count) Einträge, \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        for c in found.prefix(12) {
            print("  \(c.isFolder ? "[Ordner]" : "        ")  \(PickerFormat.folder(c.url)) › \(c.name)")
        }
    }
    exit(0)
}
// Diagnose: AttachBar --chat-debug prüft für das WhatsApp-/Nachrichten-Fenster Schritt für Schritt, ob Antworten kämen.
// Zeigt nur Ja/Nein und Zahlen, keine Inhalte. Kein Modell, nichts gesendet.
// Diagnose: AttachBar --wa-ids zählt, wie WhatsApp Chats kennzeichnet (Telefonnummer oder @lid), welche Tabellen
// Kennungen zuordnen und ob Bilder gefunden werden. Nur Zahlen und Spaltennamen, keine Inhalte.
if CommandLine.arguments.contains("--wa-ids") {
    print(MessageSources.idDiagnose())
    exit(0)
}

// Diagnose: AttachBar --wa-field-probe zeigt, wie WhatsApp sein Eingabefeld meldet (Rolle, Größe, ob Text lesbar und
// setzbar ist). Keine Inhalte, nichts wird geschrieben oder gesendet.
if CommandLine.arguments.contains("--wa-field-probe") {
    MainActor.assumeIsolated { MessageSender.probeField() }
    exit(0)
}


if CommandLine.arguments.contains("--chat-debug") {
    MainActor.assumeIsolated {
        let apps = NSWorkspace.shared.runningApplications.filter { ReplyPrompt.chatApps.contains($0.bundleIdentifier ?? "") }
        print("Chat-Apps offen: \(apps.map { $0.bundleIdentifier ?? "?" })")
        let settings = AppSettings.shared
        print("Einstellungen: Antworten \(settings.assistantReplies), Bildschirm \(settings.assistantUseScreen)")
        for app in apps {
            let pid: pid_t = app.processIdentifier
            for budget: TimeInterval in [0.15, 0.4, 1.0] {
                let t0 = Date()
                let probe: String = ScreenContext.read(pid: pid, budget: budget, limit: 3000, markOwn: true)
                print("  Budget \(Int(budget * 1000)) ms: \(probe.count) Zeichen, \(probe.split(separator: "\n").count) Zeilen, \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            }
            let screen: String = ScreenContext.read(pid: pid, limit: 3000, markOwn: true)
            let axApp: AXUIElement = AXUIElementCreateApplication(pid)
            let title: String = axApp.element(kAXFocusedWindowAttribute)?.attribute(kAXTitleAttribute) ?? ""
            print("\n\(app.localizedName ?? "?"): Bildschirmtext \(screen.count) Zeichen, Fenstertitel \(title.count) Zeichen")
            var kind = "nichts erkannt"
            if let last = ReplyPrompt.lastMessage(in: screen) {
                switch last {
                case .own: kind = "eigene Nachricht"
                case .incoming(let m): kind = "eingehend (\(m.count) Zeichen)"
                case .unknown(let m): kind = "unklar (\(m.count) Zeichen)"
                }
            }
            print("  Letzte Nachricht auf dem Bildschirm: \(kind)")
            let safe: Set<String> = ["Message", "message", "from", "Your", "Ich:", "Nachricht", "von", "Deine", "You", "sent", "Sent",
                                     "Received", "received", "Today", "Heute", "Yesterday", "unread", "messages", "Voice", "Photo", "Sticker"]
            if CommandLine.arguments.contains("--raw-tail") { for line in screen.split(separator: "\n").suffix(4) { print("    RAW: \(line)") } }
            for line in screen.split(separator: "\n").suffix(8) {
                let words: [String] = line.split(separator: " ").prefix(4).map { w in safe.contains(String(w)) ? String(w) : "X" }
                print("    \(words.joined(separator: " ")) … (\(line.split(separator: ",").count) Teile, \(line.count) Zeichen)")
            }
            let names = ContactNames()
            let all: [Conversation] = MessageSources.iMessages(names: names) + MessageSources.whatsApp(names: names)
            print("  Chats aus der Datenbank: \(all.count)")
            guard let c = ChatMatch.best(in: all, screen: screen, window: title) else { print("  Chat zugeordnet: NEIN"); continue }
            let me = NSFullUserName().split(separator: " ").map(String.init)
            print("  Chat zugeordnet: ja · \(c.unanswered.count) unbeantwortet · Abschluss-Nachrichten: \(c.unanswered.map { Inbox.isCloser($0.text) }) · braucht Antwort laut Posteingang: \(Inbox.needsReply(c, myNames: me))")
        }
    }
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--chat-generate"), i + 1 < CommandLine.arguments.count {
    ChatGenerateDebug.run(CommandLine.arguments[i + 1])
}
if let i = CommandLine.arguments.firstIndex(of: "--rewrite-frames"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { RewriteFrames.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--setup-frames"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { SetupFrames.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--glow-frames"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { GlowFrames.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
    exit(0)
}
if CommandLine.arguments.contains("--llm-bench") { LLMBench.run() }
if let i = CommandLine.arguments.firstIndex(of: "--eval"), i + 1 < CommandLine.arguments.count {
    CompletionEvalRunner.run(CommandLine.arguments[i + 1])
}
// Diagnose: AttachBar --reply-eval <replies.json> prüft den Ton der Antwortvorschläge (nichts wird gesendet).
#if DIAGNOSTICS
if let i = CommandLine.arguments.firstIndex(of: "--apple-bench") {
    AppleBench.run(only: i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : nil)
}
#endif
if let i = CommandLine.arguments.firstIndex(of: "--reply-eval"), i + 1 < CommandLine.arguments.count {
    ReplyEvalRunner.run(CommandLine.arguments[i + 1])
}

// Diagnose: AttachBar --focus-debug zeigt, was AttachBar im fokussierten Textfeld der vordersten App sieht.
if CommandLine.arguments.contains("--focus-debug") {
    MainActor.assumeIsolated {
        Thread.sleep(forTimeInterval: 1.0)
        print("Bedienungshilfen:", AXIsProcessTrusted(), "vorne:", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")
        if let c = FocusMonitor().readAny(excluded: []) {
            print("Text vor Cursor: [\(c.textBeforeCaret.suffix(80))]  caretAtEnd: \(c.caretAtEnd)")
            print("caretRect:", c.caretRect.map { "\($0)" } ?? "nil", " fieldFrame:", c.fieldFrame.map { "\($0)" } ?? "nil")
        } else {
            print("readAny: nil (kein Textfeld erkannt)")
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            let t0 = Date()
            let screen = ScreenContext.read(pid: pid)
            let lines = screen.split(separator: "\n")
            print("Bildschirmtext: \(Int(Date().timeIntervalSince(t0) * 1000)) ms, \(lines.count) Zeilen, \(screen.count) Zeichen")
            for l in lines.suffix(4) { print("  …\(l.prefix(45))") }
        }
    }
    exit(0)
}

// Diagnose: AttachBar --screen-shape <bundle-id> zeigt nur die Form der letzten Zeilen im Fenster
// (erste Wörter, Namen und Inhalt ausgeblendet), um Chat-Formate zu erkennen.
if let i = CommandLine.arguments.firstIndex(of: "--screen-shape") {
    let bundle = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : "net.whatsapp.WhatsApp"
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { print("läuft nicht"); exit(1) }
    let text = ScreenContext.read(pid: app.processIdentifier, budget: 0.5)
    print("Zeichen: \(text.count)")
    for line in text.split(separator: "\n").suffix(10) {
        let head = line.split(separator: ",").first.map(String.init) ?? ""
        let words = head.split(separator: " ").prefix(3).map { w in
            ["Message", "from", "Your", "message", "Nachricht", "von", "Deine", "Du", "You", "sent", "Sent"].contains(String(w)) ? String(w) : "X"
        }
        print("\(words.joined(separator: " ")) … (\(line.split(separator: ",").count) Teile, \(line.count) Zeichen)")
    }
    exit(0)
}

// Diagnose: AttachBar --ghost-test "Text" zeigt den Text 6 s lang als grauen Vorschlag im fokussierten Feld vorne.
if let i = CommandLine.arguments.firstIndex(of: "--ghost-test") {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.accessory)
        let text = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : " und dann sehen wir weiter"
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        guard let c = FocusMonitor().readAny(excluded: []) else {
            let front = NSWorkspace.shared.frontmostApplication
            let app = AXUIElementCreateApplication(front?.processIdentifier ?? 0)
            var v: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &v)
            var role: CFTypeRef?
            if let el = v { AXUIElementCopyAttributeValue(el as! AXUIElement, kAXRoleAttribute as CFString, &role) }
            var sysFocus: CFTypeRef?
            let sysErr = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &sysFocus)
            var winV: CFTypeRef?
            let winErr = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &winV)
            var ownerPid: pid_t = 0
            var sysRole: CFTypeRef?
            if let e = sysFocus, CFGetTypeID(e) == AXUIElementGetTypeID() {
                AXUIElementGetPid(e as! AXUIElement, &ownerPid)
                AXUIElementCopyAttributeValue(e as! AXUIElement, kAXRoleAttribute as CFString, &sysRole)
            }
            print("systemweit pid:", ownerPid, "vorne pid:", front?.processIdentifier ?? 0, "Rolle:", sysRole as? String ?? "-",
                  NSRunningApplication(processIdentifier: ownerPid)?.bundleIdentifier ?? "-")
            print("systemweit:", sysErr.rawValue, "Fenster:", winErr.rawValue, (winV as? [AnyObject])?.count ?? -1)
            print("kein Textfeld; vorne:", front?.bundleIdentifier ?? "-", "AX-Fehler:", err.rawValue, "Rolle:", role as? String ?? "-",
                  "vertraut:", AXIsProcessTrusted())
            exit(1)
        }
        print("App:", c.appName, "caret:", c.caretRect.map { "\($0)" } ?? "nil", "field:", c.fieldFrame.map { "\($0)" } ?? "nil",
              "font:", c.caretFont.map { "\($0.name) \($0.size)" } ?? "nil", "Zeilenende:", c.lineEndsAtCaret)
        let g = GhostController()
        if let caret = c.caretRect {
            g.show(text, anchor: .inline(caret: caret, field: c.fieldFrame, font: c.caretFont))
        } else {
            print("kein Cursor-Rechteck: Kästchen-Anzeige")
            g.show(text, anchor: c.fieldFrame.map { .field($0) } ?? .mouse)
        }
        let end = Date().addingTimeInterval(6)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    }
    exit(0)
}

// Diagnose: AttachBar --inbox-debug zeigt Zugriff, Tabellen und offene Unterhaltungen (nur Namen, Kanal, Wartezeit).
if CommandLine.arguments.contains("--inbox-debug") {
    MainActor.assumeIsolated {
        print(MessageSources.diagnose())
        let names = ContactNames()
        let apple = AppleMail.load()
        print("Apple Mail: \(apple.conversations.count) offene Mail-Verläufe, \(apple.people.count) Mail-Kontakte, eigene Adressen: \(apple.myAddresses.count)")
        let all = MessageSources.iMessages(names: names) + MessageSources.whatsApp(names: names) + apple.conversations
        let me = NSFullUserName().split(separator: " ").map(String.init)
        let open = all.filter { Inbox.needsReply($0, myNames: me) }.sorted { Inbox.priority($0) > Inbox.priority($1) }
        print("Unterhaltungen (14 Tage): \(all.count), offen: \(open.count)")
        for c in open.prefix(25) {
            let tone = ToneProfile.build(for: c)
            print("  \(c.channel.label) · \(c.name.prefix(28)) · \(c.isGroup ? "Gruppe · " : "")\(c.unanswered.count) offen · "
                  + "\(c.waitingSince.map { Inbox.waitingLabel($0) } ?? "-") · Ton: \(tone.summary)")
        }
    }
    exit(0)
}

// Diagnose: AttachBar --match-debug prüft für jede offene Mail, ob eine Outlook-artige Antwort (zitierter Kopf)
// wieder genau dieser Mail zugeordnet wird. Zeigt nur Treffer/Fehler, keine Inhalte. Kein Modell, nichts gesendet.
if CommandLine.arguments.contains("--match-debug") {
    MainActor.assumeIsolated {
        let mails = AppleMail.load().conversations
        var ok = 0, wrong = 0, missed = 0
        for c in mails {
            guard let last = c.messages.last(where: { !$0.isFromMe }) else { continue }
            let head: String = "From: " + c.name + " <" + c.handle + ">\nDate: today\nSubject: Re: " + c.subject
            let withHeader: String = "\n\nBest,\nMe\n________________\n" + head + "\n\n" + last.text
            let cut: Int = min(12, last.text.count)
            let headerless: String = "\n\n" + String(last.text.dropFirst(cut))
            for (v, a) in [("header", withHeader), ("noheader", headerless)] {
                let header: MailMatch.Header = MailMatch.header(a)
                let got: String? = MailMatch.best(in: mails, header: header, original: MailPrompt.original(a))?.id
                if got == c.id { ok += 1 } else if got == nil { missed += 1 } else {
                    wrong += 1
                    let o = mails.first { $0.id == got }
                    let sameSender: Bool = o?.handle == c.handle
                    let sameSubject: Bool = MailMatch.normalizeSubject(o?.subject ?? "") == MailMatch.normalizeSubject(c.subject)
                    let sameStart: Bool = String(o?.messages.last?.text.prefix(80) ?? "") == String(last.text.prefix(80))
                    print("falsch (\(v)): gleicher Absender \(sameSender), gleicher Betreff \(sameSubject), gleicher Textanfang \(sameStart), Länge \(last.text.count)")
                }
            }
        }
        print("Mails: \(mails.count) · richtig: \(ok) · keine Zuordnung: \(missed) · falsch: \(wrong)")
    }
    exit(0)
}

// Diagnose: AttachBar --mail-send-check sucht jede offene Mail in Apple Mail wie beim Antworten, sendet aber nichts.
if CommandLine.arguments.contains("--mail-send-check") {
    MainActor.assumeIsolated {
        for c in AppleMail.load().conversations.prefix(CommandLine.arguments.contains("--dry") ? 2 : 8) {
            let t = Date()
            let r = AppleMail.messageRef(c.chatID)
            do {
                let subject = CommandLine.arguments.contains("--dry") ? try AppleMail.dryReply(c.chatID) : try AppleMail.check(c.chatID)
                print("OK  \(c.name.prefix(24)) · box=\(r?.box ?? "?") · \(String(format: "%.1f", Date().timeIntervalSince(t))) s · \(subject.prefix(30))")
            } catch {
                print("ERR \(c.name.prefix(24)) · box=\(r?.box ?? "?") · \(String(format: "%.1f", Date().timeIntervalSince(t))) s · \(error)")
            }
        }
    }
    exit(0)
}

// Diagnose: AttachBar --mail-html-draft baut eine Antwort wie beim Senden (HTML, Signatur, Zitat), speichert sie nur
// als Entwurf, zeigt den HTML-Teil und löscht den Entwurf wieder. Es wird nichts gesendet.
if CommandLine.arguments.contains("--mail-html-draft") {
    MainActor.assumeIsolated {
        let snap = AppleMail.load()
        AppleMail.signatures = snap.signatures
        for (k, v) in snap.signatures { print("Signatur \(k.split(separator: "@").last ?? ""): \(MIMEText.stripHTML(v).replacingOccurrences(of: "\n", with: " ").prefix(140))") }
        guard let c = snap.conversations.first else { print("keine offene Mail"); return }
        do {
            let src = try AppleMail.reply(c, text: "Hi,\n\nthanks a lot, this works well for me and I will send it tomorrow.\n\nBest\nAlex Berger / Analyst\nTel.: 1", draftOnly: true)
            if let r = src.range(of: "<html") { print(src[r.lowerBound...].prefix(3000)) } else { print(src.prefix(1500)) }
        } catch { print("Fehler: \(error)") }
    }
    exit(0)
}

// Diagnose: AttachBar --outlook-probe zeigt die Ordnerstruktur von Outlook (nur Namen und Größen, keine Inhalte).
if CommandLine.arguments.contains("--outlook-probe") {
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Group Containers/UBF8T346G9.Office/Outlook")
    if let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) {
        var n = 0
        for case let u as URL in e {
            let depth = u.pathComponents.count - base.pathComponents.count
            if depth > 4 { e.skipDescendants(); continue }
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            print(String(repeating: "  ", count: depth) + u.lastPathComponent + (size > 0 ? " (\(size / 1024) KB)" : ""))
            n += 1
            if n > 120 { break }
        }
    } else { print("kein Zugriff auf", base.path) }
    exit(0)
}

// Diagnose: AttachBar --address-debug "Niklas Hartung: " […] zeigt, welche Adresse ergänzt würde (Kontakte + Mail-Verlauf).
if let i = CommandLine.arguments.firstIndex(of: "--address-debug") {
    let entries = ContactsSource().addressEntries() + AddressBookSource.mailEntries()
    let book = AddressBook(entries)
    print("Adressbuch: \(book.entries.count) Adressen (\(entries.filter(\.inContacts).count) aus Kontakten)")
    for t in CommandLine.arguments[(i + 1)...] {
        let r = book.completion(for: t)
        print("[\(t)] -> \(r.map { "⟨\($0.text)⟩ (\($0.entry.name), gesendet \($0.entry.sent), erhalten \($0.entry.received))" } ?? "nichts")")
    }
    exit(0)
}

// Diagnose: AttachBar --mail-probe zeigt Apple-Mail-Versionen, Tabellen und Postfächer (nur Namen, keine Inhalte).
if CommandLine.arguments.contains("--mail-probe") {
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mail")
    let dirs = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
    print("Mail-Ordner:", dirs.sorted())
    if let v = dirs.filter({ $0.hasPrefix("V") }).sorted(by: { $0.count == $1.count ? $0 < $1 : $0.count < $1.count }).last {
        let idx = base.appendingPathComponent("\(v)/MailData/Envelope Index")
        print("Envelope Index:", FileManager.default.fileExists(atPath: idx.path))
        if let db = MessageSources.DB(copyOf: idx) {
            for t in ["messages", "addresses", "subjects", "mailboxes", "recipients", "summaries"] {
                print("  \(t):", db.columns(t).sorted().joined(separator: ","))
            }
            for r in db.rows("SELECT url, total_count FROM mailboxes ORDER BY total_count DESC LIMIT 40") {
                let url = MessageSources.str(r[0])
                let short = url.replacingOccurrences(of: "[0-9A-F-]{36}", with: "<id>", options: .regularExpression)
                print("  Postfach:", short, MessageSources.int(r[1]))
            }
        }
    }
    exit(0)
}

// Diagnose: AttachBar --suggest-debug [Name] erzeugt die drei Antwortvorschläge für eine offene Mail wie in der
// Nachrichten-Zentrale (ohne Kalender und Gedächtnis) und zeigt sie nur an. Es wird nichts gesendet.
if let i = CommandLine.arguments.firstIndex(of: "--suggest-debug") {
    MainActor.assumeIsolated {
        let want = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1].lowercased() : ""
        let snap = AppleMail.load()
        guard var c = snap.conversations.first(where: { want.isEmpty || $0.name.lowercased().contains(want) }) else { print("keine passende offene Mail"); return }
        if let j = c.messages.lastIndex(where: { !$0.isFromMe }), let full = AppleMail.content(c.chatID), full.count > c.messages[j].text.count {
            let m = c.messages[j]
            c.messages[j] = InboxMessage(id: m.id, sender: m.sender, text: String(full.prefix(4000)), date: m.date, isFromMe: false)
        }
        let assistant = AssistantController()
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else { print("kein Modell"); return }
        let user = InboxPrompt.user(c, tone: ToneProfile.build(for: c), myName: NSFullUserName(), agenda: "", availability: "", memory: "")
        print("Antwortsprache:", InboxPrompt.replyLanguage(c) ?? "-")
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            let raw = try? await llm.complete(system: InboxPrompt.system, user: user, schema: InboxPrompt.schema, maxTokens: 1500)
            for s in raw.map(InboxPrompt.parse) ?? [] { print("--- \(s.label)\n\(s.text)") }
            sem.signal()
        }
        while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    }
    exit(0)
}

// Diagnose: AttachBar --link-debug [Sekunden] wartet kurz und zeigt dann, was AttachBar im fokussierten Feld als
// Link-Feld erkennt (Beschriftung, Anzeigetext, Konto) und welchen Link es vorschlagen würde.
if let i = CommandLine.arguments.firstIndex(of: "--link-debug") {
    MainActor.assumeIsolated {
        let wait = i + 1 < CommandLine.arguments.count ? Double(CommandLine.arguments[i + 1]) ?? 5 : 5
        let snap = AppleMail.load()
        print("Signaturen in Apple Mail: \(snap.signatures.count)")
        AppleMail.signatures = snap.signatures
        let learned = UsedLinks.all
        print("Selbst gesetzte Links: \(learned.count) · " + learned.prefix(25).map { "\($0.title.prefix(25)) → \(LinkSuggest.bare($0.url).prefix(40)) ×\($0.uses ?? 0)" }.joined(separator: " | "))
        let own = OwnLinks.all
        print("Eigene Links: " + own.map { "\($0.title) (\($0.account.split(separator: "@").last ?? "")) \($0.url)" }.joined(separator: " | "))
        Thread.sleep(forTimeInterval: wait)
        guard let ctx = FocusMonitor().readAny(excluded: []) else { print("kein Textfeld im Fokus"); return }
        print("App: \(ctx.appName) · Feld: \"\(ctx.fieldLabel)\" · Text: \"\(ctx.textBeforeCaret.suffix(60))\"")
        let accounts = Array(Set(own.map(\.account).filter { !$0.isEmpty })).sorted()
        guard let info = LinkFieldReader.read(ctx, accounts: accounts) else { print("kein Link-Feld"); return }
        print("Link-Feld · Anzeigetext: \"\(info.display)\" · Konto: \(info.account ?? "-")")
        let used = UsedLinks.all
        let s = LinkSuggest.suggest(display: info.display, typed: ctx.textBeforeCaret + ctx.textAfterCaret, account: info.account, candidates: own + used)
        print("Vorschlag: \(s.map { "\($0.url)\($0.replaceAll ? " (ersetzt)" : "")" } ?? "-")")
    }
    exit(0)
}

// Diagnose: AttachBar --compose-debug "Beschreibung" zeigt die besten Empfänger aus Apple Mail.
if let i = CommandLine.arguments.firstIndex(of: "--compose-debug"), i + 1 < CommandLine.arguments.count {
    let people = AppleMail.load(days: 30).people
    let cands = people.map { RecipientMatch.Candidate(name: $0.name, address: $0.email, channel: .mail, account: $0.account, context: $0.context) }
    for c in RecipientMatch.rank(CommandLine.arguments[i + 1], cands, limit: 5) {
        print("- \(c.name) · \(c.address.split(separator: "@").last ?? "") · \(c.context.prefix(90))")
    }
    exit(0)
}

// Diagnose: AttachBar --memory-audit zeigt Qualität und eine Stichprobe der Fakten (nur lokal im Terminal).
if CommandLine.arguments.contains("--memory-audit") {
    MainActor.assumeIsolated { print(MemoryController.audit()) }
    exit(0)
}

// Diagnose: AttachBar --memory-stats zeigt, wie viele Einträge das Gedächtnis hat (keine Inhalte).
if CommandLine.arguments.contains("--memory-stats") {
    MainActor.assumeIsolated { print(MemoryController.stats()) }
    exit(0)
}

// Diagnose: AttachBar --watch-debug lässt den Wächter 20 s laufen und zeigt nur, WAS er sich merkt
// (App, Fenstertitel, Zeichenzahl), nicht den Inhalt.
if CommandLine.arguments.contains("--watch-debug") {
    MainActor.assumeIsolated {
        let w = ActivityWatcher()
        w.start()
        let end = Date().addingTimeInterval(20)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        for app in NSWorkspace.shared.runningApplications where FocusMonitor.browserBundleIDs.contains(app.bundleIdentifier ?? "") {
            let url = ActivityWatcher.pageURL(pid: app.processIdentifier)
            print("Tab-Adresse \(app.localizedName ?? ""): \(url.isEmpty ? "nicht lesbar" : "gefunden (" + (URL(string: url)?.scheme ?? "?") + ")")")
        }
        print("Gemerkt: \(w.memory.entries.count) Einträge")
        let keep: Set<String> = ["Message", "from", "Your", "message", "Nachricht", "von", "Deine", "Du", "You", "sent", "Sent", "Ich"]
        for e in w.memory.entries where CommandLine.arguments.contains("--shape") {
            print("Form \(e.app):")
            for line in e.text.split(separator: "\n").suffix(8) {
                let head = line.split(separator: ",").first.map(String.init) ?? ""
                let words = head.split(separator: " ").prefix(3).map { keep.contains(String($0)) ? String($0) : "X" }
                print("  \(words.joined(separator: " ")) … (\(line.split(separator: ",").count) Teile)")
            }
        }
        for e in w.memory.entries { print("- \(e.kind.rawValue) · \(e.app) · \(e.title.prefix(50)) · \(e.text.count) Zeichen\(e.url.isEmpty ? "" : " · URL ja")") }
    }
    exit(0)
}

// Diagnose: AttachBar --live-debug lässt den echten Assistenten 10 s lang auf das fokussierte Feld los und
// druckt jeden Statuswechsel (nichts wird gespeichert). Setzt vorher den Cursor ans Textende.
let start = Date()
if CommandLine.arguments.contains("--live-debug") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        if let front = NSWorkspace.shared.frontmostApplication,
           let el = AXUIElementCreateApplication(front.processIdentifier).element(kAXFocusedUIElementAttribute),
           let text = el.textContent {
            var r = CFRange(location: (text as NSString).length, length: 0)
            if let v = AXValueCreate(.cfRange, &r) { el.set(kAXSelectedTextRangeAttribute, v) }
            print("Feld in \(front.bundleIdentifier ?? "?"): [\(text.suffix(60))]")
        } else { print("Kein fokussiertes Textfeld") }
        let fm = FocusMonitor()
        for i in 0..<4 {
            let t0 = Date()
            let c = fm.readAny(excluded: [])
            print("readAny \(i): \(Int(Date().timeIntervalSince(t0) * 1000)) ms, Text: \(c.map { "[\($0.textBeforeCaret.suffix(30))] Ende: \($0.caretAtEnd)" } ?? "nil")")
        }
        let t1 = Date(); let hasKey = Keychain.get("google-api-key") != nil
        print("Schlüssel lesen: \(Int(Date().timeIntervalSince(t1) * 1000)) ms, vorhanden: \(hasKey)")
        let assistant = AssistantController()
        let sub = assistant.state.$status.sink { print(String(format: "%.1f s", Date().timeIntervalSince(start)), "Status:", $0) }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { assistant.poll() }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(8))
        print("Vorschlag sichtbar:", assistant.isShowing)
        timer.invalidate(); sub.cancel()
    }
    exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // kein Dock-Icon (zusätzlich LSUIElement im Info.plist)
    withExtendedLifetime(delegate) { app.run() }
}
