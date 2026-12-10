import Foundation

/// Inhaltliche Suchbegriffe aus dem getippten Text, z. B. "Ja, ich will diesen Sticker machen" -> [sticker].
/// Jeder Begriff kommt mit seinen Synonymen (Deutsch -> englische Vision-Labels).
public struct ContentQuery: Equatable, Sendable {
    public let terms: [[String]]
    /// Zeitangabe im Text ("von gestern", "vom Montag"): Dateien aus dieser Zeit kommen nach vorn.
    public var dates: DateInterval?
    /// Der Text spricht von einem Foto (nicht von einem Screenshot): Bildschirmfotos rücken nach hinten.
    public var prefersPhotos = false
    public var isEmpty: Bool { terms.isEmpty && dates == nil }
    public static let empty = ContentQuery(terms: [])

    public init(terms: [[String]], dates: DateInterval? = nil, prefersPhotos: Bool = false) {
        self.terms = terms; self.dates = dates; self.prefersPhotos = prefersPhotos
    }

    public init(text: String, rules: RulesConfig, maxTerms: Int = 12, now: Date = Date()) {
        let synonyms = Self.synonymTable(rules)
        // Kategorie-Keywords wie "bild" oder "screenshot" sagen nichts über den Inhalt; Synonyme behalten.
        let generic = Set(rules.categories.flatMap(\.keywords).map(KeywordIntentClassifier.normalize))
            .subtracting(synonyms.keys)
        var seen = Set<String>()
        var out: [[String]] = []
        let tokens = KeywordIntentClassifier.tokenize(text)
        for token in tokens.reversed() {   // neueste Wörter zuerst
            guard token.count >= 3, !Self.stopwords.contains(token), !generic.contains(token),
                  !DateHint.words.contains(token), !token.allSatisfy(\.isNumber), seen.insert(token).inserted else { continue }
            out.append(Self.expand(token, synonyms: synonyms))
            if out.count >= maxTerms { break }
        }
        terms = out
        dates = DateHint.range(in: text, now: now)
        prefersPhotos = Self.mentionsPhoto(tokens)
    }

    /// Synonymtabelle mit normalisierten Schlüsseln.
    static func synonymTable(_ rules: RulesConfig) -> [String: [String]] {
        Dictionary(rules.synonyms.map { (KeywordIntentClassifier.normalize($0.key), $0.value.map(KeywordIntentClassifier.normalize)) },
                   uniquingKeysWith: { a, _ in a })
    }

    /// Ein Wort mit Grundform und Synonymen. Zusammengesetzte Wörter ("Menschenmenge", "Drohnenfoto") bekommen
    /// die Synonyme ihrer Teile.
    static func expand(_ token: String, synonyms: [String: [String]]) -> [String] {
        let stem = Self.stem(token, keys: synonyms.keys)
        var alts = [token]
        if let s = synonyms[stem] { alts += s }
        if stem != token { alts.append(stem) }
        if synonyms[stem] == nil, token.count >= 7 {
            for key in synonyms.keys where key.count >= 4 && key.count <= token.count - 3 {
                if token.hasPrefix(key) || token.hasSuffix(key) { alts += synonyms[key]! }
            }
        }
        return Array(Set(alts)).sorted()
    }

    /// "Foto", "Drohnenfoto", "photo", "Selfie", aber nicht "Bildschirmfoto".
    static func mentionsPhoto(_ tokens: [String]) -> Bool {
        tokens.contains { t in
            (t.contains("foto") || t.contains("photo") || t.hasPrefix("selfie")) && !t.contains("bildschirm") && !t.contains("screen")
        }
    }

    /// Einfache Plural-/Beugungsreduktion, damit "Stickern" den Synonymschlüssel "sticker" findet.
    static func stem(_ token: String, keys: Dictionary<String, [String]>.Keys) -> String {
        if keys.contains(token) { return token }
        for suffix in ["ern", "en", "er", "es", "e", "n", "s"] where token.hasSuffix(suffix) {
            let base = String(token.dropLast(suffix.count))
            if keys.contains(base) { return base }
        }
        return token
    }

    static let stopwords: Set<String> = [
        // Deutsch
        "aber", "alle", "allem", "alles", "als", "also", "auch", "auf", "aus", "bei", "bin", "bis", "bist", "bitte",
        "da", "dann", "das", "dass", "dein", "deine", "dem", "den", "der", "des", "dich", "die", "dies", "diese",
        "diesem", "diesen", "dieser", "dieses", "dir", "doch", "dort", "du", "durch", "ein", "eine", "einem",
        "einen", "einer", "eines", "er", "es", "etwas", "euch", "fuer", "fur", "gib", "gibt", "habe", "haben",
        "hast", "hat", "hier", "hin", "ich", "ihr", "ihre", "im", "in", "ist", "ja", "jetzt", "kann", "kannst",
        "kein", "keine", "machen", "mach", "mache", "mal", "man", "mehr", "mein", "meine", "meinem", "meinen",
        "meiner", "mich", "mir", "mit", "muss", "nach", "nein", "nicht", "noch", "nur", "ob", "oder", "ohne",
        "schau", "schon", "sehr", "sein", "seine", "sich", "sie", "sind", "so", "soll", "sollst", "um", "und",
        "uns", "unser", "unter", "vom", "von", "vor", "war", "was", "weil", "welche", "wenn", "wer", "werden",
        "wie", "will", "willst", "wir", "wird", "wo", "zu", "zum", "zur", "ueber", "uber", "hallo", "danke",
        "bitte", "einfach", "neue", "neuen", "neuer", "letzte", "letzten", "letzter", "gerade", "eben", "heute",
        "gestern", "anschauen", "ansehen", "angehaengt", "anhang", "hochladen", "upload", "erstellen", "verbessern",
        // Wörter aus Upload-Feldern und Formularen ("Eine Datei hierher ziehen oder auswählen")
        "datei", "dateien", "hierher", "ziehen", "ablegen", "wahlen", "auswahlen", "auswahl", "durchsuchen",
        "klicken", "hinzufugen", "anhangen", "senden", "abschicken", "speichern", "oeffnen", "offnen",
        "file", "files", "drag", "drop", "here", "choose", "select", "browse", "click", "add", "uploads",
        "submit", "send", "max", "maximal", "groesse", "grosse", "size", "format", "formate", "erlaubt",
        // Englisch
        "the", "and", "for", "you", "this", "that", "with", "from", "have", "has", "are", "was", "were", "can",
        "could", "would", "should", "please", "want", "make", "look", "here", "there", "what", "which", "your",
        "mine", "into", "about", "just", "some", "any", "new", "last", "latest", "attach", "attached"
    ]
}

/// Bewertet, wie gut eine Datei zum Text passt.
public enum Ranker {
    public struct Match: Equatable, Sendable {
        public var score: Double
        public var hint: String?
    }

    /// Kommt `needle` in `hay` vor? 1 am Wortanfang ("moodle startseite" / "moodle"), 0,6 mitten im Wort
    /// ("startseite" / "seite"), 0 gar nicht.
    static func occurs(_ needle: String, in hay: String) -> Double {
        var best = 0.0
        var from = hay.startIndex
        while let r = hay.range(of: needle, range: from..<hay.endIndex) {
            if r.lowerBound == hay.startIndex || !hay[hay.index(before: r.lowerBound)].isLetter { return 1 }
            best = 0.6
            from = hay.index(after: r.lowerBound)
        }
        return best
    }

    /// Bester Treffer eines Begriffs (mit allen Synonymen) in einer Datei, ohne Gewichtung.
    static func termScore(_ alts: [String], name: String, compactName: String, info: ImageInfo?) -> (Double, String?) {
        var best = 0.0
        var why: String?
        func take(_ v: Double, _ w: String) { if v > best { best = v; why = w } }
        for alt in alts where alt.count >= 3 {
            let n = occurs(alt, in: name)
            if n > 0 { take(2 * n, "Name: \(alt)") } else if compactName.contains(alt) { take(2, "Name: \(alt)") }
            guard let info else { continue }
            if let tags = info.aiTags, tags.contains(where: { $0 == alt || $0.hasPrefix(alt) }) { take(3, alt) }
            if let d = info.aiDescription {
                let v = occurs(alt, in: KeywordIntentClassifier.normalize(d))
                if v > 0 { take(2.5 * v, alt) }
            }
            if info.labels.contains(where: { $0 == alt || $0.hasPrefix(alt + " ") }) { take(2, alt) }
            if !info.text.isEmpty {
                let v = occurs(alt, in: info.text)
                if v > 0 { take(1.5 * v, "Text: \(alt)") }
            }
            if alt == "sticker" && info.isSticker { take(3, "Sticker") }
        }
        return (best, why)
    }

    public static func match(name: String, info: ImageInfo?, query: ContentQuery, weights: [Double]? = nil) -> Match {
        guard !query.terms.isEmpty else { return Match(score: 0, hint: nil) }
        let fileName = KeywordIntentClassifier.normalize(name)
        // "green-loop_jam.pdf" soll auch "greenloop" finden
        let compactName = String(fileName.filter { $0.isLetter || $0.isNumber })
        var score = 0.0
        var hint: String?
        var bestPart = 0.0
        for (i, alts) in query.terms.enumerated() {
            let (v, why) = termScore(alts, name: fileName, compactName: compactName, info: info)
            let w = v * (weights.map { i < $0.count ? $0[i] : 1 } ?? 1)
            score += w
            if w > bestPart { bestPart = w; hint = why }   // Grund: der stärkste Treffer
        }
        return Match(score: score, hint: hint)
    }

    /// Gewicht je Begriff: seltene Wörter zählen mehr. "summit" steht in 2 von 400 Bildern, "mail" in 60;
    /// ein Treffer auf "summit" sagt also viel mehr. Grundlage ist der Bildindex.
    public static func weights(for query: ContentQuery, corpus: [String: ImageInfo]) -> [Double] {
        guard corpus.count >= 30 else { return query.terms.map { _ in 1 } }
        let n = Double(corpus.count)
        return query.terms.map { alts in
            var df = 0
            for (path, info) in corpus {
                let name = KeywordIntentClassifier.normalize((path as NSString).lastPathComponent)
                if termScore(alts, name: name, compactName: "", info: info).0 > 0 { df += 1 }
            }
            return min(2, max(0.3, log10((n + 1) / Double(df + 1))))
        }
    }

    /// Ganze Liste bewerten und sortieren: Inhalt (gewichtet), Zeitangabe, Foto statt Screenshot, dann Datum.
    public static func rank(_ list: inout [Candidate], index: [String: ImageInfo], query: ContentQuery) {
        let weights = weights(for: query, corpus: index)
        var demoted = Set<URL>()
        for i in list.indices {
            let info = index[list[i].url.path]
            var m = match(name: list[i].name, info: info, query: query, weights: weights)
            if let range = query.dates, range.contains(captureDate(list[i])) {
                m.score += 2.5
                if m.hint == nil { m.hint = "Date" }
            }
            if query.prefersPhotos, isScreenshotLike(list[i], info: info) {
                m.score *= 0.4
                demoted.insert(list[i].url)
            }
            list[i].score = (m.score * 10).rounded() / 10
            list[i].hint = m.hint
        }
        list.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            let d0 = demoted.contains($0.url), d1 = demoted.contains($1.url)
            if d0 != d1 { return !d0 }
            return $0.modified > $1.modified
        }
    }

    /// Wann das Bild entstanden ist: Datum im Namen (Screenshots, Kamerafotos), sonst das Relevanzdatum.
    public static func captureDate(_ c: Candidate) -> Date {
        DateHint.dateInName(c.name) ?? c.modified
    }

    static func isScreenshotLike(_ c: Candidate, info: ImageInfo?) -> Bool {
        if c.source == .screenshots { return true }
        let n = c.name.lowercased()
        if n.hasPrefix("screenshot") || n.hasPrefix("bildschirmfoto") || n.hasPrefix("screen shot") { return true }
        return info?.labels.contains("screenshot") ?? false
    }
}
