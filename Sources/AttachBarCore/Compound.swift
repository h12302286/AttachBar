import Foundation

/// German compounds the dictionary does not list ("Barrierefreiheit", "Arbeitsvertragsentwurf"): split them into
/// known words (with linking letters like the "s" in "Arbeits-vertrag") and complete only the last part.
/// Pure logic; the dictionary is passed in (the app uses the macOS spell checker).
public struct Compound {
    /// Is this a known word? (any capitalization)
    public let isWord: (String) -> Bool
    /// Dictionary completions for a partial word, best first.
    public let complete: (String) -> [String]

    public init(isWord: @escaping (String) -> Bool, complete: @escaping (String) -> [String]) {
        self.isWord = isWord; self.complete = complete
    }

    static let linking = ["", "s", "es", "n", "en", "e", "er"]
    static let minPart = 3

    /// Short function words and prefixes are never parts of a compound ("Grundver-ich-tung" is not a word).
    static let notParts: Set<String> = [
        "ich", "du", "er", "sie", "es", "wir", "ihr", "der", "die", "das", "den", "dem", "des", "ein", "eine", "und",
        "oder", "aber", "mit", "von", "vor", "für", "aus", "bei", "nach", "zur", "zum", "auf", "ins", "ums", "wie",
        "was", "wer", "nur", "noch", "auch", "nie", "nun", "mal", "ver", "ent", "zer", "ung", "heit", "keit", "tung",
        "nicht", "sich", "man", "hat", "ist", "war", "bin", "bis", "dass", "denn", "weil", "als", "ohne", "gegen",
        "the", "and", "for", "you", "not", "but",
    ]

    private func known(_ part: String) -> Bool {
        guard part.count >= Self.minPart, !Self.notParts.contains(part) else { return false }
        return isWord(part) || isWord(part.prefix(1).uppercased() + part.dropFirst())
    }

    /// Can the whole word be split into known words? ("barrierefreiheit" -> barriere + freiheit)
    public func isCompound(_ word: String) -> Bool {
        let w = word.lowercased()
        guard w.count >= 2 * Self.minPart, w.count <= 48, w.allSatisfy({ $0.isLetter }) else { return false }
        return splits(Array(w), from: 0, depth: 0)
    }

    private func splits(_ w: [Character], from start: Int, depth: Int) -> Bool {
        if start == w.count { return depth >= 2 }
        guard depth < 5 else { return false }
        // Longest part first: fewer, more meaningful pieces
        for end in stride(from: w.count, through: start + Self.minPart, by: -1) {
            let part = String(w[start..<end])
            guard known(part) else { continue }
            if end == w.count { if depth >= 1 { return true } else { continue } }
            for link in Self.linking where end + link.count <= w.count && String(w[end..<(end + link.count)]) == link {
                if splits(w, from: end + link.count, depth: depth + 1) { return true }
            }
        }
        return false
    }

    /// Endings for a partial compound: the front is made of known words, the back is completed from the
    /// dictionary. "Barrierefreih" -> ["eit"]; "Arbeitsvertr" -> ["ag", …]. Best first.
    public func endings(_ partial: String, limit: Int = 3) -> [String] {
        let p = partial.lowercased()
        guard p.count >= Self.minPart + 3, p.allSatisfy({ $0.isLetter }) else { return [] }
        let chars = Array(p)
        var out: [String] = []
        // Longest known front first (the shortest tail is the most certain)
        // The completed tail needs at least 4 letters: "ver" alone could become anything
        for cut in stride(from: chars.count - 4, through: Self.minPart, by: -1) {
            let front = String(chars[..<cut])
            guard frontIsKnown(front) else { continue }
            let tail = String(chars[cut...])
            for t in [tail, tail.prefix(1).uppercased() + tail.dropFirst()] {
                for c in complete(t) {
                    let lower = c.lowercased()
                    guard lower.hasPrefix(tail), lower.count > tail.count, lower.allSatisfy({ $0.isLetter }) else { continue }
                    let ending = String(lower.dropFirst(tail.count))
                    if !out.contains(ending) { out.append(ending) }
                }
            }
            if !out.isEmpty { break }
        }
        return Array(out.prefix(limit))
    }

    /// Front of a compound: a known word, a known word plus linking letters, or itself a compound.
    private func frontIsKnown(_ front: String) -> Bool {
        if known(front) { return true }
        for link in Self.linking where !link.isEmpty && front.hasSuffix(link) {
            if known(String(front.dropLast(link.count))) { return true }
        }
        return isCompound(front)
    }
}
