import Foundation

/// ⌥R: selected text, better worded and spell-checked. One main version plus a few variants.
public struct RewriteResult: Equatable, Sendable {
    public struct Variant: Equatable, Sendable {
        public var label: String
        public var text: String
        public init(label: String, text: String) { self.label = label; self.text = text }
    }

    public var language: String
    /// Better worded, correct spelling and grammar. What ⇥ / ↩ inserts.
    public var improved: String
    /// Only spelling, grammar and punctuation fixed, wording untouched.
    public var corrected: String
    /// Up to two extra variants (shorter, other tone), each with a short label.
    public var variants: [Variant]
    /// Short notes on what was fixed (at most 4).
    public var notes: [String]

    public init(language: String, improved: String, corrected: String, variants: [Variant] = [], notes: [String] = []) {
        self.language = language; self.improved = improved; self.corrected = corrected
        self.variants = variants; self.notes = notes
    }

    /// The choices behind ⌥1 to ⌥3: the corrected original first, then the variants.
    public var choices: [Variant] {
        var out: [Variant] = []
        if !corrected.isEmpty, corrected != improved { out.append(Variant(label: "Only corrected", text: corrected)) }
        out += variants
        return Array(out.prefix(3))
    }
}

public enum RewritePrompt {
    /// Above this length only the improved and the corrected version are asked for (faster, fewer tokens).
    public static let variantLimit = 900
    public static let maxLength = 12_000

    public static func system(wantsVariants: Bool) -> String {
        """
        You are an excellent editor. Someone selected text they wrote and pressed a key to have it polished.

        1. Keep the language of the text (German stays German, English stays English, mixed stays mixed). Never \
        translate.
        2. "improved": the same message, better worded: clear, natural, fluent, correct spelling, grammar and \
        punctuation. Keep the meaning, every fact, name, number, date, link, the person's voice and register (du \
        stays du, Sie stays Sie, casual stays casual, formal stays formal), roughly the length, and the structure: \
        line breaks, paragraphs, lists, greeting and sign-off stay where they are. Do not add new content, \
        promises, times or facts. Times, dates, amounts and numbers stay exactly as written ("um 3" stays "um 3", \
        never "um 15 Uhr"). Do not add a greeting or sign-off that is not there. If the text is already good, \
        change little.
        3. "corrected": the original with only spelling, grammar, capitalization and punctuation fixed. Same words, \
        same order, same line breaks.
        4. \(wantsVariants ? "\"variants\": exactly 2 more versions, each with a label of 1 to 3 words in the text's language: a clearly shorter one, and one in a different tone that fits the situation (friendlier, more formal, more direct or more casual)." : "\"variants\": empty.")
        5. "notes": up to 3 very short notes (max 8 words each, in the text's language) on the most important \
        fixes, e.g. a misspelled word. Empty if there was nothing to fix.
        6. "language": ISO code of the text, e.g. "de".
        No em dashes, no quotation marks around the whole text, no explanations outside the JSON.
        Reply only with JSON: {"language":"de","improved":"…","corrected":"…","variants":[{"label":"…","text":"…"}],"notes":[]}
        """
    }

    public static func user(text: String, app: String) -> String {
        var lines = ["Text: <<<\(String(text.prefix(maxLength)))>>>"]
        if !app.isEmpty { lines.append("App: \(app)") }
        return lines.joined(separator: "\n")
    }

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "language": ["type": "string"], "improved": ["type": "string"], "corrected": ["type": "string"],
            "variants": ["type": "array", "items": [
                "type": "object",
                "properties": ["label": ["type": "string"], "text": ["type": "string"]],
                "required": ["label", "text"], "additionalProperties": false,
            ]],
            "notes": ["type": "array", "items": ["type": "string"]],
        ],
        "required": ["language", "improved", "corrected", "variants", "notes"],
        "additionalProperties": false,
    ]

    /// For the small on-device model: one plain text per request (faster than JSON, and the first one shows early).
    public static func smallCorrect(_ lang: String) -> String {
        """
        Correct the spelling, grammar, capitals and punctuation of the \(SmallPrompt.language(lang)) text. Keep every word that is \
        already right, the tone, names, numbers, links and line breaks. Do not answer the text, do not translate it. \
        Reply only with the corrected text.
        """
    }

    public static func smallImprove(_ lang: String) -> String {
        """
        Rewrite the \(SmallPrompt.language(lang)) text so it reads a little clearer and more fluent. Same language, same message, \
        same tone (du stays du, Sie stays Sie), about the same length, every name, number, date and link unchanged. Add nothing. \
        Do not answer the text. Reply only with the new text.
        """
    }

    /// Plain answer of the small model. Answers that ran away or lost half of the text are dropped.
    public static func small(_ raw: String, original: String, language: String) -> RewriteResult? {
        let t = clean(raw, like: original)
        guard !t.isEmpty, t.count <= original.count * 2 + 40, t.count * 2 + 10 >= original.count else { return nil }
        guard original.count < 30 || TranslatePrompt.source(of: t, context: "") == TranslatePrompt.source(of: original, context: "") else { return nil }
        // Aus du wurde Sie oder umgekehrt
        let was = ToneSignals.address(original), now = ToneSignals.address(t)
        guard was == .none || now == .none || was == now || original.contains(" sie ") else { return nil }
        return RewriteResult(language: language, improved: t, corrected: t, variants: [], notes: [])
    }

    /// Output budget: every version is about as long as the input.
    public static func maxTokens(for text: String) -> Int {
        let versions = text.count <= variantLimit ? 4 : 2
        return min(16_000, text.count * versions / 2 + 400)
    }

    public static func parse(_ raw: String, original: String) -> RewriteResult? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let improved = clean(o["improved"] as? String ?? "", like: original)
        guard !improved.isEmpty else { return nil }
        var corrected = clean(o["corrected"] as? String ?? "", like: original)
        if corrected.isEmpty { corrected = improved }
        var seen: Set<String> = [improved, corrected]
        let variants = ((o["variants"] as? [[String: Any]]) ?? []).compactMap { v -> RewriteResult.Variant? in
            let t = clean(v["text"] as? String ?? "", like: original)
            let l = (v["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, seen.insert(t).inserted else { return nil }
            return RewriteResult.Variant(label: l.isEmpty ? "Variant" : String(l.prefix(24)), text: t)
        }
        let notes = ((o["notes"] as? [String]) ?? []).map { noDashes($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.prefix(3).map { $0 }
        return RewriteResult(language: (o["language"] as? String ?? "").lowercased(), improved: improved,
                             corrected: corrected, variants: Array(variants.prefix(2)), notes: notes)
    }

    /// Removes em dashes and quotes the model wrapped around the whole text (only if the original had none).
    static func clean(_ s: String, like original: String) -> String {
        var t = noDashes(s).trimmingCharacters(in: .whitespacesAndNewlines)
        let quotes: [(Character, Character)] = [("\"", "\""), ("„", "“"), ("“", "”"), ("'", "'")]
        let o = original.trimmingCharacters(in: .whitespacesAndNewlines)
        for (a, b) in quotes where t.count > 2 && t.first == a && t.last == b && !(o.first == a && o.last == b) {
            t = String(t.dropFirst().dropLast())
        }
        return t
    }

    static func noDashes(_ s: String) -> String {
        s.replacingOccurrences(of: " — ", with: ", ").replacingOccurrences(of: "—", with: ", ")
    }
}

/// Word-level difference between two texts, for highlighting what changed.
public enum TextDiff {
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var changed: Bool
        public init(_ text: String, changed: Bool) { self.text = text; self.changed = changed }
    }

    /// Splits into words with their trailing whitespace, so joining the tokens gives the text back exactly.
    public static func tokens(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        var inSpace = false
        for ch in s {
            let space = ch.isWhitespace
            if inSpace && !space { out.append(cur); cur = "" }
            cur.append(ch)
            inSpace = space
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// The new text split into unchanged and changed runs (changed = not in the old text at that place).
    /// Comparison ignores the whitespace after a word. Falls back to "all changed" for very long texts.
    public static func segments(old: String, new: String) -> [Segment] {
        let a = tokens(old), b = tokens(new)
        let key: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard a.count * b.count <= 4_000_000, !a.isEmpty else { return b.isEmpty ? [] : [Segment(new, changed: true)] }
        let ka = a.map(key), kb = b.map(key)
        // Longest common subsequence, then walk to mark which tokens of the new text are kept
        var lcs = Array(repeating: Array(repeating: 0, count: kb.count + 1), count: ka.count + 1)
        for i in stride(from: ka.count - 1, through: 0, by: -1) {
            for j in stride(from: kb.count - 1, through: 0, by: -1) {
                lcs[i][j] = ka[i] == kb[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var kept = Array(repeating: false, count: kb.count)
        var i = 0, j = 0
        while i < ka.count && j < kb.count {
            if ka[i] == kb[j] { kept[j] = true; i += 1; j += 1 }
            else if lcs[i + 1][j] >= lcs[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        var out: [Segment] = []
        func add(_ text: String, _ changed: Bool) {
            guard !text.isEmpty else { return }
            if let last = out.last, last.changed == changed { out[out.count - 1].text += text } else { out.append(Segment(text, changed: changed)) }
        }
        for (n, t) in b.enumerated() {
            guard !kept[n] else { add(t, false); continue }
            // The space after a changed word is only highlighted when the next word changed too
            let nextChanged = n + 1 < b.count && !kept[n + 1]
            if !nextChanged, let ws = t.firstIndex(where: { $0.isWhitespace }) {
                add(String(t[..<ws]), true)
                add(String(t[ws...]), false)
            } else {
                add(t, true)
            }
        }
        return out
    }

    /// Number of changed words (for the little "n changes" badge).
    public static func changedWords(old: String, new: String) -> Int {
        segments(old: old, new: new).filter(\.changed).reduce(0) { $0 + tokens($1.text).count }
    }
}
