import Foundation
import AttachBarCore

/// Adressbuch aus Kontakten und Apple-Mail-Verlauf (wem man schreibt, wer einem schreibt). Lädt im Hintergrund,
/// alle 20 Minuten neu; bis dahin gilt der letzte Stand.
final class AddressBookSource: @unchecked Sendable {
    private let lock = NSLock()
    private var book = AddressBook()
    private var loadedAt = Date.distantPast
    private var loading = false
    private let contacts: ContactsSource

    init(contacts: ContactsSource) { self.contacts = contacts }

    var current: AddressBook {
        lock.lock(); defer { lock.unlock() }
        return book
    }

    func refreshIfNeeded() {
        lock.lock()
        guard !loading, Date().timeIntervalSince(loadedAt) > 1200 else { lock.unlock(); return }
        loading = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            let b = AddressBook(contacts.addressEntries() + Self.mailEntries())
            lock.lock(); book = b; loadedAt = Date(); loading = false; lock.unlock()
        }
    }

    /// Absender und Empfänger der letzten zwei Jahre aus Apple Mails Übersicht (nur Adressen und Namen).
    static func mailEntries() -> [AddressBook.Entry] {
        guard let url = AppleMail.indexURL, let db = MessageSources.DB(copyOf: url) else { return [] }
        let all = AppleMail.boxes(db)
        let sentIDs = all.filter(\.isSent).map { String($0.id) }.joined(separator: ",")
        let since = Date().timeIntervalSince1970 - 730 * 86400
        var out: [AddressBook.Entry] = []
        // Empfänger eigener Mails: an wen man schreibt
        if !sentIDs.isEmpty {
            for r in db.rows("""
                SELECT IFNULL(a.address,''), IFNULL(a.comment,''), COUNT(*), MAX(m.date_received)
                FROM recipients r JOIN addresses a ON a.ROWID = r.address JOIN messages m ON m.ROWID = r.message
                WHERE m.mailbox IN (\(sentIDs)) AND m.date_received > ? GROUP BY a.ROWID
                """, [since]) {
                out.append(.init(name: MessageSources.str(r[1]), email: MessageSources.str(r[0]),
                                 sent: Int(MessageSources.int(r[2])), last: AppleMail.date(r[3])))
            }
        }
        // Absender: wer einem schreibt
        for r in db.rows("""
            SELECT IFNULL(a.address,''), IFNULL(a.comment,''), COUNT(*), MAX(m.date_received)
            FROM messages m JOIN addresses a ON a.ROWID = m.sender
            WHERE m.date_received > ? AND IFNULL(m.deleted,0) = 0 GROUP BY a.ROWID
            """, [since]) {
            out.append(.init(name: MessageSources.str(r[1]), email: MessageSources.str(r[0]),
                             received: Int(MessageSources.int(r[2])), last: AppleMail.date(r[3])))
        }
        return out
    }
}
