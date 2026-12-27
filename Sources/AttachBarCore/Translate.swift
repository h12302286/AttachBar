import Foundation
import NaturalLanguage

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
                               "nl": "Dutch", "pt": "Portuguese", "pl": "Polish", "tr": "Turkish", "sv": "Swedish",
                               "da": "Danish", "cs": "Czech", "ru": "Russian", "uk": "Ukrainian", "ar": "Arabic",
                               "zh-Hans": "Chinese", "ja": "Japanese", "ko": "Korean"]

    /// Languages to choose from: the person's own first, then the rest by name.
    public static func choices(first: [String]) -> [String] {
        var seen: Set<String> = []
        let own = first.filter { names[$0] != nil && seen.insert($0).inserted }
        return own + names.keys.filter { !seen.contains($0) }.sorted { names[$0]! < names[$1]! }
    }

    /// Languages this person reads and writes: most selections are in one of them.
    public static func likely(native: String, fallback: String, preferred: [String]) -> [String] {
        var seen: Set<String> = []
        let own = preferred.compactMap { $0.split(separator: "-").first.map { String($0).lowercased() } }
        return ([native, fallback] + own).filter { names[$0] != nil && seen.insert($0).inserted }
    }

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

    /// Language code of the selection. The recognizer guesses on single words ("Termin" and "supplier" came out as
    /// Swedish), so for a word or short phrase the order is: the sentence around it, then the dictionaries of the
    /// person's own languages (`isWord`), and only then the recognizer.
    public static func source(of text: String, context: String, likely: [String] = ["de", "en"],
                              isWord: ((_ word: String, _ language: String) -> Bool)? = nil) -> String? {
        guard isShort(text) else { return recognize(text, likely: likely) }
        let words = text.split { !$0.isLetter && $0 != "'" && $0 != "’" }.map(String.init)
        let known = words.isEmpty ? [] : likely.filter { l in isWord.map { check in words.allSatisfy { check($0, l) } } ?? false }
        let around = context.contains(text) && context.split(whereSeparator: \.isWhitespace).count >= words.count + 3
            ? recognize(context, likely: likely) : nil
        if let around {
            // An English word inside a German sentence ("das Commitment"): the dictionary knows better
            if known.count == 1, likely.contains(around), known[0] != around { return known[0] }
            return around
        }
        if known.count == 1 { return known[0] }
        return recognize(text, likely: likely, only: known)
    }

    /// `only`: choose between these. Otherwise all languages, but a rare one has to be clearly ahead in short texts.
    private static func recognize(_ text: String, likely: [String], only: [String] = []) -> String? {
        let r = NLLanguageRecognizer()
        r.languageConstraints = (only.isEmpty ? names.keys.sorted() : only).map { NLLanguage($0) }
        r.processString(text)
        let rare = text.count < 25 ? 0.1 : text.count < 80 ? 0.4 : 1
        return r.languageHypotheses(withMaximum: names.count)
            .map { ($0.key.rawValue, likely.contains($0.key.rawValue) ? $0.value : $0.value * rare) }
            .max { ($0.1, $1.0) < ($1.1, $0.0) }?.0
    }

    /// The system translator starts every single word with a capital. Only German nouns keep it: whether the selected
    /// word is a noun is read from the sentence it stands in.
    public static func casing(_ translation: String, like source: String, context: String, from: String?, to: String,
                              isGerman: ((String) -> Bool)? = nil) -> String {
        guard translation.first?.isUppercase == true, source.first?.isLowercase == true,
              !translation.dropFirst().prefix(while: { !$0.isWhitespace }).contains(where: \.isUppercase) else { return translation }
        if to == "de" {
            // "lieferant" is not a German word, "schließlich" is
            if let isGerman, !translation.contains(" "), !isGerman(translation.lowercased()) { return translation }
            let text = context.contains(source) ? context : source
            guard let at = text.range(of: source), let from else { return translation }
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = text
            tagger.setLanguage(NLLanguage(from), range: text.startIndex..<text.endIndex)
            guard let tag = tagger.tag(at: at.lowerBound, unit: .word, scheme: .lexicalClass).0, tag != .noun, tag != .otherWord else { return translation }
        }
        return translation.prefix(1).lowercased() + translation.dropFirst()
    }

    /// The small on-device model gets both languages as facts instead of rules to decide them.
    public static func small(from: String?, to: String, short: Bool) -> String {
        let src = from.flatMap { names[$0] } ?? "the source language", dst = names[to] ?? to
        if !short {
            return """
            Translate the selected text from \(src) into \(dst). Write a complete, natural translation in "translation". \
            Keep line breaks, names, numbers and links. Do not summarize, do not add anything.
            """
        }
        return """
        You are a dictionary from \(src) to \(dst). Translate ONLY the word or phrase, never the whole sentence. \
        "translation": the best \(dst) word for it, with the sense it has in the sentence.
        """
    }

    /// No markers around the text: the small model copies them into its answer.
    public static func smallUser(text: String, context: String) -> String {
        isShort(text) && !context.isEmpty && context != text ? "Word: \(text)\nSentence: \(context.prefix(300))" : text
    }

    /// Only the translation: alternatives and synonyms from the small model were often wrong ("eventually" as "eventuell").
    public static let smallSchema: [String: Any] = [
        "type": "object", "properties": ["translation": ["type": "string"]], "required": ["translation"], "additionalProperties": false,
    ]

    /// `chosen`: the person picked the languages in the card, so the usual rules do not apply.
    public static func user(text: String, context: String, app: String, chosen: (from: String?, to: String)? = nil) -> String {
        var lines = ["Selected: <<<\(String(text.prefix(4000)))>>>"]
        let c = context.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty, c != text { lines.append("Sentence around it: <<<\(String(c.prefix(600)))>>>") }
        if !app.isEmpty { lines.append("App: \(app)") }
        if let c = chosen {
            let from = c.from.map { " from \(names[$0] ?? $0)" } ?? ""
            lines.append("The person chose the languages: translate\(from) into \(names[c.to] ?? c.to).")
        }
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
        s.replacingOccurrences(of: "<<<", with: "").replacingOccurrences(of: ">>>", with: "")
            .replacingOccurrences(of: " — ", with: ", ").replacingOccurrences(of: "—", with: ", ")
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
