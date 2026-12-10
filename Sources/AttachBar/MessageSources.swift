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
            tmp = FileManager.default.temporaryDirectory.appendingPathComponent("attachbar-\(UUID().uuidString)")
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
                SELECT m.guid, m.text, m.attributedBody, m.date, m.is_from_me, IFNULL(h.id,''), m.cache_has_attachments
                FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE cmj.chat_id = ? AND m.associated_message_type = 0 AND m.item_type = 0
                ORDER BY m.date DESC LIMIT 25
                """, [chatRow]).reversed().compactMap { r -> InboxMessage? in
                    var text = str(r[1])
                    if text.isEmpty, let body = r[2] as? Data { text = attributedText(body) ?? "" }
                    text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { text = int(r[6]) != 0 ? "[Attachment]" : "" }
                    guard !text.isEmpty else { return nil }
                    let me = int(r[4]) != 0
                    let sender = me ? "" : names.name(for: str(r[5])) ?? str(r[5])
                    return InboxMessage(id: str(r[0]), sender: sender, text: text, date: date(int(r[3])), isFromMe: me)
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
        var out: [Conversation] = []
        for s in sessions {
            let pk = int(s[0]), jid = str(s[1]), partner = str(s[2])
            guard !jid.hasSuffix("@status"), !jid.hasSuffix("@broadcast"), !jid.hasSuffix("@newsletter"), !jid.isEmpty else { continue }
            let isGroup = jid.hasSuffix("@g.us") || int(s[3]) == 1
            let msgs = db.rows("""
                SELECT m.Z_PK, IFNULL(m.ZTEXT,''), m.ZMESSAGEDATE, IFNULL(m.ZISFROMME,0), IFNULL(m.ZMESSAGETYPE,0),
                       IFNULL(gm.ZCONTACTNAME,''), IFNULL(m.ZFROMJID,'')
                FROM ZWAMESSAGE m LEFT JOIN ZWAGROUPMEMBER gm ON gm.Z_PK = m.ZGROUPMEMBER
                WHERE m.ZCHATSESSION = ? ORDER BY m.ZMESSAGEDATE DESC LIMIT 25
                """, [pk]).reversed().compactMap { r -> InboxMessage? in
                    var text = str(r[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let type = int(r[4])
                    if text.isEmpty { text = mediaLabel(type) }
                    guard !text.isEmpty, type != 6, type != 10 else { return nil }   // 6/10: Systemmeldungen
                    let me = int(r[3]) != 0
                    var sender = me ? "" : str(r[5])
                    if !me, sender.isEmpty, isGroup { sender = names.name(for: phone(fromJID: str(r[6]))) ?? "" }
                    return InboxMessage(id: "\(int(r[0]))", sender: sender, text: text,
                                        date: Date(timeIntervalSinceReferenceDate: double(r[2])), isFromMe: me)
                }
            guard !msgs.isEmpty else { continue }
            let own = db.rows("""
                SELECT ZTEXT FROM ZWAMESSAGE WHERE ZCHATSESSION = ? AND ZISFROMME = 1 AND ZTEXT IS NOT NULL
                ORDER BY ZMESSAGEDATE DESC LIMIT 150
                """, [pk]).reversed().map { str($0[0]) }
            let name = clean(!partner.isEmpty ? partner : names.name(for: phone(fromJID: jid)) ?? phone(fromJID: jid))
            out.append(Conversation(channel: .whatsapp, chatID: jid, name: name, isGroup: isGroup,
                                    handle: isGroup ? "" : phone(fromJID: jid), messages: msgs, ownHistory: own,
                                    muted: int(s[4]) != 0 || muted.contains(jid)))
        }
        return out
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

    init() {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
                    CNContactOrganizationNameKey] as [CNKeyDescriptor]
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
