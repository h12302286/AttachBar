import AppKit
import AttachBarCore

/// Sicherheitsnetz für angefangene Wörter: Das schnelle Sprachmodell ist bei Wortenden unzuverlässig
/// ("Entschuld" -> "igtung", "Vorles" -> nichts). Das macOS-Wörterbuch (dasselbe wie in Textfeldern) und Wörter
/// aus Kalender/Bildschirm liefern sofort und offline das richtige Ende.
@MainActor
enum WordCompleter {
    private static let checker = NSSpellChecker.shared

    /// Das angefangene Wort am Cursor (nur Buchstaben, mindestens 3), sonst nil.
    static func partialWord(_ text: String) -> String? {
        guard let last = text.last, last.isLetter else { return nil }
        let word = String(text.reversed().prefix(while: { $0.isLetter || $0 == "-" }).reversed())
        return word.count >= 3 ? word : nil
    }

    static func isWord(_ w: String, lexicon: Set<String>) -> Bool {
        if lexicon.contains(w.lowercased()) { return true }
        for lang in ["de", "en"] where known(w, lang) { return true }
        return false
    }

    /// Deutsche Zusammensetzung, die das Wörterbuch nicht kennt ("Barrierefreiheit").
    static func isCompound(_ w: String) -> Bool { w.count >= 8 && compound.isCompound(w) }

    private static var knownCache: [String: Bool] = [:]
    private static func known(_ w: String, _ lang: String) -> Bool {
        let key = lang + "|" + w
        if let k = knownCache[key] { return k }
        let r = checker.checkSpelling(of: w, startingAt: 0, language: lang, wrap: false,
                                      inSpellDocumentWithTag: 0, wordCount: nil)
        let ok = r.location == NSNotFound
        if knownCache.count > 20_000 { knownCache.removeAll() }
        knownCache[key] = ok
        return ok
    }

    /// Zerlegt unbekannte Zusammensetzungen in bekannte deutsche Wörter (Teile ab 3 Buchstaben).
    static let compound = Compound(
        isWord: { w in MainActor.assumeIsolated { known(w, "de") } },
        complete: { part in
            MainActor.assumeIsolated {
                let range = NSRange(location: 0, length: (part as NSString).length)
                return checker.completions(forPartialWordRange: range, in: part, language: "de", inSpellDocumentWithTag: 0) ?? []
            }
        })

    static func candidates(_ partial: String, lexicon: Set<String>) -> [String] {
        let lower = partial.lowercased()
        var out = lexicon.filter { $0.hasPrefix(lower) && $0.count > lower.count }.sorted { $0.count < $1.count }
        for lang in ["de", "en"] {
            let range = NSRange(location: 0, length: (partial as NSString).length)
            out += (checker.completions(forPartialWordRange: range, in: partial, language: lang, inSpellDocumentWithTag: 0) ?? [])
                .map { $0.lowercased() }
        }
        // Angefangene Zusammensetzung: vorne bekannte Wörter, hinten aus dem Wörterbuch ergänzt
        if out.isEmpty { out += compound.endings(partial).map { lower + $0 } }
        return out
    }

    /// Wörter aus Kalender, Bildschirm und Fundstellen (eigene Begriffe wie "Rechnungswesen", "Pipeline").
    static func lexicon(from texts: [String]) -> Set<String> {
        var out = Set<String>()
        for t in texts {
            for w in t.split(whereSeparator: { !$0.isLetter }) where w.count >= 4 { out.insert(w.lowercased()) }
        }
        return out
    }

    /// Prüft den Vorschlag des Modells für das angefangene Wort und korrigiert ihn nötigenfalls.
    static func fix(_ completion: String?, text: String, lexicon: Set<String>) -> String? {
        guard let partial = partialWord(text) else { return completion }
        let c = completion ?? ""
        let continuesWord = !(c.first?.isWhitespace ?? true) && (c.first?.isLetter ?? false)
        if continuesWord {
            let ending = String(c.prefix(while: { $0.isLetter || $0 == "-" }))
            let word = partial + ending
            if isWord(word, lexicon: lexicon) { return completion }
            // Tippfehler im Wortende: nächstgelegenes echtes Wort nehmen ("Entschuldigtung" -> "Entschuldigung")
            let best = candidates(partial, lexicon: lexicon)
                .map { ($0, distance($0, word.lowercased())) }.filter { $0.1 <= 2 }.min { $0.1 < $1.1 }
            if let best { return restore(best.0, partial: partial) + c.dropFirst(ending.count) }
            // Gültige Zusammensetzung: so lassen. Sonst das Ende aus Wörterbuch-Teilen, falls es eins gibt.
            if isCompound(word) { return completion }
            if let e = compound.endings(partial).first { return e + c.dropFirst(ending.count) }
            return completion
        }
        // Modell hat das Wort als fertig behandelt oder nichts geliefert, obwohl es kein Wort ist
        if isWord(partial, lexicon: lexicon) || isCompound(partial) { return completion }
        guard let first = candidates(partial, lexicon: lexicon).first else { return completion }
        return restore(first, partial: partial)
    }

    /// Endung in der Schreibweise des Wörterbuchs, Anfang wie getippt.
    private static func restore(_ candidate: String, partial: String) -> String {
        String(candidate.dropFirst(partial.count))
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
