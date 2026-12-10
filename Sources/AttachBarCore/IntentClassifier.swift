import Foundation

/// Ergebnis der Absichtserkennung.
public struct Intent: Equatable, Sendable {
    public let categoryID: String
    /// 0...1. Keyword-Treffer liefern 1.0; ein LLM könnte feiner abstufen.
    public let confidence: Double
    /// Wer entschieden hat ("keywords", später z. B. "llm").
    public let classifier: String

    public init(categoryID: String, confidence: Double, classifier: String) {
        self.categoryID = categoryID; self.confidence = confidence; self.classifier = classifier
    }
}

/// Schnittstelle für Absichtserkennung. Heute: Keywords. Später: ein LLM-Klassifikator,
/// der dieselbe Schnittstelle implementiert und z. B. über `ChainedIntentClassifier`
/// nach den Keywords gefragt wird.
public protocol IntentClassifier: Sendable {
    /// - Parameters:
    ///   - text: aktueller Inhalt des Eingabefelds (nur im Speicher, nie persistiert)
    ///   - categories: die konfigurierten Kategorien, aus denen gewählt werden darf
    /// - Returns: `nil`, wenn keine Absicht erkennbar ist.
    func classify(_ text: String, categories: [RulesConfig.Category]) async -> Intent?
}

/// Lokale, regelbasierte Erkennung.
public struct KeywordIntentClassifier: IntentClassifier {
    public var suffixes: Set<String>
    /// Ab so vielen Zeichen reicht beim gerade getippten Wort ein Keyword-Anfang. 0 = aus.
    public var minPrefixLength: Int

    public init(suffixes: [String] = RulesConfig.defaults.suffixes, minPrefixLength: Int = 3) {
        self.suffixes = Set(suffixes.map(Self.normalize))
        self.minPrefixLength = minPrefixLength
    }

    public init(rules: RulesConfig) {
        self.init(suffixes: rules.suffixes, minPrefixLength: rules.minPrefixLength)
    }

    public func classify(_ text: String, categories: [RulesConfig.Category]) async -> Intent? {
        classifySync(text, categories: categories)
    }

    /// Synchron, für Tests und den Aufruf aus dem Polling.
    /// Gewinnt das zuletzt getippte passende Wort; bei mehreren Keywords pro Wort das längste.
    /// Das letzte Wort zählt schon als Treffer, wenn es Anfang eines Keywords ist ("scre", "Screen")
    /// und der Text noch nicht mit Leer- oder Satzzeichen endet.
    public func classifySync(_ text: String, categories: [RulesConfig.Category]) -> Intent? {
        let tokens = Self.tokenize(text)
        guard !tokens.isEmpty else { return nil }
        let prepared: [(id: String, keyword: String)] = categories.flatMap { cat in
            cat.keywords.map { (cat.id, Self.normalize($0)) }.filter { !$0.1.isEmpty }
        }
        let stillTyping = text.last.map { $0.isLetter || $0.isNumber } ?? false

        for (offset, token) in tokens.reversed().enumerated() {
            var best: (id: String, len: Int)?
            for (id, kw) in prepared {
                let weight: Int
                if token.hasPrefix(kw) && suffixes.contains(String(token.dropFirst(kw.count))) {
                    weight = 1000 + kw.count                       // ganzes Wort
                } else if kw.count >= 4, Self.endsWithKeyword(token, kw, suffixes: suffixes) {
                    weight = kw.count                              // Kompositum: "Profilbild", "Passfoto"
                } else { continue }
                if weight > (best?.len ?? 0) { best = (id, weight) }
            }
            if let best { return Intent(categoryID: best.id, confidence: 1.0, classifier: "keywords") }

            // Frühe Erkennung: nur für das Wort, das gerade getippt wird.
            if offset == 0, stillTyping, minPrefixLength > 0, token.count >= minPrefixLength {
                var partial: (id: String, len: Int)?
                for (id, kw) in prepared where kw.count > token.count && kw.hasPrefix(token) {
                    if partial == nil || kw.count < partial!.len { partial = (id, kw.count) }   // kürzestes Keyword
                }
                if let partial { return Intent(categoryID: partial.id, confidence: 0.6, classifier: "keywords-prefix") }
            }
        }
        return nil
    }

    /// Deutsches Kompositum: das Keyword ist das letzte Glied ("profilbild" endet auf "bild").
    static func endsWithKeyword(_ token: String, _ kw: String, suffixes: Set<String>) -> Bool {
        for sfx in suffixes {
            let tail = kw + sfx
            if token.count >= tail.count + 3 && token.hasSuffix(tail) { return true }
        }
        return false
    }

    public static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ß", with: "ss")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func tokenize(_ text: String) -> [String] {
        normalize(text)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

/// Fragt Klassifikatoren der Reihe nach, bis einer eine Absicht liefert.
/// Gedacht für später: `ChainedIntentClassifier([KeywordIntentClassifier(), LLMIntentClassifier(...)])`.
public struct ChainedIntentClassifier: IntentClassifier {
    public let classifiers: [any IntentClassifier]
    public init(_ classifiers: [any IntentClassifier]) { self.classifiers = classifiers }

    public func classify(_ text: String, categories: [RulesConfig.Category]) async -> Intent? {
        for c in classifiers {
            if let intent = await c.classify(text, categories: categories) { return intent }
        }
        return nil
    }
}
