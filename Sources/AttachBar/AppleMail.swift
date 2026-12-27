import AppKit
import AttachBarCore

/// Mails über Apple Mail: Apple Mail synchronisiert die Konten (Exchange, IMAP) im Hintergrund, AttachBar liest die
/// lokale Übersicht ("Envelope Index", braucht Festplattenvollzugriff) und schickt Antworten über Apple Mail selbst
/// (AppleScript, einmalige Erlaubnis "AttachBar darf Mail steuern"). Kein Microsoft-Admin nötig.
enum AppleMail {
    static var base: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mail") }

    static var indexURL: URL? {
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        guard let v = dirs.filter({ $0.hasPrefix("V") && $0.dropFirst().allSatisfy(\.isNumber) })
            .max(by: { Int($0.dropFirst()) ?? 0 < Int($1.dropFirst()) ?? 0 }) else { return nil }
        let url = base.appendingPathComponent("\(v)/MailData/Envelope Index")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    struct Box {
        let id: Int64
        let account: String     // UUID des Kontos
        let path: String        // "Inbox", "INBOX", "Posteingang", "INBOX/Sent Messages"
        var isInbox: Bool { ["inbox", "posteingang"].contains(path.lowercased()) }
        var isSent: Bool {
            let p = path.lowercased()
            return p.hasSuffix("sent items") || p.hasSuffix("sent messages") || p.hasSuffix("/sent") || p == "sent"
                || p.hasSuffix("gesendete elemente") || p.hasSuffix("gesendet")
        }
    }

    struct Snapshot: Sendable {
        var conversations: [Conversation] = []
        var people: [(name: String, email: String, account: String, context: String)] = []
        var myAddresses: Set<String> = []
        /// Echte Signatur (HTML) je eigener Adresse, aus der neuesten gesendeten Mail mit Kontaktangaben.
        var signatures: [String: String] = [:]
        /// Eigene Mails je Empfänger und allgemein (neueste zuletzt), für Antworten auf Mails, die hier nicht geladen sind.
        var ownTo: [String: [String]] = [:]
        var ownGeneral: [String] = []
        /// Eigene Mails mit einer Frage, auf die noch niemand geantwortet hat.
        var waiting: [Conversation] = []
    }

    /// Darf AttachBar die Mails von Apple Mail lesen? Ohne Festplattenvollzugriff lässt sich der Ordner nicht öffnen.
    static func access() -> MessageSources.Access {
        guard FileManager.default.fileExists(atPath: base.path) else { return .missing }
        guard (try? FileManager.default.contentsOfDirectory(atPath: base.path)) != nil else { return .noPermission }
        return indexURL == nil ? .missing : .ok
    }

    /// Signaturen für das Senden (beim Laden gesetzt).
    @MainActor static var signatures: [String: String] = [:] {
        didSet { if !signatures.isEmpty { OwnLinks.save(from: signatures) } }
    }

    static func boxes(_ db: MessageSources.DB) -> [Box] {
        db.rows("SELECT ROWID, url FROM mailboxes").compactMap { r in
            let url = MessageSources.str(r[1])
            guard let u = URLComponents(string: url), let host = u.host, u.scheme == "ews" || u.scheme == "imap" else { return nil }
            let path = (u.percentEncodedPath.removingPercentEncoding ?? u.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return Box(id: MessageSources.int(r[0]), account: host, path: path.precomposedStringWithCanonicalMapping)
        }
    }

    /// Gespeicherte Mails eines Postfachs: ROWID -> .emlx-Datei (für den vollen Text eigener Mails).
    static func emlxFiles(_ box: Box, version: URL) -> [Int64: URL] {
        var dir = version.appendingPathComponent(box.account)
        for part in box.path.split(separator: "/") { dir = dir.appendingPathComponent(String(part) + ".mbox") }
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [:] }
        var out: [Int64: URL] = [:]
        for case let u as URL in e where u.pathExtension == "emlx" {
            if let id = Int64(u.lastPathComponent.split(separator: ".").first ?? "") { out[id] = u }
        }
        return out
    }

    static func date(_ v: Any?) -> Date {
        let x = MessageSources.double(v)
        return x > 1_000_000_000 ? Date(timeIntervalSince1970: x) : Date(timeIntervalSinceReferenceDate: x)
    }

    /// Unbeantwortete Mails der letzten `days` Tage, gruppiert nach Verlauf, mit Ton-Verlauf je Person.
    static func load(days: Int = 14) -> Snapshot {
        guard let url = indexURL, let db = MessageSources.DB(copyOf: url) else { return Snapshot() }
        let all = boxes(db)
        let inbox = all.filter(\.isInbox), sent = all.filter(\.isSent)
        guard !inbox.isEmpty else { return Snapshot() }
        let accountOf = Dictionary(all.map { ($0.id, $0.account) }, uniquingKeysWith: { a, _ in a })
        let since = Date().timeIntervalSince1970 - Double(days) * 86400
        let sentSince = Date().timeIntervalSince1970 - 90 * 86400
        let cols = db.columns("messages")
        let automated = cols.contains("automated_conversation") ? "IFNULL(m.automated_conversation,0)" : "0"
        let listID = cols.contains("list_id_hash") ? "IFNULL(m.list_id_hash,0)" : "0"
        let unsub = cols.contains("unsubscribe_type") ? "IFNULL(m.unsubscribe_type,0)" : "0"

        func messages(_ boxes: [Box], since: Double, limit: Int = 400) -> [[Any?]] {
            let ids = boxes.map { String($0.id) }.joined(separator: ",")
            guard !ids.isEmpty else { return [] }
            return db.rows("""
                SELECT m.ROWID, m.conversation_id, m.date_received, IFNULL(m.flags,0), IFNULL(a.address,''), IFNULL(a.comment,''),
                       IFNULL(s.subject,''), IFNULL(su.summary,''), m.mailbox, \(automated), \(listID), \(unsub), IFNULL(m.subject_prefix,'')
                FROM messages m LEFT JOIN addresses a ON a.ROWID = m.sender LEFT JOIN subjects s ON s.ROWID = m.subject
                LEFT JOIN summaries su ON su.ROWID = m.summary
                WHERE m.mailbox IN (\(ids)) AND IFNULL(m.deleted,0) = 0 AND m.date_received > ?
                ORDER BY m.date_received DESC LIMIT \(limit)
                """, [since])
        }
        func recipients(_ id: Int64) -> (to: [String], cc: [String]) {
            var to: [String] = [], cc: [String] = []
            for r in db.rows("SELECT IFNULL(a.address,''), r.type FROM recipients r JOIN addresses a ON a.ROWID = r.address WHERE r.message = ?", [id]) {
                let addr = MessageSources.str(r[0]).lowercased()
                if MessageSources.int(r[1]) == 1 { cc.append(addr) } else { to.append(addr) }
            }
            return (to, cc)
        }

        // Eigene Adressen: Absender in den Gesendet-Ordnern, je Konto die häufigste
        let sentRows = messages(sent, since: sentSince)
        var myByAccount: [String: [String: Int]] = [:]
        for r in sentRows {
            let acc = accountOf[MessageSources.int(r[8])] ?? ""
            myByAccount[acc, default: [:]][MessageSources.str(r[4]).lowercased(), default: 0] += 1
        }
        let myAddress = myByAccount.compactMapValues { $0.max(by: { $0.value < $1.value })?.key }
        let mine = Set(myByAccount.values.flatMap(\.keys))

        // Voller Text der eigenen Mails (die Übersicht hat für Gesendetes meist keinen Kurztext)
        let version = url.deletingLastPathComponent().deletingLastPathComponent()
        var files: [Int64: URL] = [:]
        for b in sent { files.merge(emlxFiles(b, version: version)) { a, _ in a } }
        func sentText(_ r: [Any?]) -> String {
            let summary = MessageSources.str(r[7])
            guard let f = files[MessageSources.int(r[0])], let data = try? Data(contentsOf: f),
                  let t = MIMEText.text(fromEMLX: data) else { return summary }
            // Ohne Signatur: Adresse und Telefonnummer sind kein Schreibstil
            return String(MailBody.withoutSignature(MailBody.stripQuoted(t), name: NSFullUserName()).prefix(2000))
        }

        // Gesendet: je Empfänger (Ton) und je Verlauf (beantwortet?)
        var toPerson: [String: [String]] = [:]
        var sentByConv: [Int64: [(Date, String)]] = [:]
        var people: [String: (name: String, account: String, subjects: [String])] = [:]
        var general: [String] = []
        var sentTo: [String: [(conv: Int64, message: InboxMessage)]] = [:]
        for r in sentRows {
            let id = MessageSources.int(r[0])
            let text = sentText(r)
            let rec = recipients(id)
            for a in rec.to {
                toPerson[a, default: []].append(text)
                if sentTo[a, default: []].count < 12 {
                    sentTo[a, default: []].append((MessageSources.int(r[1]), InboxMessage(id: "s\(id)", sender: "", text: text, date: date(r[2]), isFromMe: true)))
                }
            }
            sentByConv[MessageSources.int(r[1]), default: []].append((date(r[2]), text))
            if general.count < 30 { general.append(text) }
            let acc = myAddress[accountOf[MessageSources.int(r[8])] ?? ""] ?? ""
            for a in rec.to where !mine.contains(a) {
                var p = people[a] ?? ("", acc, [])
                if p.subjects.count < 6 { p.subjects.append(MessageSources.str(r[6])) }
                people[a] = p
            }
        }

        // Die Datenbank liefert die neuesten zuerst, das Ton-Profil nimmt die letzten als Vorbild
        toPerson = toPerson.mapValues { $0.reversed() }
        general.reverse()

        // Voller Text eingegangener Mails: die Übersicht hat nur einen Anfang, bei ganz neuen Mails oft noch gar nichts
        var inboxFiles: [Int64: URL]?
        /// Zitierter Verlauf unter einer Mail (ältere Mails, die nicht mehr geladen werden).
        func quoted(_ r: [Any?]) -> [InboxMessage] {
            guard let f = inboxFiles?[MessageSources.int(r[0])], let data = try? Data(contentsOf: f),
                  let t = MIMEText.text(fromEMLX: data) else { return [] }
            return MailThread.messages(Array(MailThread.parse(t).prefix(6)), myAddresses: mine, myName: NSFullUserName(), now: date(r[2]))
        }
        func inboxText(_ r: [Any?]) -> String {
            if inboxFiles == nil {
                var f: [Int64: URL] = [:]
                for b in inbox { f.merge(emlxFiles(b, version: version)) { a, _ in a } }
                inboxFiles = f
            }
            let summary = MessageSources.str(r[7])
            guard let f = inboxFiles?[MessageSources.int(r[0])], let data = try? Data(contentsOf: f),
                  let t = MIMEText.text(fromEMLX: data) else { return summary }
            let body = MailBody.stripQuoted(t).trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? summary : String(body.prefix(4000))
        }

        var snap = Snapshot()
        snap.myAddresses = mine
        snap.ownTo = toPerson.filter { !mine.contains($0.key) }.mapValues { Array($0.suffix(30)) }
        snap.ownGeneral = general
        // Signatur je Konto: neueste gesendete Mail, deren HTML einen Block mit Name und Kontaktangaben hat
        let myName = NSFullUserName()
        // Aus bis zu 15 gesendeten Mails je Konto; gewählt wird der Block, der am häufigsten vorkommt (eine einzelne
        // Mail mit anderem Ende, z. B. einem geteilten Dokument, setzt sich so nicht durch).
        var tried: [String: Int] = [:]
        var found: [String: [String]] = [:]
        for r in sentRows {
            guard let addr = myAddress[accountOf[MessageSources.int(r[8])] ?? ""],
                  tried[addr, default: 0] < 15, let f = files[MessageSources.int(r[0])], let data = try? Data(contentsOf: f) else { continue }
            tried[addr, default: 0] += 1
            if let html = MIMEText.html(fromEMLX: data), let sig = MailHTML.signature(fromHTML: html, name: myName) {
                found[addr, default: []].append(sig)
            }
        }
        for (addr, list) in found { if let best = MailHTML.pickSignature(list) { snap.signatures[addr] = best } }
        // Links, die die Person in ihren Mails selbst gesetzt hat (für das Link-Feld: Linktext -> Adresse)
        var used: [LinkSuggest.Candidate] = []
        for r in sentRows.prefix(250) {
            guard let addr = myAddress[accountOf[MessageSources.int(r[8])] ?? ""],
                  let f = files[MessageSources.int(r[0])], let data = try? Data(contentsOf: f),
                  let html = MIMEText.html(fromEMLX: data) else { continue }
            used += LinkSuggest.sentLinks(inHTML: html, account: addr, signature: snap.signatures[addr], at: date(r[2]))
        }
        UsedLinks.replaceSent(used)
        // Kaputte Links in der Signatur (z. B. LinkedIn ohne "/in/") durch die früher benutzte Adresse ersetzen
        let merged = LinkSuggest.merge(used)
        for (addr, sig) in snap.signatures {
            let fx = LinkSuggest.fixes(own: LinkSuggest.links(inHTML: sig, account: addr), used: merged)
            if !fx.isEmpty { snap.signatures[addr] = LinkSuggest.apply(fx, toHTML: sig) }
        }
        var byConv: [Int64: [[Any?]]] = [:]
        for r in messages(inbox, since: since) { byConv[MessageSources.int(r[1]), default: []].append(r) }
        // Mails derselben Person zu anderen Themen (letzte 60 Tage)
        var bySender: [String: [[Any?]]] = [:]
        for r in messages(inbox, since: Date().timeIntervalSince1970 - 60 * 86400) {
            bySender[MessageSources.str(r[4]).lowercased(), default: []].append(r)
        }
        // Eigene Fragen ohne Antwort. Verglichen mit allen Postfächern außer Gesendet, damit auch archivierte Antworten zählen
        let received = messages(all.filter { !$0.isSent }, since: Date().timeIntervalSince1970 - 21 * 86400, limit: 5000)
        if received.count < 5000 {
            let names = Dictionary(people.map { ($0.key, $0.value.name) }, uniquingKeysWith: { a, _ in a })
            let mails = sentRows.filter { date($0[2]) > Date().addingTimeInterval(-21 * 86400) }.map { r in
                let id = MessageSources.int(r[0])
                return FollowUp.Sent(id: String(id), thread: String(MessageSources.int(r[1])), subject: MessageSources.str(r[12]) + MessageSources.str(r[6]),
                                     text: sentText(r), account: myAddress[accountOf[MessageSources.int(r[8])] ?? ""] ?? "",
                                     to: recipients(id).to.filter { !mine.contains($0) }.map { a in
                                         (names[a].flatMap { $0.isEmpty ? nil : displayName($0, email: a) } ?? displayName("", email: a), a) }, date: date(r[2]))
            }
            let answers = received.map { FollowUp.Received(thread: String(MessageSources.int($0[1])), from: MessageSources.str($0[4]).lowercased(), date: date($0[2])) }
                .filter { !mine.contains($0.from) }
            snap.waiting = FollowUp.open(mails, received: answers, mine: mine).prefix(12).map { s in
                let own = s.to.first.flatMap { toPerson[$0.email] } ?? []
                return FollowUp.conversation(s, source: "apple", own: own.isEmpty ? general : Array(own.suffix(30)), general: own.isEmpty)
            }
        }
        for (conv, rowsDesc) in byConv {
            let rows = rowsDesc.sorted { date($0[2]) < date($1[2]) }
            guard let last = rows.last else { continue }
            let id = MessageSources.int(last[0])
            let from = MessageSources.str(last[4]).lowercased()
            let fromName = MessageSources.str(last[5])
            let subject = MessageSources.str(last[12]) + MessageSources.str(last[6])
            let flags = MessageSources.int(last[3])
            let received = date(last[2])
            let account = accountOf[MessageSources.int(last[8])] ?? ""
            let me = myAddress[account] ?? ""
            // Kontext für die Empfänger-Auswahl auch aus eingegangenen Mails
            if !from.isEmpty, !mine.contains(from) {
                var p = people[from] ?? (fromName, me, [])
                if p.name.isEmpty { p.name = fromName }
                if p.subjects.count < 6 { p.subjects.append(subject) }
                people[from] = p
            }
            // Keine Antwort nötig: beantwortet (Flag oder eigene Mail danach), automatisch, Newsletter, nur in CC
            let answered = flags & 0x4 != 0 || (sentByConv[conv] ?? []).contains { $0.0 > received }
            guard !answered, MessageSources.int(last[9]) == 0, MessageSources.int(last[10]) == 0, MessageSources.int(last[11]) == 0,
                  !mine.contains(from), !MailBody.isAutomated(sender: from, subject: subject), fromName.lowercased() != NSFullUserName().lowercased() else { continue }
            let rec = recipients(id)
            guard MailTriage.wanted(sender: from, subject: subject, text: inboxText(last), direct: me.isEmpty || !rec.cc.contains(me) || rec.to.contains(me),
                                    known: toPerson[from] != nil, myName: NSFullUserName()) else { continue }
            var msgs = rows.map { r in
                InboxMessage(id: String(MessageSources.int(r[0])),
                             sender: displayName(MessageSources.str(r[5]), email: MessageSources.str(r[4])),
                             text: inboxText(r), date: date(r[2]), isFromMe: false)
            }
            msgs += (sentByConv[conv] ?? []).enumerated().map { InboxMessage(id: "sent\($0)", sender: "", text: $1.1, date: $1.0, isFromMe: true) }
            msgs.sort { $0.date < $1.date }
            msgs = MailMatch.merged(msgs, history: quoted(last))
            var related = (bySender[from] ?? []).filter { MessageSources.int($0[1]) != conv }.prefix(3).map { r in
                InboxMessage(id: String(MessageSources.int(r[0])), sender: fromName, text: String(inboxText(r).prefix(600)), date: date(r[2]), isFromMe: false)
            }
            related += (sentTo[from] ?? []).filter { $0.conv != conv }.prefix(3).map(\.message)
            related.sort { $0.date < $1.date }
            let history = toPerson[from] ?? []
            let others = Array(Set(rec.to + rec.cc).subtracting(mine).subtracting([from])).sorted()
            let box = all.first { $0.id == MessageSources.int(last[8]) }
            var c = Conversation(
                channel: .mail, chatID: "applemail|\(account)|\(box?.path ?? "INBOX")|\(id)",
                name: fromName.isEmpty ? from : fromName, isGroup: false, handle: from,
                messages: Array(msgs.suffix(8)), ownHistory: history.isEmpty ? general : Array(history.suffix(30)),
                subject: subject, account: me, others: others)
            c.historyIsGeneral = history.isEmpty
            c.related = related.isEmpty ? nil : Array(related.suffix(4))
            snap.conversations.append(c)
        }
        snap.people = people.filter { !MailBody.isAutomated(sender: $0.key, subject: "") && !$0.value.name.lowercased().contains("microsoft outlook")
            && !$0.key.contains("onmicrosoft.com") }
            .map { (name: displayName($0.value.name, email: $0.key), email: $0.key,
                    account: $0.value.account, context: $0.value.subjects.joined(separator: " · ")) }
        return snap
    }

    /// "anna.berger@uni.example" -> "Anna Berger", wenn Apple Mail keinen Namen kennt.
    static func displayName(_ name: String, email: String) -> String {
        let n = name.trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
        if !n.isEmpty, !n.contains("@") { return n }
        let local = email.split(separator: "@").first.map(String.init) ?? email
        let parts = local.split(whereSeparator: { $0 == "." || $0 == "_" || $0 == "-" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return parts.count >= 2 && parts.allSatisfy({ $0.allSatisfy(\.isLetter) }) ? parts.joined(separator: " ") : email
    }

    // MARK: AppleScript

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    @discardableResult
    static func run(_ source: String) throws -> NSAppleEventDescriptor {
        var err: NSDictionary?
        guard let script = NSAppleScript(source: source) else { throw ConnectorTools.ToolError(description: "Invalid script") }
        let result = script.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "unknown"
            let code = err[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 { throw ConnectorTools.ToolError(description: "AttachBar isn't allowed to control Mail: turn on Mail under System Settings → Privacy & Security → Automation → AttachBar.") }
            throw ConnectorTools.ToolError(description: "Apple Mail: \(msg)")
        }
        return result
    }

    static func messageRef(_ chatID: String) -> (account: String, box: String, id: String)? {
        let p = chatID.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 4, p[0] == "applemail" else { return nil }
        return (p[1], p[2], p[3])
    }

    /// Nur zur Diagnose: findet die Mail wie beim Antworten und gibt den Betreff zurück.
    static func check(_ chatID: String) throws -> String {
        guard let r = messageRef(chatID) else { throw ConnectorTools.ToolError(description: "Invalid chatID") }
        let src = """
        tell application "Mail"
            set acc to first account whose id is "\(esc(r.account))"
            set m to first message of mailbox "\(esc(r.box))" of acc whose id is \(r.id)
            return subject of m
        end tell
        """
        return try run(src).stringValue ?? ""
    }

    /// Nur zur Diagnose: baut die Antwort wie beim Senden, sendet sie aber nicht und verwirft sie wieder.
    static func dryReply(_ chatID: String) throws -> String {
        guard let r = messageRef(chatID) else { throw ConnectorTools.ToolError(description: "Invalid chatID") }
        let src = """
        tell application "Mail"
            set acc to first account whose id is "\(esc(r.account))"
            set m to first message of mailbox "\(esc(r.box))" of acc whose id is \(r.id)
            set rep to reply m without opening window
            set content of rep to "Test"
            set n to count of to recipients of rep
            set s to subject of rep
            set c to content of rep
            set snd to sender of rep
            close rep saving no
            return (n as text) & " Empfänger · " & s & " · Absender " & snd & " · Inhalt " & (length of c as text)
        end tell
        """
        return try run(src).stringValue ?? ""
    }

    /// Ganzer Text einer Mail (die Übersicht enthält nur den Anfang).
    static func content(_ chatID: String) -> String? {
        guard let r = messageRef(chatID) else { return nil }
        let src = """
        tell application "Mail"
            set acc to first account whose id is "\(esc(r.account))"
            set m to first message of mailbox "\(esc(r.box))" of acc whose id is \(r.id)
            return content of m
        end tell
        """
        return (try? run(src))?.stringValue.map(MailBody.stripQuoted)
    }

    /// Antwort (an alle, wenn weitere Empfänger dabei waren) als HTML mit der echten Signatur; das Original steht
    /// zitiert darunter.
    @MainActor
    @discardableResult
    static func reply(_ c: Conversation, text: String, draftOnly: Bool = false, saveOnly: Bool = false) throws -> String {
        guard let r = messageRef(c.chatID) else { throw ConnectorTools.ToolError(description: "Mail not found") }
        let original = c.messages.last { !$0.isFromMe }
        let me = NSFullUserName()
        let quoted = original.map {
            MailHTML.Quoted(fromName: $0.sender.isEmpty ? c.name : $0.sender, fromAddress: c.handle, date: $0.date,
                            to: [c.account.isEmpty ? me : "\(me) <\(c.account)>"] + c.others, subject: c.subject, text: $0.text)
        }
        // Kopf in der Sprache der Antwort (englische Antwort -> From/Date/To/Subject)
        let language = InboxPrompt.language(of: text) ?? original.flatMap { InboxPrompt.language(of: $0.text) } ?? "de"
        let html = html(text, account: c.account, quoted: quoted, language: language)
        let src = """
        tell application "Mail"
            set acc to first account whose id is "\(esc(r.account))"
            set m to first message of mailbox "\(esc(r.box))" of acc whose id is \(r.id)
            set rep to reply m without opening window\(c.others.isEmpty ? "" : " with reply to all")
            set html content of rep to "\(esc(html))"
            \(draftOnly ? draftCheck("rep", account: r.account) : saveOnly ? "save rep" : "send rep")
        end tell
        """
        return try run(src).stringValue ?? ""
    }

    /// Nur zur Prüfung: Entwurf speichern, Quelltext zurückgeben, Entwurf wieder löschen.
    static func draftCheck(_ v: String, account: String) -> String {
        """
        set subject of \(v) to "AttachBar Prüfung (wird gelöscht)"
            save \(v)
            delay 2
            set ds to (messages of mailbox "Drafts" of (first account whose id is "\(esc(account))") whose subject is "AttachBar Prüfung (wird gelöscht)")
            close \(v) saving no
            if (count of ds) is 0 then return "kein Entwurf"
            set src to source of item 1 of ds
            repeat with x in ds
                delete x
            end repeat
            return src
        """
    }

    /// Neue Mail von einer eigenen Adresse, als HTML mit der echten Signatur.
    @MainActor
    static func send(to: String, subject: String, text: String, from: String, more: [String] = [], quoted: MailHTML.Quoted? = nil, saveOnly: Bool = false) throws {
        let recipients = ([to] + more).map { "tell m to make new to recipient at end of to recipients with properties {address:\"\(esc($0))\"}" }.joined(separator: "\n    ")
        let src = """
        tell application "Mail"
            set m to make new outgoing message with properties {subject:"\(esc(subject))", visible:false}
            \(recipients)
            \(from.isEmpty ? "" : "set sender of m to \"\(esc(from))\"")
            set html content of m to "\(esc(html(text, account: from, quoted: quoted, language: InboxPrompt.language(of: text) ?? "de")))"
            \(saveOnly ? "save m" : "send m")
        end tell
        """
        try run(src)
    }

    /// Text plus Signatur des Kontos. Gibt es keine gelernte Signatur, bleibt der Text, wie er ist.
    @MainActor
    static func html(_ text: String, account: String, quoted: MailHTML.Quoted? = nil, language: String = "de") -> String {
        let sig = signatures[account.lowercased()]
        let body = sig == nil ? text : MailHTML.stripTypedSignature(text, name: NSFullUserName())
        return MailHTML.body(body, signature: sig, quoted: quoted, language: language)
    }
}
