import Foundation

/// Mails als HTML: Text des Entwurfs plus die echte Signatur der Person (aus ihren gesendeten Mails übernommen,
/// mit Links und Farben), bei Antworten das zitierte Original darunter.
public enum MailHTML {
    static let contactMarkers = ["mailto:", "tel:", "linkedin"]

    /// Signaturblock aus dem HTML einer gesendeten Mail: vom `<div>` mit dem Namen bis zum `</div>` nach der letzten
    /// Kontaktangabe (Telefon, Mail, LinkedIn). Nil, wenn es keinen solchen Block gibt.
    public static func signature(fromHTML html: String, name: String) -> String? {
        guard !name.isEmpty else { return nil }
        var from = html.startIndex
        while let r = html.range(of: name, range: from..<html.endIndex) {
            from = r.upperBound
            let windowEnd = html.index(r.lowerBound, offsetBy: 4000, limitedBy: html.endIndex) ?? html.endIndex
            let window = html[r.lowerBound..<windowEnd].lowercased()
            guard contactMarkers.contains(where: { window.contains($0) }),
                  let start = html.range(of: "<div", options: .backwards, range: html.startIndex..<r.lowerBound)?.lowerBound
            else { continue }
            // Letzte Kontaktangabe im Fenster, dann das schließende </div>
            var last = r.lowerBound
            let lower = html[r.lowerBound..<windowEnd].lowercased()
            for m in contactMarkers {
                if let x = lower.range(of: m, options: .backwards) {
                    let off = lower.distance(from: lower.startIndex, to: x.lowerBound)
                    let idx = html.index(r.lowerBound, offsetBy: off)
                    if idx > last { last = idx }
                }
            }
            guard let close = html.range(of: "</div>", range: last..<html.endIndex) else { continue }
            var block = String(html[start..<close.upperBound])
            // Steht ein Gruß im selben Block vor dem Namen ("Viele Grüße<br>Anna Berger"), gehört er nicht zur Signatur
            if let tagEnd = block.firstIndex(of: ">"), let n = block.range(of: name) {
                let before = block[block.index(after: tagEnd)..<n.lowerBound]
                let plain = before.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !plain.isEmpty, plain.count < 80, !before.contains("<div") {
                    let open = before.replacingOccurrences(of: "(?s)^.*?(<span[^>]*>)?$", with: "$1", options: .regularExpression)
                    block.replaceSubrange(block.index(after: tagEnd)..<n.lowerBound, with: open)
                }
            }
            // Keine ganzen Mails: ein Signaturblock ist kurz
            guard block.count < 6000, !block.lowercased().contains("<blockquote") else { continue }
            return clean(block)
        }
        return nil
    }

    /// Die echte Signatur aus mehreren Kandidaten (neueste zuerst): die häufigste (nach sichtbarem Text),
    /// bei Gleichstand die mit LinkedIn, dann die neueste.
    public static func pickSignature(_ list: [String]) -> String? {
        // Sichtbarer Text plus Link-Ziele: gleicher Text mit einmal falsch eingetragenem Link zählt als andere Variante
        func key(_ h: String) -> String {
            let text = h.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces).lowercased()
            return text + " | " + LinkSuggest.links(inHTML: h, account: "").map { LinkSuggest.bare($0.url) }.joined(separator: " ")
        }
        var count: [String: Int] = [:]
        for h in list { count[key(h), default: 0] += 1 }
        return list.enumerated().max { a, b in
            func score(_ e: (offset: Int, element: String)) -> Double {
                Double(count[key(e.element)] ?? 0) * 10 + (e.element.lowercased().contains("linkedin") ? 5 : 0) - Double(e.offset) * 0.1
            }
            return score(a) < score(b)
        }?.element
    }

    /// Entfernt Outlook-Ballast und feste Schwarz-/Weißtöne (damit die Signatur auch im Dunkelmodus lesbar ist).
    public static func clean(_ html: String) -> String {
        var s = html
        for p in [" data-[a-zA-Z-]+=\"[^\"]*\"", " title=\"[^\"]*\"", " id=\"[^\"]*\"",
                  "background-color: ?rgb\\(255, ?255, ?255\\);?", "color: ?rgb\\(0, ?0, ?0\\);?",
                  "background-color: ?(#fff|#ffffff|white);?", "<o:p>\\s*</o:p>"] {
            s = s.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "href=\"mailto: ", with: "href=\"mailto:")
        return s
    }

    /// Nimmt eine vom Modell getippte Signatur am Ende weg (Name, Titel, Telefon, LinkedIn …), der Gruß bleibt.
    /// Nur aufrufen, wenn die echte Signatur angehängt wird.
    public static func stripTypedSignature(_ text: String, name: String) -> String {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = name.split(separator: " ").first.map(String.init) ?? name
        let full = name.lowercased(), firstLower = first.lowercased()
        func isSignatureLine(_ l: String) -> Bool {
            let x = l.lowercased()
            if x.isEmpty { return true }
            if x == firstLower || x == full || x.hasPrefix(full) || x.hasPrefix(firstLower + " /") || x.hasPrefix(firstLower + ",") { return true }
            return ["tel.:", "tel:", "phone:", "mobil", "email:", "e-mail:", "linkedin", "www."].contains { x.contains($0) }
        }
        // Von hinten: solange Zeilen wie eine Signatur aussehen (höchstens 5), abschneiden
        var cut = lines.count
        var i = lines.count - 1
        while i >= 0, lines.count - i <= 5, isSignatureLine(lines[i]) {
            if !lines[i].isEmpty { cut = i }
            i -= 1
        }
        if cut < lines.count, cut > 0 { lines = Array(lines[..<cut]) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Eine Zeile Text als HTML, Links klickbar.
    static func line(_ l: String) -> String {
        let e = escape(l)
        return e.replacingOccurrences(of: "(https?://[^\\s<]+[^\\s<.,;:!?)])", with: "<a href=\"$1\">$1</a>", options: .regularExpression)
    }

    static func paragraphs(_ text: String) -> String {
        text.components(separatedBy: "\n").map { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? "<div><br></div>" : "<div>\(line(t))</div>"
        }.joined(separator: "\n")
    }

    /// Die Mail, auf die geantwortet wird.
    public struct Quoted: Sendable {
        public var fromName: String
        public var fromAddress: String
        public var date: Date
        public var to: [String]
        public var subject: String
        public var text: String
        public init(fromName: String, fromAddress: String, date: Date, to: [String], subject: String, text: String) {
            self.fromName = fromName; self.fromAddress = fromAddress; self.date = date; self.to = to
            self.subject = subject; self.text = text
        }
    }

    /// Kopf wie bei Outlook (Linie, dann Von/Datum/An/Betreff), grau, in der Sprache der Antwort.
    public static func quoteHeader(_ q: Quoted, language: String, timeZone: TimeZone = .current) -> String {
        let en = language == "en"
        let df = DateFormatter()
        df.timeZone = timeZone
        df.locale = Locale(identifier: en ? "en_GB" : "de_DE")
        df.dateFormat = en ? "EEEE, d MMMM yyyy 'at' HH:mm" : "EEEE, d. MMMM yyyy 'um' HH:mm"
        let labels = en ? ["From", "Date", "To", "Subject"] : ["Von", "Datum", "An", "Betreff"]
        let from = q.fromAddress.isEmpty || q.fromAddress == q.fromName ? escape(q.fromName)
            : "\(escape(q.fromName)) &lt;\(escape(q.fromAddress))&gt;"
        var rows = ["<b>\(labels[0]):</b> \(from)", "<b>\(labels[1]):</b> \(escape(df.string(from: q.date)))"]
        if !q.to.isEmpty { rows.append("<b>\(labels[2]):</b> \(escape(q.to.joined(separator: "; ")))") }
        if !q.subject.isEmpty { rows.append("<b>\(labels[3]):</b> \(escape(q.subject))") }
        return "<div style=\"border-top: 1px solid rgb(200, 200, 200); padding-top: 6px; color: rgb(128, 128, 128);\">"
            + rows.joined(separator: "<br>\n") + "</div>"
    }

    /// Ganze Mail: Text, Signatur, bei Antworten das zitierte Original unter einer Linie wie bei Outlook.
    public static func body(_ text: String, signature: String?, quoted: Quoted? = nil, language: String = "de") -> String {
        let font = "font-family: Aptos, Calibri, Helvetica, Arial, sans-serif; font-size: 12pt;"
        var out = "<div style=\"\(font)\">\n" + paragraphs(text) + "\n"
        if let signature, !signature.isEmpty { out += signature + "\n" }
        out += "</div>"
        if let q = quoted, !q.text.isEmpty {
            out += "\n<div style=\"\(font)\"><div><br></div>" + quoteHeader(q, language: language)
                + "<div style=\"margin-top: 10px; color: rgb(110, 110, 110);\">" + paragraphs(q.text) + "</div></div>"
        }
        return out
    }
}

extension MIMEText {
    /// HTML-Teil einer gespeicherten Mail (.emlx), unverändert (für die Signatur).
    public static func html(fromEMLX data: Data) -> String? {
        var d = data[...]
        if let nl = data.firstIndex(of: 0x0A),
           let len = Int(String(decoding: data[..<nl], as: UTF8.self).trimmingCharacters(in: .whitespaces)) {
            let start = data.index(after: nl)
            d = data[start..<min(data.endIndex, start + len)]
        }
        let raw = String(decoding: d, as: UTF8.self)
        guard let split = raw.range(of: "\r\n\r\n") ?? raw.range(of: "\n\n") else { return nil }
        return htmlPart(headers: unfold(String(raw[..<split.lowerBound])), body: String(raw[split.upperBound...]))
    }

    static func htmlPart(headers: [String: String], body: String) -> String? {
        let type = (headers["content-type"] ?? "text/plain").lowercased()
        if type.hasPrefix("multipart/"), let boundary = param(headers["content-type"] ?? "", "boundary") {
            for p in body.components(separatedBy: "--" + boundary).dropFirst() where !p.hasPrefix("--") {
                let p = p.hasPrefix("\r\n") ? String(p.dropFirst(2)) : p.hasPrefix("\n") ? String(p.dropFirst()) : p
                guard let split = p.range(of: "\r\n\r\n") ?? p.range(of: "\n\n") else { continue }
                if let h = htmlPart(headers: unfold(String(p[..<split.lowerBound])), body: String(p[split.upperBound...])) { return h }
            }
            return nil
        }
        guard type.hasPrefix("text/html") else { return nil }
        let enc = (headers["content-transfer-encoding"] ?? "").lowercased()
        let charset = (param(headers["content-type"] ?? "", "charset") ?? "utf-8").lowercased()
        let bytes: Data = enc == "base64" ? (Data(base64Encoded: body.filter { !$0.isWhitespace }) ?? Data())
            : enc == "quoted-printable" ? quotedPrintable(body) : Data(body.utf8)
        let encoding: String.Encoding = charset.contains("8859") || charset.contains("1252") ? .windowsCP1252 : .utf8
        return (String(data: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)).replacingOccurrences(of: "\r\n", with: "\n")
    }
}
