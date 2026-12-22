import Foundation

/// "link für sommerfest website:" beim Tippen: Der Satz verlangt nach einem Link. Dann kommt der Link direkt aus den
/// eigenen Mails und Links, ohne Modell.
public enum LinkAsk {
    public struct Ask: Equatable, Sendable {
        /// Worum es geht ("sommerfest"), ohne Wörter wie "link", "website", "für".
        public let topic: [String]
        /// Vor dem Link ein Leerzeichen einfügen (Text endet direkt mit ":").
        public let needsSpace: Bool
    }

    static let linkWords: Set<String> = ["link", "links", "url", "website", "webseite", "homepage", "seite", "page", "site",
                                         "landingpage", "anmeldelink", "einladungslink", "anmeldeseite", "weblink"]
    static let filler: Set<String> = ["fur", "for", "zur", "zum", "der", "die", "das", "den", "dem", "des", "the", "our", "unser",
                                      "unsere", "unserer", "unseren", "euer", "eure", "hier", "here", "ist", "mal", "nochmal",
                                      "again", "und", "and", "mit", "with", "von", "from", "eine", "einen", "neue", "new", "deine",
                                      "dein", "your", "meine", "mein", "dazu", "noch", "auch", "also", "this", "that", "dieser",
                                      "diese", "zu", "to", "ein"]

    /// "From 73 mails · 2 chats" (nil, wenn der Link aus keiner der beiden Quellen kommt).
    public static func sourceLabel(mails: Int, chats: Int) -> String? {
        var parts: [String] = []
        if mails > 0 { parts.append("\(mails) mail" + (mails == 1 ? "" : "s")) }
        if chats > 0 { parts.append("\(chats) chat message" + (chats == 1 ? "" : "s")) }
        return parts.isEmpty ? nil : "From " + parts.joined(separator: " · ")
    }

    public static func parse(_ text: String) -> Ask? {
        let trimmed = text.replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
        guard trimmed.hasSuffix(":") else { return nil }
        // Nur der letzte Satz bzw. die letzte Zeile zählt
        var segment = String(trimmed.dropLast())
        if let cut = segment.lastIndex(where: { ".!?\n".contains($0) }) { segment = String(segment[segment.index(after: cut)...]) }
        let words = LinkSuggest.words(segment)
        guard words.count <= 8, words.contains(where: linkWords.contains) else { return nil }
        let topic = words.filter { !linkWords.contains($0) && !filler.contains($0) }
        guard !topic.isEmpty else { return nil }
        return Ask(topic: topic, needsSpace: trimmed == text)
    }
}

/// Links in Mails finden und zählen (Rohtext einer .emlx-Datei, quoted-printable wird aufgelöst).
public enum MailLinks {
    /// Teile der Adresse, die nie gemeint sind.
    static let noise = ["unsubscribe", "abmelden", "/track", "click.", "go.microsoft.com", "ec.europa.eu/consumers",
                        "google.com/maps", "maps.google", "schemas.", "outlook.office", "zoom.us/j"]
    /// Ganze Seiten (mit Unterseiten wie "de.linkedin.com"), am Hostnamen geprüft: "x.com" trifft nicht dropbox.com.
    static let noiseHosts = ["linkedin.com", "facebook.com", "instagram.com", "twitter.com", "x.com", "bsky.app", "youtube.com",
                             "apple.com", "microsoft.com", "w3.org", "aka.ms"]
    static func isNoise(_ bare: String) -> Bool {
        let h = LinkSuggest.host(bare)
        return noise.contains(where: bare.contains) || noiseHosts.contains { h == $0 || h.hasSuffix("." + $0) }
    }
    static let fileTypes = [".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp", ".css", ".js", ".ico"]

    /// Alle Web-Adressen im Rohtext, ohne Tracking, Bilder und Abmeldelinks.
    public static func extract(_ raw: String) -> [String] {
        let decoded = raw.range(of: "content-transfer-encoding:", options: .caseInsensitive) != nil ? MIMEParts.decode(raw) : raw
        let text = decoded.replacingOccurrences(of: "=\r\n", with: "").replacingOccurrences(of: "=\n", with: "")
            .replacingOccurrences(of: "=3D", with: "=").replacingOccurrences(of: "&amp;", with: "&")
        guard let re = try? NSRegularExpression(pattern: "https?://[^\\s\"'<>()\\[\\]{}|\\\\^`]+", options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        var seen = Set<String>(), out: [String] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var url = LinkSuggest.unwrap(ns.substring(with: m.range))
            while let last = url.last, ".,;:!?*>".contains(last) { url.removeLast() }
            let b = LinkSuggest.bare(url)
            guard LinkSuggest.isWebAddress(url), !isNoise(b),
                  !fileTypes.contains(where: { b.hasSuffix($0) || b.contains($0 + "?") }), seen.insert(b).inserted else { continue }
            out.append(url)
        }
        return out
    }

    /// Kandidaten aus mehreren Mails (je Mail ihre Links): `uses` = in wie vielen Mails der Link steht. Abgeschnittene
    /// Varianten (Anfang eines häufigeren Links) fallen weg. Der Titel bleibt leer: passen muss der Link selbst.
    public static func candidates(_ mails: [(links: [String], date: Date)]) -> [LinkSuggest.Candidate] {
        var count: [String: (url: String, n: Int, last: Date)] = [:]
        for m in mails {
            for u in Set(m.links.map { LinkSuggest.bare($0) }) {
                let full = m.links.first { LinkSuggest.bare($0) == u } ?? u
                let cur = count[u]
                count[u] = (cur?.url ?? full, (cur?.n ?? 0) + 1, max(cur?.last ?? .distantPast, m.date))
            }
        }
        let keys = Array(count.keys)
        return count.filter { k, v in
            !keys.contains { o in o != k && o.hasPrefix(k) && (count[o]?.n ?? 0) > v.n }
        }.map { LinkSuggest.Candidate(url: $0.value.url, title: "", uses: $0.value.n, last: $0.value.last) }
         .sorted { ($0.uses ?? 0) > ($1.uses ?? 0) }
    }
}

/// Links aus Chat-Nachrichten (WhatsApp, iMessage). Steht genau ein Link in der Nachricht, zählt ihr Text als
/// Titel ("Hier der Link zur Sommerfest: …"), so passt auch ein Link, dessen Adresse das Thema nicht enthält.
public enum ChatLinkCandidates {
    public static func from(_ messages: [(text: String, date: Date)]) -> [LinkSuggest.Candidate] {
        var titles: [String: (title: String, date: Date)] = [:]
        var mails: [(links: [String], date: Date)] = []
        for m in messages {
            let links = MailLinks.extract(m.text)
            guard !links.isEmpty else { continue }
            mails.append((links, m.date))
            if links.count == 1 {
                var t = m.text
                for l in links { t = t.replacingOccurrences(of: l, with: " ") }
                t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let b = LinkSuggest.bare(links[0])
                if !t.isEmpty, m.date >= (titles[b]?.date ?? .distantPast) { titles[b] = (String(t.prefix(120)), m.date) }
            }
        }
        return MailLinks.candidates(mails).map { c in
            LinkSuggest.Candidate(url: c.url, title: titles[LinkSuggest.bare(c.url)]?.title ?? "", uses: c.uses, last: c.last)
        }
    }
}
