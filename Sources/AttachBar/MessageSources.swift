import AppKit
import Contacts
import SQLite3
import AttachBarCore

/// Liest Unterhaltungen aus den lokalen Datenbanken von iMessage und WhatsApp (nur lesen, braucht
/// Festplattenvollzugriff). Die Datenbank wird dafür kurz in einen privaten Temp-Ordner kopiert (samt WAL, damit auch
/// die neuesten Nachrichten dabei sind) und danach sofort gelöscht.
enum MessageSources {
    static let iMessageDB = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    static let whatsAppDB = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite")

    enum Access { case ok, noPermission, missing }

    static func access(_ url: URL) -> Access {
        guard FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path)
        else { return .missing }
        return FileManager.default.isReadableFile(atPath: url.path) && (try? FileHandle(forReadingFrom: url))?.readData(ofLength: 16).count == 16
            ? .ok : .noPermission
    }

    // MARK: SQLite

    final class DB {
        private var db: OpaquePointer?
        private let tmp: URL

        init?(copyOf url: URL) {
            tmp = FileManager.default.temporaryDirectory.appendingPathComponent("attachbar-\(getpid())-\(UUID().uuidString)")
            do {
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                for suffix in ["", "-wal", "-shm"] {
                    let src = URL(fileURLWithPath: url.path + suffix)
                    if FileManager.default.fileExists(atPath: src.path) {
                        try FileManager.default.copyItem(at: src, to: tmp.appendingPathComponent(url.lastPathComponent + suffix))
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                return nil
            }
            let path = tmp.appendingPathComponent(url.lastPathComponent).path
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
                try? FileManager.default.removeItem(at: tmp)
                return nil
            }
        }

        deinit {
            sqlite3_close(db)
            try? FileManager.default.removeItem(at: tmp)
        }

        /// Beim Start: Kopien früherer Läufe löschen (Absturz, erzwungenes Beenden). Kopien laufender Prozesse bleiben.
        static func removeStaleCopies() {
            let dir = FileManager.default.temporaryDirectory
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                guard let pid = TempCopies.owner(of: name) else { continue }
                if pid == 0 || kill(pid, 0) != 0 && errno == ESRCH { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
            }
        }

        /// Beim Beenden: alle Kopien dieses Prozesses löschen (gemerkte Verbindungen laufen sonst nicht durch deinit).
        static func removeOwnCopies() {
            let dir = FileManager.default.temporaryDirectory
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where TempCopies.owner(of: name) == getpid() {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }

        func columns(_ table: String) -> Set<String> {
            Set(rows("PRAGMA table_info(\(table))").compactMap { $0[1] as? String })
        }

        func tables() -> [String] {
            rows("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").compactMap { $0[0] as? String }
        }

        /// Zeilen als Arrays (Int64, Double, String, Data oder nil).
        func rows(_ sql: String, _ args: [Any] = []) -> [[Any?]] {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            for (i, a) in args.enumerated() {
                let idx = Int32(i + 1)
                switch a {
                case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
                case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
                case let v as Double: sqlite3_bind_double(stmt, idx, v)
                case let v as String: sqlite3_bind_text(stmt, idx, v, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                default: sqlite3_bind_null(stmt, idx)
                }
            }
            var out: [[Any?]] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                var row: [Any?] = []
                for c in 0..<sqlite3_column_count(stmt) {
                    switch sqlite3_column_type(stmt, c) {
                    case SQLITE_INTEGER: row.append(sqlite3_column_int64(stmt, c))
                    case SQLITE_FLOAT: row.append(sqlite3_column_double(stmt, c))
                    case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(stmt, c)))
                    case SQLITE_BLOB:
                        let n = Int(sqlite3_column_bytes(stmt, c))
                        row.append(n > 0 ? Data(bytes: sqlite3_column_blob(stmt, c), count: n) : nil)
                    default: row.append(nil)
                    }
                }
                out.append(row)
            }
            return out
        }
    }

    static func int(_ v: Any?) -> Int64 { (v as? Int64) ?? Int64((v as? Double) ?? 0) }
    static func double(_ v: Any?) -> Double { (v as? Double) ?? Double((v as? Int64) ?? 0) }
    static func str(_ v: Any?) -> String { (v as? String) ?? "" }

    // MARK: iMessage / SMS

    /// Unterhaltungen mit Nachrichten der letzten `days` Tage; je Chat die letzten 25 Nachrichten und bis zu 150 eigene
    /// Nachrichten (auch ältere) für das Ton-Profil.
    static func iMessages(days: Int = 14, names: ContactNames) -> [Conversation] {
        guard let db = DB(copyOf: iMessageDB) else { return [] }
        // Apple-Zeit: Nanosekunden seit 2001 (ältere Datenbanken: Sekunden)
        let since = (Date().timeIntervalSinceReferenceDate - Double(days) * 86400) * 1_000_000_000
        func date(_ raw: Int64) -> Date {
            Date(timeIntervalSinceReferenceDate: raw > 1_000_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw))
        }
        // Erstes Bild der Nachricht (nur wenn die Tabellen so aussehen wie erwartet)
        let imageColumn = Set(db.tables()).isSuperset(of: ["attachment", "message_attachment_join"])
            ? """
              IFNULL((SELECT a.filename FROM message_attachment_join maj JOIN attachment a ON a.ROWID = maj.attachment_id
                      WHERE maj.message_id = m.ROWID AND a.mime_type LIKE 'image/%' LIMIT 1), '')
              """
            : "''"
        let chats = db.rows("""
            SELECT c.ROWID, c.guid, c.chat_identifier, IFNULL(c.display_name,''), c.style
            FROM chat c WHERE c.ROWID IN (
              SELECT cmj.chat_id FROM chat_message_join cmj JOIN message m ON m.ROWID = cmj.message_id WHERE m.date > ?)
            """, [Int64(since)])
        var out: [Conversation] = []
        for row in chats {
            let chatRow = int(row[0]), guid = str(row[1]), ident = str(row[2]), display = str(row[3])
            let isGroup = int(row[4]) == 43
            let msgs = db.rows("""
                SELECT m.guid, m.text, m.attributedBody, m.date, m.is_from_me, IFNULL(h.id,''), m.cache_has_attachments,
                       \(imageColumn)
                FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE cmj.chat_id = ? AND m.associated_message_type = 0 AND m.item_type = 0
                ORDER BY m.date DESC LIMIT 25
                """, [chatRow]).reversed().compactMap { r -> InboxMessage? in
                    var text = str(r[1])
                    if text.isEmpty, let body = r[2] as? Data { text = attributedText(body) ?? "" }
                    text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let image = imagePath(iMessage: str(r[7]))
                    if text.isEmpty { text = image != nil ? "[Image]" : int(r[6]) != 0 ? "[Attachment]" : "" }
                    guard !text.isEmpty else { return nil }
                    let me = int(r[4]) != 0
                    let sender = me ? "" : names.name(for: str(r[5])) ?? str(r[5])
                    return InboxMessage(id: str(r[0]), sender: sender, text: text, date: date(int(r[3])), isFromMe: me,
                                        imagePath: image)
                }
            guard !msgs.isEmpty else { continue }
            let own = db.rows("""
                SELECT m.text, m.attributedBody FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
                WHERE cmj.chat_id = ? AND m.is_from_me = 1 AND m.associated_message_type = 0 ORDER BY m.date DESC LIMIT 150
                """, [chatRow]).reversed().compactMap { r -> String? in
                    let t = str(r[0])
                    return t.isEmpty ? (r[1] as? Data).flatMap(attributedText) : t
                }
            let name = !display.isEmpty ? display : names.name(for: ident) ?? ident
            out.append(Conversation(channel: .imessage, chatID: guid, name: name, isGroup: isGroup,
                                    handle: isGroup ? "" : ident, messages: msgs, ownHistory: own))
        }
        return out
    }

    /// Kopien der Chat-Datenbanken für die Link-Suche, je 5 Minuten gültig (Kopieren kostet ~1 s). Nur unter `linkLock`.
    private static let linkLock = NSLock()
    nonisolated(unsafe) private static var copies: [URL: (db: DB, at: Date)] = [:]
    private static func cachedCopy(_ url: URL) -> DB? {
        if let c = copies[url], Date().timeIntervalSince(c.at) < 300 { return c.db }
        guard let db = DB(copyOf: url) else { return copies[url]?.db }
        copies[url] = (db, Date())
        return db
    }

    /// Im Hintergrund vorladen, damit die erste Link-Suche schnell ist.
    static func warmLinkSearch() {
        DispatchQueue.global(qos: .utility).async {
            linkLock.lock(); defer { linkLock.unlock() }
            _ = cachedCopy(whatsAppDB); _ = cachedCopy(iMessageDB)
        }
    }

    /// Nachrichten mit Link aus WhatsApp und iMessage (letztes Jahr), in denen eines der Themenwörter vorkommt
    /// (im Text oder in der Adresse). Für "link für X:" beim Tippen.
    static func linkMessages(topic: [String], days: Int = 365, limit: Int = 300) -> [(text: String, date: Date)] {
        let terms = Array(topic.filter { $0.count >= 3 }.prefix(6))
        guard !terms.isEmpty else { return [] }
        var out: [(text: String, date: Date)] = []
        let sinceRef = Date().timeIntervalSinceReferenceDate - Double(days) * 86400
        linkLock.lock(); defer { linkLock.unlock() }
        if let db = cachedCopy(whatsAppDB) {
            let any = terms.map { _ in "ZTEXT LIKE ?" }.joined(separator: " OR ")
            let rows = db.rows("""
                SELECT ZTEXT, ZMESSAGEDATE FROM ZWAMESSAGE
                WHERE ZTEXT LIKE '%http%' AND ZMESSAGEDATE > ? AND (\(any)) ORDER BY ZMESSAGEDATE DESC LIMIT ?
                """, [sinceRef] + terms.map { "%\($0)%" } + [Int64(limit)])
            out += rows.map { (str($0[0]), Date(timeIntervalSinceReferenceDate: double($0[1]))) }
        }
        if let db = cachedCopy(iMessageDB) {
            let any = terms.map { _ in "(IFNULL(text,'') LIKE ? OR CAST(attributedBody AS TEXT) LIKE ?)" }.joined(separator: " OR ")
            var args: [Any] = [Int64(sinceRef * 1_000_000_000)]
            for t in terms { args += ["%\(t)%", "%\(t)%"] }
            args.append(Int64(limit))
            let rows = db.rows("""
                SELECT text, attributedBody, date FROM message
                WHERE date > ? AND (IFNULL(text,'') LIKE '%http%' OR CAST(attributedBody AS TEXT) LIKE '%http%') AND (\(any))
                ORDER BY date DESC LIMIT ?
                """, args)
            for r in rows {
                var text = str(r[0])
                if text.isEmpty, let body = r[1] as? Data { text = attributedText(body) ?? "" }
                let raw = int(r[2])
                out.append((text, Date(timeIntervalSinceReferenceDate: raw > 1_000_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw))))
            }
        }
        return out
    }

    /// Text aus dem "attributedBody" neuerer Nachrichten (NSArchiver-Format).
    static func attributedText(_ data: Data) -> String? {
        if let s = (try? NSUnarchiver.unarchiveObject(with: data)) as? NSAttributedString { return s.string }
        // Rückfall: Text steht nach dem Marker "NSString" als Länge + UTF-8
        guard let r = data.range(of: Data("NSString".utf8)) else { return nil }
        var i = r.upperBound + 5
        guard i < data.count else { return nil }
        var len = Int(data[i]); i += 1
        if len == 0x81, i + 2 <= data.count { len = Int(data[i]) | Int(data[i + 1]) << 8; i += 2 }
        guard i + len <= data.count else { return nil }
        return String(data: data[i..<(i + len)], encoding: .utf8)
    }

    // MARK: WhatsApp

    static func whatsApp(days: Int = 14, names: ContactNames) -> [Conversation] {
        guard let db = DB(copyOf: whatsAppDB) else { return [] }
        let since = Date().timeIntervalSinceReferenceDate - Double(days) * 86400
        let sessionCols = db.columns("ZWACHATSESSION")
        let archived = sessionCols.contains("ZARCHIVED") ? "IFNULL(ZARCHIVED,0)" : "0"
        let removed = sessionCols.contains("ZREMOVED") ? "AND IFNULL(ZREMOVED,0) = 0" : ""
        let sessions = db.rows("""
            SELECT Z_PK, IFNULL(ZCONTACTJID,''), IFNULL(ZPARTNERNAME,''), IFNULL(ZSESSIONTYPE,0), \(archived)
            FROM ZWACHATSESSION WHERE ZLASTMESSAGEDATE > ? \(removed)
            """, [since])
        let muted = mutedJIDs(db)
        let lids = lidPhones()
        let people = groupPeople(db, lids: lids, names: names)
        let myName = NSFullUserName(), given = myName.split(separator: " ").map(String.init)
        // Antwort auf eine bestimmte Nachricht: auf eine eigene oder auf die von jemand anderem?
        let quotes = db.columns("ZWAMESSAGE").contains("ZPARENTMESSAGE")
        // Bilder: Pfad der Datei (falls heruntergeladen) und des Vorschaubilds
        let mediaCols = db.columns("ZWAMEDIAITEM")
        let memberJID = db.columns("ZWAGROUPMEMBER").contains("ZMEMBERJID") ? "IFNULL(gm.ZMEMBERJID,'')" : "''"
        let media: (columns: String, join: String) = db.columns("ZWAMESSAGE").contains("ZMEDIAITEM") && mediaCols.contains("ZMEDIALOCALPATH")
            ? ("IFNULL(mi.ZMEDIALOCALPATH,''), " + (mediaCols.contains("ZTHUMBNAILLOCALPATH") ? "IFNULL(mi.ZTHUMBNAILLOCALPATH,'')" : "''"),
               "LEFT JOIN ZWAMEDIAITEM mi ON mi.Z_PK = m.ZMEDIAITEM")
            : ("'', ''", "")
        var out: [Conversation] = []
        for s in sessions {
            let pk = int(s[0]), jid = str(s[1]), partner = str(s[2])
            guard !jid.hasSuffix("@status"), !jid.hasSuffix("@broadcast"), !jid.hasSuffix("@newsletter"), !jid.isEmpty else { continue }
            let isGroup = jid.hasSuffix("@g.us") || int(s[3]) == 1
            let msgs = db.rows("""
                SELECT m.Z_PK, IFNULL(m.ZTEXT,''), m.ZMESSAGEDATE, IFNULL(m.ZISFROMME,0), IFNULL(m.ZMESSAGETYPE,0),
                       IFNULL(gm.ZCONTACTNAME,''), IFNULL(m.ZFROMJID,''), \(media.columns),
                       \(quotes ? "pm.ZISFROMME" : "NULL"), \(memberJID)
                FROM ZWAMESSAGE m LEFT JOIN ZWAGROUPMEMBER gm ON gm.Z_PK = m.ZGROUPMEMBER \(media.join)
                \(quotes ? "LEFT JOIN ZWAMESSAGE pm ON pm.Z_PK = m.ZPARENTMESSAGE" : "")
                WHERE m.ZCHATSESSION = ? ORDER BY m.ZMESSAGEDATE DESC LIMIT 25
                """, [pk]).reversed().compactMap { r -> InboxMessage? in
                    var text = str(r[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let type = int(r[4])
                    if text.isEmpty { text = mediaLabel(type) }
                    guard !text.isEmpty, type != 6, type != 10 else { return nil }   // 6/10: Systemmeldungen
                    let me = int(r[3]) != 0
                    var sender = me ? "" : str(r[5])
                    if !me, sender.isEmpty, isGroup {
                        let from = str(r[6])
                        if let number = from.hasSuffix("@lid") ? lids[from] : phone(fromJID: from) { sender = names.name(for: number) ?? "" }
                        if sender.isEmpty { sender = people.names[digits(str(r[10]))] ?? people.names[digits(from)] ?? "" }
                    }
                    let image = type == 1 || type == 15 ? imagePath(whatsApp: [str(r[7]), str(r[8])]) : nil
                    // "@2106…" -> "@Mia": wer gemeint ist, steht in der Datenbank nur als Kennung
                    let mention = Addressing.resolve(text, myIDs: people.mine, myName: myName) { people.names[$0] }
                    var m = InboxMessage(id: "\(int(r[0]))", sender: sender, text: mention?.text ?? text,
                                         date: Date(timeIntervalSinceReferenceDate: double(r[2])), isFromMe: me,
                                         imagePath: image)
                    m.screenParts = mention?.parts
                    if isGroup, !me {
                        m.addressed = mention?.target ?? Addressing.mention(m.text, myNames: given)
                        if m.addressed == nil, mention == nil, let parent = r[9] { m.addressed = int(parent) != 0 ? .me : .other }
                    }
                    return m
                }
            guard !msgs.isEmpty else { continue }
            let own = db.rows("""
                SELECT ZTEXT FROM ZWAMESSAGE WHERE ZCHATSESSION = ? AND ZISFROMME = 1 AND ZTEXT IS NOT NULL
                ORDER BY ZMESSAGEDATE DESC LIMIT 150
                """, [pk]).reversed().map { str($0[0]) }
            // Neuere Chats laufen über eine anonyme Kennung (…@lid) statt über die Nummer. Die Nummer steht dann nur
            // in WhatsApps Kontakten, und nur bei gespeicherten Kontakten. Ohne Nummer gibt es keinen Direkt-Link.
            let number = jid.hasSuffix("@lid") ? lids[jid] ?? "" : phone(fromJID: jid)
            let name = clean(!partner.isEmpty ? partner : (number.isEmpty ? nil : names.name(for: number)) ?? (number.isEmpty ? "WhatsApp" : number))
            out.append(Conversation(channel: .whatsapp, chatID: jid, name: name, isGroup: isGroup,
                                    handle: isGroup ? "" : number, messages: msgs, ownHistory: own,
                                    muted: int(s[4]) != 0 || muted.contains(jid)))
        }
        return out
    }

    /// "2106…@lid", "49176…:12@s.whatsapp.net" -> nur die Ziffern der Kennung.
    static func digits(_ jid: String) -> String {
        String((jid.split(separator: "@").first ?? "").prefix { $0 != ":" }.filter(\.isNumber))
    }

    /// Kennungen in Gruppen -> Name, und welche davon die eigenen sind. Gespeicherte Kontakte gehen vor, sonst der
    /// Name, den sich jemand in WhatsApp selbst gegeben hat.
    static func groupPeople(_ db: DB, lids: [String: String], names: ContactNames) -> (names: [String: String], mine: Set<String>) {
        var out: [String: String] = [:]
        let push = db.columns("ZWAPROFILEPUSHNAME")
        if push.isSuperset(of: ["ZJID", "ZPUSHNAME"]) {
            for r in db.rows("SELECT ZJID, ZPUSHNAME FROM ZWAPROFILEPUSHNAME WHERE ZJID IS NOT NULL AND ZPUSHNAME IS NOT NULL") {
                let n = clean(str(r[1]))
                if !n.isEmpty { out[digits(str(r[0]))] = n }
            }
        }
        if db.columns("ZWAGROUPMEMBER").isSuperset(of: ["ZMEMBERJID", "ZCONTACTNAME"]) {
            for r in db.rows("SELECT DISTINCT ZMEMBERJID, ZCONTACTNAME FROM ZWAGROUPMEMBER WHERE ZMEMBERJID IS NOT NULL AND ZCONTACTNAME IS NOT NULL") {
                let n = clean(str(r[1]))
                if n.contains(where: \.isLetter) { out[digits(str(r[0]))] = n }
            }
        }
        var mine = Set(names.myNumbers.map { $0.filter(\.isNumber) }.filter { $0.count >= 8 })
        for (lid, number) in lids {
            if let n = names.name(for: number) { out[digits(lid)] = n; out[digits(number)] = n }
            if names.isMine(number) { mine.insert(digits(lid)); mine.insert(digits(number)) }
        }
        return (out, mine)
    }

    /// Neueste Nachrichten eines WhatsApp-Chats (für die Assistentin im Chat mit sich selbst), älteste zuerst.
    static func whatsAppMessages(jid: String, limit: Int = 15) -> [InboxMessage] {
        guard let db = DB(copyOf: whatsAppDB),
              let pk = db.rows("SELECT Z_PK FROM ZWACHATSESSION WHERE ZCONTACTJID = ? LIMIT 1", [jid]).first.map({ int($0[0]) })
        else { return [] }
        return db.rows("""
            SELECT Z_PK, IFNULL(ZTEXT,''), ZMESSAGEDATE, IFNULL(ZISFROMME,0) FROM ZWAMESSAGE
            WHERE ZCHATSESSION = ? AND ZTEXT IS NOT NULL ORDER BY ZMESSAGEDATE DESC LIMIT ?
            """, [pk, Int64(limit)]).reversed().map { r in
                InboxMessage(id: "\(int(r[0]))", sender: "", text: str(r[1]),
                             date: Date(timeIntervalSinceReferenceDate: double(r[2])), isFromMe: int(r[3]) != 0)
            }
    }

    /// Chat mit sich selbst finden: Einzelchat, in dem man in den letzten 15 Minuten "attachbar" geschrieben hat und
    /// in dem noch nie jemand anderes etwas geschrieben hat.
    static func whatsAppSelfChat() -> (jid: String, name: String, number: String)? {
        guard let db = DB(copyOf: whatsAppDB) else { return nil }
        let since = Date().timeIntervalSinceReferenceDate - 15 * 60
        let rows = db.rows("""
            SELECT s.Z_PK, IFNULL(s.ZCONTACTJID,''), IFNULL(s.ZPARTNERNAME,'') FROM ZWAMESSAGE m
            JOIN ZWACHATSESSION s ON s.Z_PK = m.ZCHATSESSION
            WHERE m.ZISFROMME = 1 AND m.ZMESSAGEDATE > ? AND LOWER(TRIM(m.ZTEXT)) IN ('attachbar', 'hey attachbar', 'hi attachbar')
            ORDER BY m.ZMESSAGEDATE DESC
            """, [since])
        for r in rows {
            let pk = int(r[0]), jid = str(r[1])
            guard !jid.hasSuffix("@g.us"), !jid.isEmpty else { continue }
            let incoming = db.rows("SELECT COUNT(*) FROM ZWAMESSAGE WHERE ZCHATSESSION = ? AND IFNULL(ZISFROMME,0) = 0", [pk])
                .first.map { int($0[0]) } ?? 1
            guard incoming == 0 else { continue }
            let number = jid.hasSuffix("@lid") ? lidPhones()[jid] ?? "" : phone(fromJID: jid)
            return (jid, clean(str(r[2]).isEmpty ? "WhatsApp" : str(r[2])), number)
        }
        return nil
    }

    private nonisolated(unsafe) static var lidCache: (stamp: Date, map: [String: String])?
    private static let lidLock = NSLock()

    /// Anonyme WhatsApp-Kennung (…@lid) -> Telefonnummer (+49…), aus WhatsApps Kontaktdatenbank.
    static func lidPhones() -> [String: String] {
        let url = whatsAppDB.deletingLastPathComponent().appendingPathComponent("ContactsV2.sqlite")
        let stamp = [url, URL(fileURLWithPath: url.path + "-wal")]
            .compactMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }.max() ?? .distantPast
        lidLock.lock(); defer { lidLock.unlock() }
        if let c = lidCache, c.stamp == stamp { return c.map }
        var map: [String: String] = [:]
        if let db = DB(copyOf: url), db.columns("ZWAADDRESSBOOKCONTACT").isSuperset(of: ["ZLID", "ZWHATSAPPID"]) {
            for r in db.rows("SELECT ZLID, ZWHATSAPPID FROM ZWAADDRESSBOOKCONTACT WHERE ZLID IS NOT NULL AND ZWHATSAPPID IS NOT NULL") {
                let lid = str(r[0]), wa = str(r[1])
                guard lid.hasSuffix("@lid"), wa.hasSuffix("@s.whatsapp.net") else { continue }
                map[lid] = phone(fromJID: wa)
            }
        }
        lidCache = (stamp, map)
        return map
    }

    /// iMessage speichert Pfade mit "~" (z. B. ~/Library/Messages/Attachments/…).
    static func imagePath(iMessage raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let path = (raw as NSString).expandingTildeInPath
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// WhatsApp speichert Pfade relativ zum Ordner "Message" im Gruppen-Container. Erst das Bild, dann die Vorschau.
    static func imagePath(whatsApp candidates: [String]) -> String? {
        let base = whatsAppDB.deletingLastPathComponent()
        for raw in candidates where !raw.isEmpty {
            let rel = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
            for url in [base.appendingPathComponent("Message").appendingPathComponent(rel), base.appendingPathComponent(rel)]
            where FileManager.default.fileExists(atPath: url.path) {
                return url.path
            }
        }
        return nil
    }

    /// Stummgeschaltete Chats (falls die Tabelle existiert; das Schema ändert sich je nach WhatsApp-Version).
    static func mutedJIDs(_ db: DB) -> Set<String> {
        let cols = db.columns("ZWAPUSHSETTINGS")
        guard cols.contains("ZJID"), cols.contains("ZMUTEDUNTILDATE") else { return [] }
        let now = Date().timeIntervalSinceReferenceDate
        return Set(db.rows("SELECT ZJID FROM ZWAPUSHSETTINGS WHERE ZMUTEDUNTILDATE > ?", [now]).map { str($0[0]) })
    }

    static func mediaLabel(_ type: Int64) -> String {
        switch type {
        case 1: return "[Image]"
        case 2: return "[Video]"
        case 3: return "[Voice Message]"
        case 4: return "[Contact]"
        case 5: return "[Location]"
        case 7: return "[Link]"
        case 8: return "[Document]"
        case 15: return "[Sticker]"
        default: return ""
        }
    }

    /// Unsichtbare Richtungszeichen (WhatsApp setzt sie um Telefonnummern) entfernen.
    static func clean(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { !(0x200E...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value)
            && !(0x2066...0x2069).contains($0.value) })).trimmingCharacters(in: .whitespaces)
    }

    static func phone(fromJID jid: String) -> String {
        let digits = jid.split(separator: "@").first.map(String.init) ?? jid
        return digits.allSatisfy(\.isNumber) ? "+" + digits : digits
    }

    // MARK: Diagnose (ohne Inhalte)

    static func idDiagnose() -> String {
        var out: [String] = []
        let base = whatsAppDB.deletingLastPathComponent()
        guard let db = DB(copyOf: whatsAppDB) else { return "WhatsApp: no access" }
        let jids = db.rows("SELECT IFNULL(ZCONTACTJID,'') FROM ZWACHATSESSION").map { str($0[0]) }
        var suffixes: [String: Int] = [:]
        for j in jids { suffixes[j.split(separator: "@").last.map(String.init) ?? "-", default: 0] += 1 }
        out.append("chat ids: " + suffixes.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))
        for t in db.tables() {
            let cols = db.columns(t)
            let hits = cols.filter { $0.uppercased().contains("LID") || $0.uppercased().contains("PHONE") || $0.uppercased().contains("JID") }
            if !hits.isEmpty { out.append("  ChatStorage.\(t): " + hits.sorted().joined(separator: ",")) }
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        out.append("files: " + files.filter { $0.hasSuffix(".sqlite") }.sorted().joined(separator: ","))
        for f in files where f.hasSuffix(".sqlite") && f != "ChatStorage.sqlite" {
            guard let other = DB(copyOf: base.appendingPathComponent(f)) else { continue }
            for t in other.tables() {
                let cols = other.columns(t)
                let hits = cols.filter { $0.uppercased().contains("LID") || $0.uppercased().contains("PHONE") || $0.uppercased().contains("JID") }
                if !hits.isEmpty {
                    let n = int(other.rows("SELECT count(*) FROM \(t)").first?[0])
                    out.append("  \(f).\(t) (\(n) rows): " + hits.sorted().joined(separator: ","))
                }
            }
        }
        func shape(_ v: String) -> String {
            String(v.map { $0.isNumber ? "9" : $0.isLetter ? "a" : $0 }).replacingOccurrences(of: "9999", with: "9")
                .replacingOccurrences(of: "999", with: "9").replacingOccurrences(of: "99", with: "9")
        }
        let lidChats = Set(jids.filter { $0.hasSuffix("@lid") })
        let lidDigits = Set(lidChats.map { String($0.split(separator: "@")[0]) })
        if let lidDB = DB(copyOf: base.appendingPathComponent("LID.sqlite")) {
            out.append("LID.ZWAZACCOUNT: " + lidDB.columns("ZWAZACCOUNT").sorted().joined(separator: ","))
            for col in lidDB.columns("ZWAZACCOUNT").sorted() {
                let vals = lidDB.rows("SELECT \(col) FROM ZWAZACCOUNT WHERE \(col) IS NOT NULL LIMIT 3").map { "\($0[0] ?? "")" }
                out.append("    \(col): " + vals.map(shape).joined(separator: " | "))
                let all = Set(lidDB.rows("SELECT \(col) FROM ZWAZACCOUNT WHERE \(col) IS NOT NULL").map { "\($0[0] ?? "")" })
                let hit = lidChats.filter { all.contains($0) }.count + lidDigits.filter { all.contains($0) }.count
                if hit > 0 { out.append("      matches lid chats: \(hit)") }
            }
        }
        if let cdb = DB(copyOf: base.appendingPathComponent("ContactsV2.sqlite")) {
            for col in ["ZLID", "ZPHONENUMBER", "ZWHATSAPPID"] where cdb.columns("ZWAADDRESSBOOKCONTACT").contains(col) {
                let vals = cdb.rows("SELECT \(col) FROM ZWAADDRESSBOOKCONTACT WHERE \(col) IS NOT NULL LIMIT 3").map { "\($0[0] ?? "")" }
                let all = Set(cdb.rows("SELECT \(col) FROM ZWAADDRESSBOOKCONTACT WHERE \(col) IS NOT NULL").map { "\($0[0] ?? "")" })
                let hit = lidChats.filter { all.contains($0) }.count + lidDigits.filter { all.contains($0) }.count
                out.append("  Contacts.\(col): " + vals.map(shape).joined(separator: " | ") + " · lid matches \(hit)")
            }
            out.append("  Contacts cols: " + cdb.columns("ZWAADDRESSBOOKCONTACT").sorted().joined(separator: ","))
        }
        let lidMap = lidPhones()
        out.append("lid chats with number: \(lidChats.filter { lidMap[$0] != nil }.count) of \(lidChats.count)")
        let imRaw = iMessages(days: 60, names: ContactNames()).flatMap(\.messages)
        out.append("iMessage messages (60 days): \(imRaw.count)")
        out.append("iMessage [Image]/[Attachment] texts: \(imRaw.filter { $0.text == "[Image]" }.count)/\(imRaw.filter { $0.text == "[Attachment]" }.count)")
        // Bilder: wie viele Bildnachrichten einen Pfad haben und ob die Datei gefunden wird
        let names = ContactNames()
        let convs = whatsApp(days: 60, names: names)
        let images = convs.flatMap(\.messages).filter { $0.text == "[Image]" || $0.text == "[Sticker]" || $0.imagePath != nil }
        out.append("recent image messages: \(images.count), file found: \(images.filter { $0.imagePath != nil }.count)")
        let im = iMessages(days: 60, names: names).flatMap(\.messages)
        out.append("iMessage image messages with file: \(im.filter { $0.imagePath != nil }.count)")
        return out.joined(separator: "\n")
    }

    static func diagnose() -> String {
        var out: [String] = []
        for (label, url) in [("iMessage", iMessageDB), ("WhatsApp", whatsAppDB)] {
            switch access(url) {
            case .missing: out.append("\(label): no database found"); continue
            case .noPermission: out.append("\(label): no access (AttachBar is missing Full Disk Access)"); continue
            case .ok: break
            }
            guard let db = DB(copyOf: url) else { out.append("\(label): copy failed"); continue }
            let t = db.tables()
            out.append("\(label): \(t.count) tables")
            for table in ["chat", "message", "handle", "ZWACHATSESSION", "ZWAMESSAGE", "ZWAGROUPMEMBER", "ZWAPUSHSETTINGS"] where t.contains(table) {
                out.append("  \(table): " + db.columns(table).sorted().joined(separator: ","))
            }
        }
        return out.joined(separator: "\n")
    }
}

/// Telefonnummern und Mail-Adressen zu Namen aus den Kontakten (nur im Speicher).
final class ContactNames: @unchecked Sendable {
    private var byKey: [String: String] = [:]
    /// Alle Kontakte mit Mail-Adresse oder Telefonnummer (für die Empfänger-Auswahl).
    private(set) var entries: [(name: String, value: String, isEmail: Bool)] = []
    /// Eigene Nummern aus der eigenen Kontaktkarte.
    private(set) var myNumbers: [String] = []

    func isMine(_ number: String) -> Bool {
        let n = Self.normalize(number)
        return n.count >= 8 && myNumbers.contains { Self.normalize($0) == n }
    }

    init() {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
                    CNContactOrganizationNameKey] as [CNKeyDescriptor]
        if let me = try? CNContactStore().unifiedMeContactWithKeys(toFetch: [CNContactPhoneNumbersKey as CNKeyDescriptor]) {
            myNumbers = me.phoneNumbers.map(\.value.stringValue)
        }
        let req = CNContactFetchRequest(keysToFetch: keys)
        try? CNContactStore().enumerateContacts(with: req) { c, _ in
            let name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            let display = name.isEmpty ? c.organizationName : name
            guard !display.isEmpty else { return }
            for p in c.phoneNumbers {
                self.byKey[Self.normalize(p.value.stringValue)] = display
                self.entries.append((display, p.value.stringValue, false))
            }
            for e in c.emailAddresses {
                self.byKey[(e.value as String).lowercased()] = display
                self.entries.append((display, (e.value as String).lowercased(), true))
            }
        }
    }

    /// Letzte 9 Ziffern reichen zum Abgleich (+49 176 …, 0176 …).
    static func normalize(_ s: String) -> String {
        if s.contains("@") { return s.lowercased() }
        let digits = s.filter(\.isNumber)
        return String(digits.suffix(9))
    }

    func name(for handle: String) -> String? {
        guard !handle.isEmpty else { return nil }
        return byKey[Self.normalize(handle)]
    }
}
