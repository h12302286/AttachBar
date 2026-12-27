import Foundation

/// Was die Person beim Diktieren als Form meint, nicht als Wort: gesprochene Satzzeichen, Listen, Verbesserungen.
/// Alles ohne Modell, damit es sofort und immer gleich wirkt.
extension Dictation {
    // MARK: Satzzeichen

    private static let marks: [String: String] = [
        "punkt": ".", "komma": ",", "fragezeichen": "?", "ausrufezeichen": "!", "doppelpunkt": ":", "semikolon": ";", "strichpunkt": ";",
        "comma": ",", "colon": ":", "semicolon": ";",
    ]
    private static let pairs: [([String], String)] = [
        (["question", "mark"], "?"), (["exclamation", "mark"], "!"), (["exclamation", "point"], "!"), (["full", "stop"], "."),
    ]
    /// Davor ist es ein Wort: "der Punkt", "ein Komma", "auf den Punkt".
    private static let determiners: Set<String> = [
        "der", "den", "dem", "des", "das", "die", "ein", "eine", "einen", "einem", "eines", "kein", "keinen", "keine", "dieser", "diesen", "diesem", "dieses",
        "jeder", "jeden", "jedem", "mein", "meinen", "dein", "deinen", "sein", "ihr", "unser", "welcher", "welchen", "am", "zum", "beim", "im", "vom", "pro",
        "mit", "ohne", "für", "als", "noch", "zwei", "drei", "vier", "fünf", "viele", "paar", "the", "a", "an", "this", "that", "each", "every", "no",
    ]
    private static let numberWords: [String: Int] = ["eins": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9,
                                                     "one": 1, "two": 2, "three": 3, "four": 4, "five": 5]

    private static func core(_ t: String) -> String { t.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?…")).lowercased() }

    /// "Hallo Lena Komma danke Punkt" → "Hallo Lena, danke." Der Punkt als Wort ("ein guter Punkt") bleibt stehen.
    public static func spokenMarks(_ text: String) -> String {
        text.components(separatedBy: "\n").map(marksInLine).joined(separator: "\n")
    }

    private static func marksInLine(_ line: String) -> String {
        let t = line.split(separator: " ").map(String.init)
        var out: [String] = [], capital = false, i = 0
        func isNoun(_ i: Int, _ mark: String) -> Bool {
            guard i > 0 else { return true }
            let prev = core(t[i - 1]), next = i + 1 < t.count ? core(t[i + 1]) : ""
            if determiners.contains(prev), !t[i - 1].hasSuffix(",") { return true }
            // "ein guter Punkt", "der nächste Punkt"
            if t[i - 1].first?.isLowercase == true, prev.range(of: #"(e|er|en|es|em)$"#, options: .regularExpression) != nil,
               i > 1, determiners.contains(core(t[i - 2])) { return true }
            if mark == ".", ["guter", "wichtiger", "nächster", "letzter", "erster", "zweiter", "weiterer", "offener", "neuer", "springende"].contains(prev) { return true }
            // "Punkt 3", "3 Komma 5"
            if mark == "." || mark == ",", next.first?.isNumber == true || numberWords[next] != nil { return true }
            return mark == "." && ["ist", "war", "für", "wäre", "wo"].contains(next)
        }
        while i < t.count {
            var mark = marks[core(t[i])], used = 1
            if mark == nil, i + 1 < t.count, let p = pairs.first(where: { $0.0 == [core(t[i]), core(t[i + 1])] }) { mark = p.1; used = 2 }
            if let m = mark, !isNoun(i, m), let last = out.last {
                out[out.count - 1] = last.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?")) + m
                capital = ".?!".contains(m)
                i += used
                continue
            }
            out.append(capital ? capitalized(t[i]) : t[i])
            capital = false
            i += 1
        }
        var s = out.joined(separator: " ")
        func sub(_ p: String, _ r: String) { s = s.replacingOccurrences(of: p, with: r, options: [.regularExpression, .caseInsensitive]) }
        sub(#"\b(?:klammer auf|open bracket|open parenthesis)[,.]?\s*(.+?)[,.]?\s*\b(?:klammer zu|close bracket|close parenthesis)\b"#, "($1)")
        sub(#"\banführungszeichen (?:auf|unten)[,.]?\s*(.+?)[,.]?\s*\banführungszeichen (?:zu|oben)\b"#, "„$1“")
        sub(#"\b(?:open quote|quote)[,.]?\s*(.+?)[,.]?\s*\b(?:close quote|unquote|end quote)\b"#, "“$1”")
        return s
    }

    // MARK: Listen

    /// Macht aus "Stichpunkt …", "erstens … zweitens …" oder "Punkt eins … Punkt zwei …" eine Liste.
    public static func lists(_ text: String) -> String {
        text.components(separatedBy: "\n\n").map { p in numbered(p) ?? bullets(p) ?? p }.joined(separator: "\n\n")
    }

    private static func ranges(_ pattern: String, _ s: String) -> [(Range<String.Index>, String)] {
        guard let r = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return r.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            guard let whole = Range(m.range, in: s) else { return nil }
            return (whole, m.numberOfRanges > 1 ? Range(m.range(at: 1), in: s).map { String(s[$0]).lowercased() } ?? "" : "")
        }
    }

    private static func bullets(_ s: String) -> String? {
        let det = #"(?<!\b(?:ein|der|den|dem|kein|als|diesen|dieser|jeder|jeden|a|the)\s)"#
        var found = ranges(#"[,.;]?\s*(?:und\s+)?"# + det + #"(?:stichpunkt|aufzählungspunkt|spiegelstrich|bullet ?point)(?!\p{L})[,.:]?\s*"#, s).map(\.0)
        // "Nächster Punkt" gliedert nur, wenn es am Satzanfang steht und öfter vorkommt
        if found.isEmpty {
            found = ranges(#"(?:^|[.,;!?]\s+)(?:nächster punkt|neuer punkt|next point)[,.:]?\s+"#, s).map(\.0)
            guard found.count >= 2 else { return nil }
        }
        return found.isEmpty ? nil : render(s, found) { _ in "- " }
    }

    private static func numbered(_ s: String) -> String? {
        let ordinals = ["erstens": 1, "zweitens": 2, "drittens": 3, "viertens": 4, "fünftens": 5, "sechstens": 6, "siebtens": 7,
                        "firstly": 1, "secondly": 2, "thirdly": 3, "als erstes": 1, "als zweites": 2, "als drittes": 3, "als viertes": 4]
        let word = ranges(#"[,.;]?\s*(?:(?:und|and)\s+)?(?<!\p{L})("# + ordinals.keys.sorted { $0.count > $1.count }.joined(separator: "|") + #")(?!\p{L})[,.:]?\s*"#, s)
            .map { ($0.0, ordinals[$0.1] ?? 0) }
        let det = #"(?<!\b(?:der|den|dem|zu|bei|in|the|unter)\s)"#
        let point = ranges(#"(?:[,.;]\s*|^|\s+)(?:und\s+)?"# + det + #"(?:punkt|nummer|number|point)\s+(\d|"# + numberWords.keys.sorted().joined(separator: "|") + #")(?!\p{L}|\d|[.,]\d)[,.:]?\s*"#, s)
            .map { ($0.0, Int($0.1) ?? numberWords[$0.1] ?? 0) }
        for marks in [word, point] where marks.count >= 2 && marks.map(\.1) == Array(1...marks.count) {
            return render(s, marks.map(\.0)) { "\($0 + 1). " }
        }
        return nil
    }

    private static func render(_ s: String, _ marks: [Range<String.Index>], _ bullet: (Int) -> String) -> String? {
        let trim = CharacterSet(charactersIn: " ,;:\n")
        var intro = s[..<marks[0].lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.\n"))
        var items = marks.indices.map { i in
            s[marks[i].upperBound..<(i + 1 < marks.count ? marks[i + 1].lowerBound : s.endIndex)].trimmingCharacters(in: trim)
        }
        guard items.allSatisfy({ !$0.isEmpty }) else { return nil }
        // Danach geht der Text normal weiter: hatten alle Punkte davor nur einen Satz, endet auch der letzte nach einem
        var rest = ""
        func inner(_ t: String) -> Range<String.Index>? { t.range(of: #"[.!?]\s+(?=\p{Lu})"#, options: .regularExpression) }
        if items.count > 1, items.dropLast().allSatisfy({ inner($0) == nil }), let last = items.last, let cut = inner(last) {
            rest = String(last[cut.upperBound...])
            items[items.count - 1] = String(last[..<cut.lowerBound])
        }
        items = items.map { t in inner(t) == nil && t.hasSuffix(".") ? String(t.dropLast()) : t }.map(capitalized)
        if !intro.isEmpty { intro += intro.hasSuffix("?") || intro.hasSuffix("!") ? "\n" : ":\n" }
        return intro + items.enumerated().map { bullet($0.offset) + $0.element }.joined(separator: "\n") + (rest.isEmpty ? "" : "\n\n" + rest)
    }

    // MARK: Verbesserungen

    /// "am Montag, nein warte, am Dienstag" → "am Dienstag". Nur wenn dasselbe kleine Wort vor beiden Fassungen steht.
    public static func corrected(_ text: String) -> String {
        let lead: Set<String> = ["am", "um", "im", "in", "an", "auf", "bis", "ab", "nach", "bei", "mit", "von", "zu", "zum", "zur", "für", "der", "die", "das",
                                 "den", "dem", "ein", "eine", "einen", "on", "at", "to", "by", "with", "from", "the"]
        let cue = #"[,.?!]?\s*\b(?:(?:äh\s+)?nein,?\s+(?:warte|moment|quatsch|stopp|doch)|quatsch|korrektur|ich meine|besser gesagt|ach nein|no,?\s+wait|scratch that|i mean|(?<=,\s)nein|(?<=,\s)no)\b[,.!]?\s*"#
        var s = text
        for _ in 0..<4 {
            guard let hit = ranges(cue, s).first(where: { hit in
                let before = s[..<hit.0.lowerBound].split(separator: " "), after = s[hit.0.upperBound...].split(separator: " ")
                guard after.count >= 2, lead.contains(core(String(after[0]))) else { return false }
                return before.suffix(5).dropLast().contains { core(String($0)) == core(String(after[0])) }
            })?.0 else { break }
            var before = s[..<hit.lowerBound].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            let after = s[hit.upperBound...].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard let at = before.indices.dropLast().last(where: { $0 >= before.count - 5 && core(before[$0]) == core(after[0]) }),
                  core(before[at + 1]) != core(after[1]) else { break }
            let isLast = at + 1 == before.count - 1
            before[at + 1] = isLast ? after[1] : after[1].trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
            s = (before + after.dropFirst(2)).joined(separator: " ")
            if !isLast, after.count == 2, let end = after[1].last, ".!?".contains(end), !s.hasSuffix(String(end)) { s.append(end) }
        }
        return s
    }

    // MARK: Zwei Mitschriften verbinden

    /// Sicherheit je Wort (durch Leerzeichen getrennt) aus den Stücken des Erkenners.
    static func confidences(_ text: String, _ heard: [HeardWord]) -> [Double] {
        var out: [Double] = [], current: Double?
        for w in heard {
            for ch in w.text {
                if ch.isWhitespace { if let c = current { out.append(c); current = nil } } else { current = min(current ?? 1, w.confidence) }
            }
        }
        if let c = current { out.append(c) }
        let n = text.split(whereSeparator: \.isWhitespace).count
        return out.count == n ? out : Array(repeating: 1, count: n)
    }

    /// Verbindet beide Mitschriften: die erste schreibt sauberer, die zweite kennt den Wortschatz. Wo die erste unsicher
    /// ist und die zweite einen Begriff aus dem Wortschatz gehört hat, gilt die zweite. `unsure`: was fraglich bleibt.
    public static func mend(_ text: String, heard: [HeardWord], other: String?, hints: [String]) -> (text: String, unsure: [String]) {
        let a = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let conf = confidences(text, heard)
        func norm(_ s: String) -> String { KeywordIntentClassifier.normalize(s).filter { $0.isLetter || $0.isNumber } }
        let terms = hints.map { (norm($0), $0) }.filter { $0.0.count >= 3 }
        var out: [String] = [], unsure: [String] = [], i = 0
        func punct(_ s: String) -> String { String(s.reversed().prefix { ".,;:!?".contains($0) }.reversed()) }
        for (mine, theirs) in differences(a, (other ?? text).split(whereSeparator: \.isWhitespace).map(String.init), by: norm) {
            guard !mine.isEmpty else { continue }
            let c = Array(conf[i..<(i + mine.count)]), low = c.min() ?? 1
            i += mine.count
            let m = norm(mine.joined()), t = norm(theirs.joined())
            // Gleiches Wort: Schreibweise aus dem Wortschatz ("Follow-Up", "Pitchdeck")
            if m == t { out += mine; if low < 0.4, mine[0].count > 3, !terms.contains(where: { $0.0 == m }) { unsure += mine }; continue }
            if low < 0.8, let term = terms.first(where: { $0.0.count >= 4 && t.contains($0.0) && !m.contains($0.0) }), theirs.count <= mine.count + 2, mine.count <= theirs.count + 2 {
                // Nur der Begriff und seine Nachbarn aus der zweiten Fassung, Satzzeichen aus der ersten
                if t == term.0 { out.append(term.1 + punct(mine.last ?? "")) } else { out += theirs }
                continue
            }
            // "ähm" als kurzes Wort verhört, das nur einer gehört hat ("Rim,")
            if theirs.isEmpty, mine.count == 1, low < 0.6, mine[0].hasSuffix(","), mine[0].count <= 5, other != nil { continue }
            for (k, w) in mine.enumerated() {
                let n = norm(w)
                if c[k] < 0.8, n.count >= 6, let term = terms.first(where: { term, _ in
                    term != n && term.count >= 8 && ((term.hasSuffix(n) && n.count * 10 >= term.count * 6) || (c[k] < 0.5 && distance(n, term) <= term.count / 3))
                }) {
                    out.append(term.1 + punct(w))
                } else {
                    out.append(w)
                    if c[k] < 0.7, n.count > 1 { unsure.append(w.trimmingCharacters(in: .punctuationCharacters)) }
                }
            }
        }
        return (out.joined(separator: " "), unsure)
    }

    /// Hat die zweite Mitschrift mehr Listenpunkte sauber getrennt gehört ("Stichpunktstichpunkt" in der ersten)?
    static func moreBullets(_ first: String, _ second: String) -> Bool {
        func n(_ s: String) -> Int { ranges(#"(?<!\p{L})(?:stichpunkt|aufzählungspunkt|spiegelstrich)(?!\p{L})"#, s).count }
        return n(second) > n(first) && n(second) >= 2
    }

    /// Alle Schritte ohne Modell, vom Gehörten bis zum lesbaren Text.
    public static func shaped(_ text: String, language: String) -> String {
        lists(corrected(spokenMarks(tidy(text, language: language))))
    }

    /// Hat die zweite Mitschrift gesprochene Satzzeichen sauberer umgesetzt? Dann ist sie die bessere Grundlage.
    public static func prefersSecond(_ first: String, _ a: Double, _ b: Double) -> Bool {
        b >= 0.85 && b >= a && first.range(of: #"(?i)(komma|fragezeichen|ausrufezeichen|doppelpunkt|neuer absatz|neue zeile)"#, options: .regularExpression) != nil
    }
}
