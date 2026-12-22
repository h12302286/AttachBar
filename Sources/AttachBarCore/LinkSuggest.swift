import Foundation

/// Link-Felder ("Insert Link" in Outlook, Word, Mail, Notion …): schlägt sofort die passende Adresse vor, ohne
/// Modell. Quellen: eigene Links aus den Signaturen (je Konto) und Links aus dem Gedächtnis. Der angezeigte Text
/// ("LinkedIn") und das Konto, von dem die Mail geht, entscheiden, welcher Link passt.
public enum LinkSuggest {
    public struct Candidate: Equatable, Sendable, Codable {
        public let url: String
        public let title: String
        /// Eigene Adresse (Konto), zu dessen Signatur der Link gehört; leer bei Links aus dem Gedächtnis.
        public let account: String
        public let own: Bool
        /// Wie oft die Person den Link selbst gesetzt oder verschickt hat (gesendete Mails, Link-Fenster).
        public var uses: Int?
        /// Zuletzt benutzt oder gesehen (für Gleichstände: neuer gewinnt).
        public var last: Date?
        public init(url: String, title: String, account: String = "", own: Bool = false, uses: Int? = nil, last: Date? = nil) {
            self.url = url; self.title = title; self.account = account; self.own = own; self.uses = uses; self.last = last
        }
    }

    public struct Suggestion: Equatable, Sendable {
        /// Was eingefügt wird: Rest hinter dem Getippten, oder die ganze Adresse bei `replaceAll`.
        public let text: String
        public let url: String
        /// Das Getippte passt nicht (z. B. "linkedin.com/anna-berger/" ohne "/in/"): ganzes Feld ersetzen.
        public let replaceAll: Bool
        public let label: String
    }

    /// Ist das ein Feld für eine Web-Adresse? (Beschriftung des Felds oder Text daneben)
    public static func isLinkField(label: String) -> Bool {
        let l = label.lowercased()
        if l.contains("mail") || l.contains("search") || l.contains("such") { return false }
        return ["url", "web address", "webadresse", "web-adresse", "internetadresse", "link", "hyperlink", "adresse:",
                "address:", "verknüpfung"].contains { l.contains($0) }
    }

    /// Adresse ohne Schema, "www." und Schrägstrich am Ende, klein geschrieben.
    public static func bare(_ url: String) -> String {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where u.hasPrefix(p) { u.removeFirst(p.count) }
        if u.hasPrefix("www.") { u.removeFirst(4) }
        while u.hasSuffix("/") { u.removeLast() }
        return u
    }

    /// Wörter, die auf eine bestimmte Art Link zeigen.
    static let hints: [String: [String]] = [
        "linkedin": ["linkedin"], "profil": ["linkedin"], "profile": ["linkedin"],
        "termin": ["calendly", "cal.com", "bookings", "zcal"], "buchen": ["calendly", "cal.com", "bookings"],
        "booking": ["calendly", "cal.com", "bookings"], "calendar": ["calendly", "cal.com"], "kalender": ["calendly", "cal.com"],
        "github": ["github"], "website": [], "webseite": [], "homepage": [],
        "anmeldung": ["luma", "lu.ma", "eventbrite", "forms"], "registration": ["luma", "lu.ma", "eventbrite"],
        "event": ["luma", "lu.ma", "eventbrite"],
    ]

    public static func words(_ s: String) -> [String] {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 }
    }

    /// Host ohne "www." ("example.com").
    public static func host(_ bareURL: String) -> String { String(bareURL.split(separator: "/").first ?? "") }

    /// Bester Vorschlag für das Feld. `display`: angezeigter Text bzw. markierter Text in der Mail;
    /// `typed`: was im URL-Feld schon steht; `account`: Absenderadresse, falls erkennbar.
    public static func suggest(display: String, typed: String, account: String?, candidates: [Candidate]) -> Suggestion? {
        let dWords = words(display)
        let dNorm = dWords.joined(separator: " ")
        let typedBare = bare(typed)
        var best: (score: Double, c: Candidate)?
        for c in candidates {
            let b = bare(c.url)
            guard !b.isEmpty else { continue }
            var relevance = 0.0
            let h = host(b)
            let urlText = b + " " + c.title.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            for w in dWords {
                if urlText.contains(w) { relevance += 3 }
                if h.contains(w) { relevance += 2 }     // "Acme's" -> acme.com, nicht eine Seite, die Acme nur erwähnt
                for hint in hints[w] ?? [] where b.contains(hint) { relevance += 3 }
            }
            // Genau so schon einmal verlinkt (gleicher Linktext)
            // (eigene Signatur-Links entscheidet das Konto, nicht ihr Linktext)
            if !c.own, !dNorm.isEmpty, words(c.title).joined(separator: " ") == dNorm { relevance += 3 }
            var score = relevance
            if c.own { score += 1 }
            if let u = c.uses, u > 0 { score += 2 + min(2, Double(u - 1) * 0.5) }
            if let account, !account.isEmpty, c.account.lowercased() == account.lowercased() { score += 2 }
            // Getipptes muss passen: als Anfang, oder als gleiche Seite mit Tippfehler im Pfad (gleicher Profilname)
            if !typedBare.isEmpty {
                if b.hasPrefix(typedBare) || h.hasPrefix(typedBare) { score += 4 }
                else if sameTarget(typedBare, b) { score += 2 }
                else { continue }
            }
            // Ohne Bezug nichts vorschlagen: leeres Feld braucht einen passenden Anzeigetext,
            // nur Getipptes braucht mindestens 3 Zeichen
            if typedBare.isEmpty { guard relevance >= 3 else { continue } }
            else { guard score >= 4, relevance > 0 || typedBare.count >= 3 else { continue } }
            // Kürzere Adresse (Startseite) vor Unterseite, bei sonst gleichem Stand
            score -= Double(b.count) / 1000
            if let cur = best {
                let newer = (c.last ?? .distantPast) > (cur.c.last ?? .distantPast)
                guard score > cur.score + 0.01 || (abs(score - cur.score) <= 0.01 && newer) else { continue }
            }
            best = (score, c)
        }
        guard let c = best?.c else { return nil }
        let full = c.url.hasPrefix("http") ? c.url : "https://" + c.url
        let label = c.own ? "Your link" + (c.account.isEmpty ? "" : " · \(c.account.split(separator: "@").last ?? "")")
            : (c.uses ?? 0) > 0 ? "Already linked" : "Link from memory"
        if typed.isEmpty { return Suggestion(text: full, url: full, replaceAll: false, label: label) }
        // Rest hinter dem Getippten, in der Schreibweise, die das Getippte nutzt (mit oder ohne https://, www.)
        let t = typed.lowercased()
        let noScheme = full.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
        let noWWW = noScheme.hasPrefix("www.") ? String(noScheme.dropFirst(4)) : noScheme
        for form in [full, noScheme, noWWW, "www." + noWWW] where form.lowercased().hasPrefix(t) {
            let rest = String(form.dropFirst(typed.count))
            return rest.isEmpty ? nil : Suggestion(text: rest, url: full, replaceAll: false, label: label)
        }
        return bare(typed) == bare(full) ? nil : Suggestion(text: full, url: full, replaceAll: true, label: label + " · replaces")
    }

    /// Echte Web-Adresse mit Host wie "example.com" (nicht "http://tel.:+49 …").
    public static func isWebAddress(_ url: String) -> Bool {
        host(bare(url)).range(of: "^[a-z0-9-]+(\\.[a-z0-9-]+)*\\.[a-z]{2,}(:[0-9]+)?$", options: .regularExpression) != nil
    }

    /// Outlook-Schutzlinks ("…safelinks.protection.outlook.com/?url=…") auf die echte Adresse zurückführen.
    /// Auch Weiterleitungen über urlwatch.com ("?b=" + Base64 der Adresse).
    public static func unwrap(_ url: String) -> String {
        guard let c = URLComponents(string: url), let items = c.queryItems else { return url }
        // Schutz-Weiterleitungen (Outlook Safe Links, Trend Micro und ähnliche) mit der echten Adresse in "url="
        let l = url.lowercased()
        if l.contains("safelinks.protection.outlook.com") || l.contains("urlprotect") || l.contains("/clicktime/"),
           let inner = items.first(where: { $0.name.lowercased() == "url" })?.value, inner.lowercased().hasPrefix("http") {
            return inner
        }
        if url.contains("urlwatch.com"), var b = items.first(where: { $0.name == "b" })?.value {
            b = b.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while b.count % 4 != 0 { b += "=" }
            if let d = Data(base64Encoded: b), let inner = String(data: d, encoding: .utf8), inner.hasPrefix("http") { return inner }
        }
        return url
    }

    /// Links, die die Person in einer gesendeten Mail selbst gesetzt hat: nur der eigene Teil (ohne zitierte
    /// Nachricht), ohne Signatur-Links und ohne Abmelde- und Tracking-Adressen.
    public static func sentLinks(inHTML html: String, account: String, signature: String?, at: Date) -> [Candidate] {
        var own = html
        let lower = html.lowercased()
        let cuts = ["id=\"appendonsend\"", "id=\"divrplyfwdmsg\"", "<blockquote", "class=\"gmail_quote", "id=\"mail-editor-reference-message-container\"",
                    "<hr"]
        if let cut = cuts.compactMap({ lower.range(of: $0)?.lowerBound }).min() {
            own = String(html[..<html.index(html.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: cut))])
        }
        let sig = Set(signature.map { links(inHTML: $0, account: account).map { bare($0.url) } } ?? [])
        let skip = ["unsubscribe", "abmelden", "/track", "click.", "aka.ms", "go.microsoft.com", "teams.microsoft.com/l/meetup"]
        return links(inHTML: own, account: account, own: false, at: at).filter { c in
            let b = bare(c.url)
            return !sig.contains(b) && !skip.contains { b.contains($0) }
        }
    }

    /// Gleiche Adresse zusammenfassen: Anzahl Nutzungen addiert, neuester Linktext und Zeitpunkt.
    public static func merge(_ list: [Candidate]) -> [Candidate] {
        var byURL: [String: Candidate] = [:]
        var order: [String] = []
        for c in list {
            let k = bare(c.url)
            guard var cur = byURL[k] else { byURL[k] = c; order.append(k); continue }
            cur.uses = (cur.uses ?? 0) + (c.uses ?? 0)
            if (c.last ?? .distantPast) > (cur.last ?? .distantPast) {
                cur = Candidate(url: c.url, title: c.title.isEmpty ? cur.title : c.title, account: c.account.isEmpty ? cur.account : c.account,
                                own: cur.own || c.own, uses: cur.uses, last: c.last)
            }
            byURL[k] = cur
        }
        return order.compactMap { byURL[$0] }
    }

    /// Kaputte eigene Links: steht in der Signatur eine Adresse mit Tippfehler im Pfad, in früheren Mails aber
    /// oft die gleiche Seite mit richtigem Pfad, gilt die häufig benutzte. Ergebnis: falsche Adresse -> richtige.
    public static func fixes(own: [Candidate], used: [Candidate]) -> [String: String] {
        var out: [String: String] = [:]
        for o in own {
            let ob = bare(o.url)
            let ownUses = used.filter { bare($0.url) == ob }.map { $0.uses ?? 0 }.max() ?? 0
            let better = used.filter { !$0.own && ($0.uses ?? 0) >= 3 && ($0.uses ?? 0) > ownUses && bare($0.url) != ob && sameTarget(ob, bare($0.url)) }
                .max { ($0.uses ?? 0) < ($1.uses ?? 0) }
            if let better { out[o.url] = better.url.hasPrefix("http") ? better.url : "https://" + better.url }
        }
        return out
    }

    /// Wendet `fixes` auf HTML an (nur in href-Attributen).
    public static func apply(_ fixes: [String: String], toHTML html: String) -> String {
        var h = html
        for (wrong, right) in fixes { h = h.replacingOccurrences(of: "href=\"\(wrong)\"", with: "href=\"\(right)\"") }
        return h
    }

    /// Gleiche Seite, anderer Pfad: gleicher Host und der letzte Pfadteil (Profilname) stimmt.
    static func sameTarget(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: "/"), pb = b.split(separator: "/")
        guard let ha = pa.first, let hb = pb.first, ha == hb, let la = pa.last, let lb = pb.last, pa.count > 1, pb.count > 1 else { return false }
        return la == lb && la.count >= 4
    }

    /// Links aus einer HTML-Signatur (ohne mailto:/tel:), mit dem Linktext.
    public static func links(inHTML html: String, account: String, own: Bool = true, at: Date? = nil) -> [Candidate] {
        guard let re = try? NSRegularExpression(pattern: "<a\\s[^>]*href=\"(https?://[^\"]+)\"[^>]*>(.*?)</a>",
                                                options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let ns = html as NSString
        var out: [Candidate] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let url = unwrap(ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&"))
            guard isWebAddress(url) else { continue }
            let title = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if !out.contains(where: { bare($0.url) == bare(url) }) {
                out.append(Candidate(url: url, title: title, account: account, own: own, uses: own ? nil : 1, last: at))
            }
        }
        return out
    }
}
