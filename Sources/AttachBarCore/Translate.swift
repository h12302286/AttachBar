import Foundation

/// Quick translation of selected text (⌥T): best translation in context, alternatives, synonyms, short meaning.
public struct TranslationResult: Equatable, Sendable {
    public var source: String
    public var target: String
    public var translation: String
    public var alternatives: [String]
    public var synonyms: [String]
    public var meaning: String
    public var example: String

    public init(source: String, target: String, translation: String, alternatives: [String] = [],
                synonyms: [String] = [], meaning: String = "", example: String = "") {
        self.source = source; self.target = target; self.translation = translation
        self.alternatives = alternatives; self.synonyms = synonyms; self.meaning = meaning; self.example = example
    }

    /// A word or short phrase (dictionary view) rather than a sentence (plain translation).
    public var isLookup: Bool { !alternatives.isEmpty || !synonyms.isEmpty || !meaning.isEmpty }
}

public enum TranslatePrompt {
    public static let names = ["de": "German", "en": "English", "fr": "French", "es": "Spanish", "it": "Italian",
                               "nl": "Dutch", "pt": "Portuguese", "pl": "Polish", "tr": "Turkish", "sv": "Swedish"]

    /// The language to translate into, and the one to use when the selection is already in it.
    /// `setting`: "auto" or a code. Auto takes the first preferred language that is not English (most people look
    /// up English words), otherwise English, with English or German as the fallback.
    public static func languages(setting: String, preferred: [String]) -> (native: String, fallback: String) {
        let codes = preferred.compactMap { $0.split(separator: "-").first.map { String($0).lowercased() } }
        let native: String
        if setting != "auto", !setting.isEmpty { native = setting }
        else { native = codes.first { $0 != "en" } ?? codes.first ?? "en" }
        let fallback = native == "en" ? (codes.first { $0 != "en" } ?? "de") : "en"
        return (native, fallback)
    }

    /// Up to four words count as a lookup (dictionary view); more is translated as text.
    public static func isShort(_ text: String) -> Bool {
        text.split(whereSeparator: { $0.isWhitespace }).count <= 4 && text.count <= 60
    }

    public static func system(native: String, fallback: String) -> String {
        let n = names[native] ?? native, f = names[fallback] ?? fallback
        return """
        You are a pocket dictionary and translator. Someone selected text on screen and pressed a key. Show the best \
        translation at once.

        1. Translate into \(n). If the selection is already in \(n), translate into \(f).
        2. A word or short phrase (up to four words): "translation" is the best translation for this context (read the \
        sentence around it). Keep the form: plural stays plural, tense stays tense. German nouns with article and \
        capitalized ("die Unumkehrbarkeit"). "alternatives": up to 3 other good translations with a different nuance, \
        most common first, never repeating "translation". "synonyms": up to 5 synonyms in the SOURCE language. \
        "meaning": what it means here, in the target language, at most 12 words. "example": one short natural \
        sentence in the source language that uses it (not the sentence from the screen).
        3. Longer text: "translation" is a complete, natural translation that keeps line breaks, names, numbers and \
        links. "alternatives", "synonyms", "meaning", "example" stay empty.
        4. Translate the meaning, not the words. Work out first what the sentence says in its field (business, law, \
        science, chat). Idioms and false friends by meaning: "rank highest on risk" is "beim Risiko am höchsten \
        eingestuft", not "am besten abschneiden"; "eventually" is "schließlich", not "eventuell". In a contrast \
        ("X, not Y") pick the sense that makes the contrast work. Synonyms must fit this sense, not other senses.
        5. Natural, current language, not word for word. No quotation marks around words, no em dashes.
        Reply only with JSON: {"source":"en","target":"\(native)","translation":"…","alternatives":[],"synonyms":[],\
        "meaning":"…","example":"…"}
        """
    }

    public static func user(text: String, context: String, app: String) -> String {
        var lines = ["Selected: <<<\(String(text.prefix(4000)))>>>"]
        let c = context.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty, c != text { lines.append("Sentence around it: <<<\(String(c.prefix(600)))>>>") }
        if !app.isEmpty { lines.append("App: \(app)") }
        return lines.joined(separator: "\n")
    }

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "source": ["type": "string"], "target": ["type": "string"], "translation": ["type": "string"],
            "alternatives": ["type": "array", "items": ["type": "string"]],
            "synonyms": ["type": "array", "items": ["type": "string"]],
            "meaning": ["type": "string"], "example": ["type": "string"],
        ],
        "required": ["source", "target", "translation", "alternatives", "synonyms", "meaning", "example"],
        "additionalProperties": false,
    ]

    public static func parse(_ raw: String, selection: String) -> TranslationResult? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let main = (o["translation"] as? String).map(clean), !main.isEmpty else { return nil }
        func list(_ key: String, _ max: Int) -> [String] {
            var seen: Set<String> = [main.lowercased(), selection.lowercased()]
            return ((o[key] as? [String]) ?? []).map(clean).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
                .prefix(max).map { $0 }
        }
        let short = isShort(selection)
        return TranslationResult(source: (o["source"] as? String ?? "").lowercased(), target: (o["target"] as? String ?? "").lowercased(),
                           translation: main,
                           alternatives: short ? list("alternatives", 3) : [],
                           synonyms: short ? list("synonyms", 5) : [],
                           meaning: short ? clean(o["meaning"] as? String ?? "") : "",
                           example: short ? clean(o["example"] as? String ?? "") : "")
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: " — ", with: ", ").replacingOccurrences(of: "—", with: ", ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"„“”'").union(.whitespacesAndNewlines))
    }

    /// The sentence around the selection (for context), at most ~300 characters.
    public static func sentence(around range: NSRange, in text: String) -> String {
        let ns = text as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return "" }
        let enders = CharacterSet(charactersIn: ".!?\n")
        var start = range.location, end = NSMaxRange(range)
        while start > 0, range.location - start < 200,
              let u = UnicodeScalar(ns.character(at: start - 1)), !enders.contains(u) { start -= 1 }
        while end < ns.length, end - NSMaxRange(range) < 200,
              let u = UnicodeScalar(ns.character(at: end)), !enders.contains(u) { end += 1 }
        if end < ns.length { end += 1 }
        return ns.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
