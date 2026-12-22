import Foundation
import AttachBarCore

/// Apple Mail über die eigene Datenbank ("Envelope Index") durchsuchen. Spotlight indexiert Mail auf manchen Macs
/// gar nicht (dann fand die Suche nie etwas). Die Kopie der Datenbank und die Dateiliste gelten 10 Minuten.
final class MailIndex: @unchecked Sendable {
    static let shared = MailIndex()

    struct Hit {
        let id: Int64
        let subject: String
        let from: String
        let date: Date
        let file: URL?
    }

    private let lock = NSLock()
    private var db: MessageSources.DB?
    private var files: [Int64: URL] = [:]
    private var loaded = Date.distantPast

    /// Im Hintergrund vorladen, damit die erste Suche beim Tippen schnell ist.
    func warm() { DispatchQueue.global(qos: .utility).async { self.lock.lock(); _ = self.open(); self.lock.unlock() } }

    /// Unter `lock` aufrufen.
    private func open() -> MessageSources.DB? {
        if db == nil || Date().timeIntervalSince(loaded) > 600, let url = AppleMail.indexURL, let fresh = MessageSources.DB(copyOf: url) {
            let version = url.deletingLastPathComponent().deletingLastPathComponent()
            var f: [Int64: URL] = [:]
            for b in AppleMail.boxes(fresh) { f.merge(AppleMail.emlxFiles(b, version: version)) { a, _ in a } }
            db = fresh
            files = f
            loaded = Date()
        }
        return db
    }

    /// Mails der letzten `days` Tage (neueste zuerst), in deren Betreff, Kurztext oder Absender mindestens `need` der
    /// Begriffe vorkommen; die mit den meisten Treffern zuerst.
    func search(terms: [String], need: Int, days: Int = 365, limit: Int = 40) -> [Hit] {
        let terms = Array(terms.filter { $0.count >= 3 }.prefix(6))
        guard !terms.isEmpty else { return [] }
        lock.lock(); defer { lock.unlock() }
        guard let db = open() else { return [] }
        let one = "(CASE WHEN (IFNULL(s.subject,'') LIKE ? OR IFNULL(su.summary,'') LIKE ? OR IFNULL(a.comment,'') LIKE ?) THEN 1 ELSE 0 END)"
        let score = Array(repeating: one, count: terms.count).joined(separator: " + ")
        var args: [Any] = []
        for t in terms { let p = "%\(t)%"; args += [p, p, p] }
        let since = Date().timeIntervalSince1970 - Double(days) * 86400
        args += [since, Int64(max(1, need)), Int64(limit)]
        let rows = db.rows("""
            SELECT * FROM (
              SELECT m.ROWID, IFNULL(s.subject,''), IFNULL(a.comment, IFNULL(a.address,'')), m.date_received, \(score) AS sc
              FROM messages m LEFT JOIN subjects s ON s.ROWID = m.subject LEFT JOIN summaries su ON su.ROWID = m.summary
              LEFT JOIN addresses a ON a.ROWID = m.sender
              WHERE IFNULL(m.deleted,0) = 0 AND m.date_received > ?
            ) WHERE sc >= ? ORDER BY sc DESC, date_received DESC LIMIT ?
            """, args)
        return rows.map { r in
            let id = MessageSources.int(r[0])
            return Hit(id: id, subject: MessageSources.str(r[1]), from: MessageSources.str(r[2]),
                       date: AppleMail.date(r[3]), file: files[id])
        }
    }

    /// Links aus Mails zu einem Thema ("sommerfest"), mit der Zahl der Mails, in denen sie stehen.
    func links(topic: [String]) -> [LinkSuggest.Candidate] {
        let hits = search(terms: topic, need: topic.count >= 3 ? 2 : topic.count, limit: 80)
        let mails: [(links: [String], date: Date)] = hits.compactMap { h in
            guard let f = h.file, let data = try? FileHandle(forReadingFrom: f).read(upToCount: 300_000) else { return nil }
            return (MailLinks.extract(String(decoding: data, as: UTF8.self)), h.date)
        }
        return MailLinks.candidates(mails)
    }
}
