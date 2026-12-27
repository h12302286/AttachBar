import Foundation

/// Which mail is someone replying to in Outlook or Apple Mail? The quoted header below the cursor names the
/// sender and subject; with that AttachBar finds the same mail in its inbox and uses the reply it already prepared.
public enum MailMatch {
    public struct Header: Equatable, Sendable {
        public var email: String?
        public var subject: String?
    }

    /// First "From:"/"Von:" address and "Subject:"/"Betreff:" line in the quoted mail.
    public static func header(_ after: String) -> Header {
        var h = Header()
        for raw in after.split(separator: "\n").prefix(80) {
            let line = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*", with: "")
            let lower = line.lowercased()
            if h.email == nil, ["from:", "von:"].contains(where: { lower.hasPrefix($0) }),
               let r = line.range(of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, options: .regularExpression) {
                h.email = String(line[r]).lowercased()
            }
            if h.subject == nil, ["subject:", "betreff:"].contains(where: { lower.hasPrefix($0) }),
               let c = line.firstIndex(of: ":") {
                let s = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { h.subject = s }
            }
            if h.email != nil, h.subject != nil { break }
        }
        return h
    }

    /// "Re: AW: Fwd: Speaker Update" -> "speaker update"
    public static func normalizeSubject(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        while let r = t.range(of: #"^(re|aw|wg|fw|fwd|antw|sv|vs)\s*(\[\d+\])?\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        return t.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func squash(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Is the newest incoming mail of this conversation the one being replied to? `newest`: text of the top quoted mail.
    public static func isNewest(_ c: Conversation, quoted newest: String) -> Bool {
        guard let last = c.messages.last(where: { !$0.isFromMe }) else { return false }
        let start = Array(squash(String(last.text.prefix(200)))), quote = squash(String(newest.prefix(1500)))
        if start.count < 40 { return !start.isEmpty && quote.hasPrefix(String(start)) }
        return [0, 15, 30, 45].contains { start.count >= $0 + 40 && quote.contains(String(start[$0..<($0 + 40)])) }
    }

    /// Older mails from the quoted history that the conversation does not have yet, put in front.
    public static func merged(_ known: [InboxMessage], history: [InboxMessage], limit: Int = 8) -> [InboxMessage] {
        let have = known.map { squash(String($0.text.prefix(400))) }
        let first = known.first?.date ?? .distantFuture
        let older = history.filter { m in
            let t = squash(String(m.text.prefix(200)))
            guard t.count >= 8 else { return false }
            return !have.contains { $0.hasPrefix(String(t.prefix(40))) || (!$0.isEmpty && t.hasPrefix(String($0.prefix(40)))) }
        }
        // Zitate ohne brauchbares Datum liegen vor den bekannten Mails
        let placed = older.map { m in
            m.date < first ? m : InboxMessage(id: m.id, sender: m.sender, text: m.text, date: first.addingTimeInterval(-60), isFromMe: m.isFromMe)
        }
        return Array((placed + known).suffix(limit))
    }

    /// The conversation this reply belongs to, or nil if it is not clear.
    public static func best(in conversations: [Conversation], header: Header, original: String) -> Conversation? {
        let mails = conversations.filter { $0.channel == .mail }
        let subject = header.subject.map(normalizeSubject)
        let quoted = squash(String(original.prefix(1500)))
        func textMatches(_ c: Conversation) -> Bool {
            guard let last = c.messages.last(where: { !$0.isFromMe }) else { return false }
            // A 40-letter piece of the mail found in the quote (skipping a greeting the client may have cut)
            let start = Array(squash(String(last.text.prefix(200))))
            for offset in [0, 15, 30, 45] where start.count >= offset + 40 {
                if quoted.contains(String(start[offset..<(offset + 40)])) { return true }
            }
            return false
        }
        func subjectMatches(_ c: Conversation) -> Bool {
            guard let subject, !subject.isEmpty else { return false }
            return normalizeSubject(c.subject) == subject
        }
        func newest(_ list: [Conversation]) -> Conversation? {
            list.max { ($0.messages.last?.date ?? .distantPast) < ($1.messages.last?.date ?? .distantPast) }
        }
        if let email = header.email {
            let same = mails.filter { $0.handle.lowercased() == email }
            // Same sender and subject several times (e.g. reminders): text first, else the newest
            let subjectHits = same.filter(subjectMatches)
            if let c = subjectHits.first(where: textMatches) ?? newest(subjectHits) ?? same.first(where: textMatches) { return c }
            if same.count == 1, subject == nil { return same[0] }
        }
        let bySubject = mails.filter(subjectMatches)
        if bySubject.count == 1 { return bySubject[0] }
        let byText = mails.filter(textMatches)
        return byText.count == 1 ? byText[0] : nil
    }

    /// Fit a prepared reply to what is already typed: if the greeting is there, start after it.
    public static func adapt(_ reply: String, before: String) -> String {
        let typed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return reply }
        var lines = reply.components(separatedBy: "\n")
        if let first = lines.first, first.count <= 50, first.hasSuffix(",") || first.hasSuffix("!") || first.hasSuffix(":") {
            lines.removeFirst()
            while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        }
        let rest = lines.joined(separator: "\n")
        // Directly after the greeting line: one empty line in between, like the mail would have it
        if before.hasSuffix("\n\n") { return rest }
        if before.hasSuffix("\n") { return "\n" + rest }
        return "\n\n" + rest
    }
}
