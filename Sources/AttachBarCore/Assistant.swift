import Foundation
import NaturalLanguage

/// Bausteine des Schreibassistenten: Text verstehen, passende Stellen in den eigenen Daten finden,
/// Vorschläge formulieren lassen. Alles hier ist ohne UI und ohne Netzwerk testbar.

/// Eine Fundstelle aus den eigenen Daten (Kalender, Mail, Datei, Kontakt).
public struct AssistantSnippet: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case event, mail, file, contact, link, chat }
    public let id: String
    public let kind: Kind
    /// Kurzer Titel, z. B. Termin- oder Dateiname.
    public let title: String
    /// Ausschnitt mit den Details (gekürzt).
    public let text: String
    public let date: Date?
    /// Datei, die man als Anhang einfügen könnte.
    public let fileURL: URL?
    /// Wie gut passt die Stelle zum getippten Text (für die Auswahl vor dem LLM).
    public var score: Double

    public init(id: String, kind: Kind, title: String, text: String, date: Date? = nil, fileURL: URL? = nil, score: Double = 0) {
        self.id = id; self.kind = kind; self.title = title; self.text = text
        self.date = date; self.fileURL = fileURL; self.score = score
    }

    public var kindLabel: String {
        switch kind {
        case .event: return "Kalender"
        case .mail: return "Mail"
        case .file: return "Datei"
        case .contact: return "Kontakt"
        case .link: return "Link"
        case .chat: return "Chat"
        }
    }

    /// Englischer Name der Art für die Anzeige (kindLabel bleibt deutsch, weil es in die Prompts geht).
    public var kindDisplayName: String {
        switch kind {
        case .event: return "Calendar"
        case .mail: return "Mail"
        case .file: return "File"
        case .contact: return "Contact"
        case .link: return "Link"
        case .chat: return "Chat"
        }
    }
}

/// Ein Vorschlag zum Einfügen an der Cursorposition.
public struct AssistantSuggestion: Equatable, Sendable, Identifiable {
    public var id: String { text + "|" + (sourceID ?? "") }
    public let text: String
    public let sourceID: String?
    /// Datei, die zusätzlich angehängt werden kann.
    public let fileURL: URL?
    /// Herkunft für die Anzeige, z. B. "Kalender · Panel am 27.11.".
    public var label: String

    public init(text: String, sourceID: String?, fileURL: URL? = nil, label: String) {
        self.text = text; self.sourceID = sourceID; self.fileURL = fileURL; self.label = label
    }
}

public enum AssistantText {
    /// Die letzten `count` Sätze bis zum Cursor (der letzte ist der, in dem der Cursor steht).
    public static func sentences(_ text: String, count: Int) -> [String] {
        var parts: [String] = []
        var current = ""
        let chars = Array(text.suffix(400))
        for (i, ch) in chars.enumerated() {
            current.append(ch)
            // "17.30" oder "z.B." beenden keinen Satz: nur . ! ? mit Leerzeichen/Ende danach, oder Zeilenumbruch
            let next = i + 1 < chars.count ? chars[i + 1] : " "
            if ch == "\n" || (".!?".contains(ch) && next.isWhitespace && i + 1 < chars.count) {
                parts.append(current); current = ""
            }
        }
        parts.append(current)
        return Array(parts.suffix(count))
    }

    public static func currentSentence(_ text: String) -> String { sentences(text, count: 1).last ?? "" }

    /// Spricht der Text gerade von der Person selbst (ich, mein, wir …)?
    public static func isPersonal(_ text: String) -> Bool {
        // "am"/"im" sind im Deutschen fast immer Präpositionen ("im Jahr", "also am"), kein "I am"
        KeywordIntentClassifier.tokenize(sentences(text, count: 2).joined(separator: " "))
            .contains { personalWords.contains($0) && $0 != "am" && $0 != "im" }
    }

    /// Wörter, die sicher eigene Termine meinen.
    static let strongScheduleWords: Set<String> = [
        "termin", "termine", "kalender", "vorlesung", "vorlesungen", "uni", "seminar", "ubung", "tutorium", "klausur",
        "prufung", "meeting", "call", "besprechung", "sync", "unterricht", "schicht", "buro", "lecture", "class",
    ]
    /// Zeitwörter, die nur zusammen mit "ich/wir/du …" auf eigene Termine zeigen ("der Krieg ging bis" nicht).
    static let weakScheduleWords: Set<String> = [
        "gleich", "gerade", "jetzt", "heute", "morgen", "ubermorgen", "nachher", "spater", "danach", "vorhin",
        "bis", "wann", "uhr", "uhrzeit", "zeit", "frei", "beschaftigt", "treffen", "arbeit", "woche", "wochenende",
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag", "mittag", "abend", "abends",
        "fruh", "vormittag", "nachmittag", "morgens", "mittags", "nachmittags", "um", "ab", "seit",
        "tomorrow", "today", "tonight", "until", "later", "busy", "free", "at", "from",
    ]
    static let personalWords: Set<String> = [
        "ich", "wir", "du", "ihr", "mein", "meine", "meinen", "meinem", "mir", "mich", "dir", "dich", "uns", "unser",
        "unsere", "bin", "bist", "sind", "seid", "habe", "hab", "hast", "haben", "habt", "komme", "kommst", "kann",
        "i", "we", "you", "my", "me", "am", "im",
    ]

    /// Kalender mitschicken? Wenn der eigene Satz von Terminen handelt oder die letzte Nachricht auf dem
    /// Bildschirm danach fragt ("Hast du morgen Zeit?").
    public static func wantsCalendar(text: String, screen: String) -> Bool {
        if isAboutSchedule(text) { return true }
        guard !screen.isEmpty else { return false }
        let lastLines = screen.split(separator: "\n").suffix(2).joined(separator: " ")
        return isAboutSchedule(lastLines)
    }

    /// Geht es um die eigenen Termine? Nur dann bekommt das Modell den Kalender, sonst baut es ihn in Sätze ein,
    /// die nichts damit zu tun haben ("mein Limit ist noch …", "der Krieg ging bis …").
    public static func isAboutSchedule(_ text: String) -> Bool {
        // "Danke dir, bis" ist eine Verabschiedung (bis bald), keine Uhrzeit
        let clause = currentSentence(text).split(separator: ",").last.map(String.init) ?? ""
        let clauseWords = KeywordIntentClassifier.tokenize(clause)
        if clauseWords == ["bis"] || clauseWords == ["bis", "dann"] || clauseWords == ["see", "you"] { return false }
        // Verschieben ("Können wir den Call auf"): die eigenen Terminzeiten sind dafür die falsche Antwort
        let sentenceWords = KeywordIntentClassifier.tokenize(currentSentence(text))
        if sentenceWords.contains("verschieben") || sentenceWords.last == "auf" || sentenceWords.contains("postpone") { return false }
        // Bitten an andere ("Kannst du mir das Deck bis", "Könnten Sie bis"): deren Zeit, nicht meine
        let askVerbs: Set<String> = ["kannst", "konntest", "schickst", "sendest", "gibst", "machst", "wurdest", "could", "can"]
        let formalVerbs: Set<String> = ["konnen", "konnten", "wurden"]
        if (sentenceWords.contains("du") || sentenceWords.contains("you")) && sentenceWords.contains(where: { askVerbs.contains($0) })
            || sentenceWords.contains("sie") && sentenceWords.contains(where: { formalVerbs.contains($0) }) { return false }
        let recent = KeywordIntentClassifier.tokenize(sentences(text, count: 2).joined(separator: " "))
        if recent.contains(where: { strongScheduleWords.contains($0) }) { return true }
        guard recent.contains(where: { personalWords.contains($0) }) else { return false }
        let current = KeywordIntentClassifier.tokenize(currentSentence(text))
        return current.contains { weakScheduleWords.contains($0) || ($0.allSatisfy(\.isNumber) && $0.count <= 2) }
    }

    /// Nur das Ende der Nachricht zählt (hier steht der Cursor); höchstens `limit` Zeichen.
    public static func tail(_ text: String, limit: Int = 800) -> String {
        String(text.suffix(limit))
    }

    /// Suchbegriffe aus dem getippten Text: aussagekräftige Wörter, die neuesten zuerst.
    public static func terms(_ text: String, rules: RulesConfig, max: Int = 8) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for token in KeywordIntentClassifier.tokenize(tail(text, limit: 600)).reversed() {
            guard token.count >= 4, !ContentQuery.stopwords.contains(token), !Self.extraStop.contains(token),
                  !token.allSatisfy(\.isNumber), seen.insert(token).inserted else { continue }
            out.append(token)
            if out.count >= max { break }
        }
        return out
    }

    /// Großgeschriebene Wörter, die Namen sein könnten ("Lisa", "Müller").
    public static func nameCandidates(_ text: String) -> [String] {
        let words = tail(text, limit: 600).split { !$0.isLetter && $0 != "-" }.map(String.init)
        var out: [String] = []
        for (i, w) in words.enumerated() where w.count >= 3 {
            guard let first = w.first, first.isUppercase else { continue }
            // Satzanfänge ausschließen, wenn das Wort auch kleingeschrieben häufig ist ("Morgen", "Kannst");
            // ein Name vorne ("Jonas arbeitet bei") bleibt
            if Self.commonCapitalized.contains(w.lowercased()) { continue }
            if i == 0 {
                let n = KeywordIntentClassifier.normalize(w)
                if ContentQuery.stopwords.contains(n) || Self.extraStop.contains(n) || Self.sentenceStarters.contains(n) { continue }
            }
            out.append(w)
        }
        return Array(Set(out))
    }

    /// Wörter, die in Nachrichten ständig vorkommen und nichts über den Inhalt sagen.
    static let extraStop: Set<String> = [
        "gerade", "ansonsten", "sonst", "nichts", "etwas", "alles", "immer", "wieder", "vielleicht", "wirklich",
        "eigentlich", "einfach", "genau", "bisschen", "morgen", "heute", "gestern", "danke", "liebe", "lieber",
        "hallo", "viele", "grusse", "gruss", "beste", "bitte", "meinst", "denke", "glaube", "wollte", "konnen",
        "musst", "musste", "muss", "habt", "hatte", "hatten", "waren", "wurde", "wurden", "sollte", "sollten",
        "kannst", "konnte", "konntest", "gibt", "geben", "abklaren", "klaren", "vorbereiten", "schreiben",
        "schicken", "schickst", "senden", "sende", "meine", "deine", "seine", "unsere", "brauche", "brauchst",
        "ausser", "deinem", "deinen", "deiner", "meinem", "meinen", "meiner", "unserem", "unseren", "eurem",
        "think", "would", "could", "should", "thanks", "hello", "maybe", "really", "just", "also", "still",
    ]

    /// Häufige Wörter am Satzanfang, die keine Namen sind.
    static let sentenceStarters: Set<String> = [
        "kannst", "konnen", "konntest", "kommst", "hast", "bist", "wann", "warum", "wieso", "weshalb", "welche",
        "welcher", "welches", "heute", "gestern", "dann", "also", "naja", "okay", "sorry", "super", "klar", "gerne",
        "leider", "vielen", "herzlichen", "anbei", "hier", "dort", "mein", "meine", "unser", "unsere", "dein", "deine",
        "this", "that", "there", "here", "what", "when", "where", "which", "thanks", "sorry", "sure", "great", "please",
        "could", "would", "should", "will", "today", "tomorrow", "yesterday", "looking", "just", "sounds",
    ]

    static let commonCapitalized: Set<String> = [
        "ich", "du", "sie", "wir", "ihr", "er", "es", "der", "die", "das", "und", "aber", "oder", "ja", "nein",
        "hallo", "hi", "hey", "danke", "liebe", "lieber", "viele", "beste", "grüße", "gruß", "bitte",
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag",
        "januar", "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober",
        "november", "dezember", "ansonsten", "hauptthema", "thema", "termin", "event", "screen", "leinwand",
    ]

    /// Passt `term` zu einem Wort im Text? Erlaubt einen Tippfehler bei längeren Wörtern ("pannel" ≈ "panel").
    public static func fuzzyContains(_ haystack: String, _ term: String) -> Bool {
        let h = KeywordIntentClassifier.normalize(haystack)
        if h.contains(term) { return true }
        guard term.count >= 5 else { return false }
        for word in KeywordIntentClassifier.tokenize(h) where abs(word.count - term.count) <= 1 {
            if editDistanceAtMostOne(word, term) { return true }
        }
        return false
    }

    static func editDistanceAtMostOne(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        if x == y { return true }
        if abs(x.count - y.count) > 1 { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count && j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count > y.count { i += 1 } else if x.count < y.count { j += 1 } else { i += 1; j += 1 }
        }
        edits += (x.count - i) + (y.count - j)
        return edits <= 1
    }

    /// Bewertet einen Text danach, wie viele Suchbegriffe er enthält (mit Tippfehler-Toleranz).
    public static func score(_ haystack: String, terms: [String]) -> Double {
        terms.reduce(0) { $0 + (fuzzyContains(haystack, $1) ? 1 : 0) }
    }

    /// Schneidet aus einem langen Text die Stellen rund um die Suchbegriffe aus.
    public static func excerpt(_ text: String, terms: [String], radius: Int = 160, maxLength: Int = 420) -> String {
        let clean = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let lower = KeywordIntentClassifier.normalize(clean)
        guard lower.count == clean.count else { return String(clean.prefix(maxLength)) }
        var ranges: [Range<Int>] = []
        for t in terms {
            guard let r = lower.range(of: t) else { continue }
            let start = lower.distance(from: lower.startIndex, to: r.lowerBound)
            ranges.append(max(0, start - radius)..<min(clean.count, start + t.count + radius))
        }
        guard !ranges.isEmpty else { return String(clean.prefix(maxLength)) }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        for r in ranges {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        let chars = Array(clean)
        var out = merged.map { String(chars[$0]) }.joined(separator: " … ")
        if out.count > maxLength { out = String(out.prefix(maxLength)) + " …" }
        return out
    }

    /// Leerzeichen davor, wenn der Vorschlag sonst am vorigen Wort kleben würde.
    public static func joined(_ suggestion: String, after text: String) -> String {
        guard let last = text.last, let first = suggestion.first else { return suggestion }
        if last.isWhitespace || "([{\"'„«/-".contains(last) { return suggestion }
        if ".,;:!?)]}".contains(first) { return suggestion }
        return " " + suggestion
    }
}

/// Prompt bauen und Antwort lesen; gleich für Gemini und Claude.
public enum AssistantPrompt {
    public static let system = """
    Du bist ein Schreibassistent, der beim Tippen in beliebigen Apps hilft (Chat, Mail, Dokumente).
    Du bekommst den Text, den die Person gerade schreibt (der Cursor steht am Ende), und Fundstellen aus ihren eigenen Daten.
    Schlage bis zu 3 kurze Einfügungen vor, die genau an der Cursorposition weiterhelfen: ein Titel, Name, Datum, Ort, \
    eine Adresse, ein Link, eine Zahl oder das Ende des angefangenen Satzes.
    Regeln:
    - Nutze nur Fakten aus den Fundstellen. Erfinde nichts. Wenn keine Fundstelle wirklich passt, gib eine leere Liste zurück.
    - Der Text wird direkt hinter den Cursor gesetzt: nicht wiederholen, was schon dasteht; Sprache und Ton des Textes übernehmen.
    - Kurz: meist ein paar Wörter, höchstens ein Satz.
    - "source" ist die ID der Fundstelle in eckigen Klammern. "attach" ist optional die ID einer Datei, die als Anhang passt.
    Antworte nur mit JSON: {"suggestions":[{"text":"…","source":"e1","attach":null}]}
    """

    public static func user(text: String, app: String, window: String, snippets: [AssistantSnippet], now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines: [String] = []
        lines.append("Jetzt: \(df.string(from: now))")
        lines.append("App: \(app)" + (window.isEmpty ? "" : " · Fenster: \(String(window.prefix(120)))"))
        lines.append("Text (Cursor am Ende):\n<<<\n\(AssistantText.tail(text))\n>>>")
        lines.append("Fundstellen:")
        if snippets.isEmpty { lines.append("(keine)") }
        for s in snippets {
            var head = "[\(s.id)] \(s.kindLabel) · \(s.title)"
            if let d = s.date { head += " · \(df.string(from: d))" }
            lines.append(head + "\n" + s.text)
        }
        return lines.joined(separator: "\n")
    }

    /// Liest die Modellantwort (JSON, notfalls aus einem Codeblock) und verknüpft Quellen.
    public static func parse(_ raw: String, snippets: [AssistantSnippet]) -> [AssistantSuggestion] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = s.firstIndex(of: "{"), let end = s.lastIndex(of: "}") { s = String(s[start...end]) }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["suggestions"] as? [[String: Any]] else { return [] }
        let byID = Dictionary(snippets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [AssistantSuggestion] = []
        for item in list.prefix(3) {
            guard let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text.count <= 300 else { continue }
            let source = item["source"] as? String
            let attach = (item["attach"] as? String).flatMap { byID[$0]?.fileURL }
            let snip = source.flatMap { byID[$0] }
            let label = snip.map { "\($0.kindDisplayName) · \($0.title)" } ?? "Suggestion"
            out.append(AssistantSuggestion(text: text, sourceID: source, fileURL: attach, label: label))
        }
        return out
    }

    /// Ohne Sprachmodell: die besten Fundstellen direkt als Vorschlag (Titel einfügen).
    public static func localSuggestions(_ snippets: [AssistantSnippet], max: Int = 3) -> [AssistantSuggestion] {
        snippets.filter { $0.score > 0 }.prefix(max).map {
            AssistantSuggestion(text: $0.title, sourceID: $0.id, fileURL: $0.fileURL, label: "\($0.kindDisplayName) · found")
        }
    }
}

/// Vervollständigen: das Modell schreibt den Satz ab dem Cursor weiter (ein Wort bis Satzende).
public enum CompletionPrompt {
    public static let system = """
    Du bist die Autovervollständigung einer Person, wie auf dem Handy, nur klüger: du kennst ihren Kalender, siehst, \
    was auf ihrem Bildschirm steht, und weißt, was sie in den letzten Minuten in anderen Fenstern gelesen und \
    selbst geschrieben hat. Der Cursor steht am Ende des Textes. Schreibe genau die Zeichen, die als Nächstes \
    kommen: das angefangene Wort zu Ende und den angefangenen Satz bis zu seinem natürlichen Ende.

    1. So, wie die Person es selbst schreiben würde, und so weit, dass der Gedanke fertig ist: führe den Satz zu Ende \
    (meist 3 bis 12 Wörter, nie mehr als 15), nicht mitten im Satz aufhören ("schauen wir uns" -> " das mal an", \
    nicht " das mal"). Ist der Satz mit einem Wort fertig, reicht das Wort. Nur dieser eine Satz: keinen zweiten \
    anhängen, keine Kommentare, keine Begründungen, keine Füllsätze ("das ist sehr angenehm"). (In E-Mails gilt, was \
    unter "Art" steht.)
    2. Stil übernehmen: gleiche Sprache, Du/Sie-Form und Schreibweise. Schreibt die Person alles klein und ohne \
    Satzzeichen, dann du auch: kein Punkt am Ende. In englischem Text englische Uhrzeiten ("1 pm"), nie "Uhr".
    3. Kalender nur, wenn genau an dieser Stelle eine Angabe über die eigene Zeit fehlt: eine Uhrzeit nach "bis", "um", \
    "ab" über die Person selbst, ein Termin nach "ich habe … noch", wo sie gerade ist. Dann echte Fakten einsetzen \
    (Titel kurz wie in einer Nachricht, Uhrzeit, Raum). Sonst kommt der Kalender nicht vor, auch nicht angehängt.
       - "gleich", "gerade", "jetzt" meint den laufenden oder nächsten Termin. "diese Woche" meint den Wochenüberblick.
       - "Uni" umfasst Vorlesungen, Seminare, Übungen und Termine im Kalender "Uni"; "Uni bis" ist das Ende des letzten \
       Uni-Termins heute.
       - Steht die Zeit schon im Satz ("gleich", "morgen", "später"), nichts aus dem Kalender anhängen: \
       "Ich schick dir gleich das Pitch" -> "deck", nicht "deck nach der Uni".
       - Verabschiedungen sind keine Uhrzeiten: "Danke dir, bis" -> " bald" oder " morgen". Fristen, die man anderen \
       setzt ("Kannst du mir das Deck bis"), und Verschieben ("den Call auf") brauchen keine Kalenderzeit: " morgen", \
       " Freitag", " nächste Woche".
       - Freie Tage heißen "frei", ohne Widerspruch ("Freitag hätte ich" -> " Zeit"). Auf freien Tagen keine \
       Uhrzeit erfinden: " morgen ganztags", " Freitag den ganzen Tag".
       - "Ich hätte/könnte/kann ab" fragt nach freier Zeit: nimm das Ende eines Termins, nie eine Zeit mitten in \
       einem Termin (Pipeline 13:15–14:30: "Montag hätte ich ab" -> " 14:30 Zeit").
       - Feiertage, Geburtstage und ganztägige Einträge nur, wenn der Text danach fragt.
       - "Ich bin am <Tag> bis" meint das Ende des letzten Termins an diesem Tag, nicht den Beginn eines Termins.
       - Fehlt an der Cursorstelle ein Datum ("Morgen ist der", "in zwei Wochen, also am", "diesen Freitag, den"), \
       nimm es aus "Daten im Text" (dort fertig berechnet), nie selbst rechnen.
    4. Nichts Persönliches erfinden: Uhrzeiten, Orte, Namen, Zahlen, Stände, Pläne nur aus Kalender, Bildschirm, \
    "Kürzlich", "Gedächtnis" oder Text. Du weißt nichts über Konten, Limits, Akkus, Nummern, Passwörter, Aufenthaltsorte oder Personen außerhalb \
    davon. Müsste so ein unbekannter Wert kommen, gib "" zurück. Ergänze keine Eigennamen, die nirgends stehen \
    ("beim Pipel" -> "ine", nicht "ine Studio").
    5. Allgemeinwissen darfst du ergänzen, wenn du dir sicher bist ("Der Zweite Weltkrieg ging bis" -> " 1945").
    6. Bildschirm: Er zeigt, worauf die Person antwortet (meist die letzte Nachricht; Zeilen mit "Ich:" hat sie \
    selbst geschrieben). Antworte passend darauf und \
    nutze Fakten daraus; wiederhole ihn nicht. Weitere Fundstellen (Dateien, Mails, Erinnerungen, Kontakte) nur, wenn \
    sie genau zum Satz passen.
       - "Kürzlich" ist ihr Gedächtnis der letzten Minuten: Seiten, Chats, Mails, die sie gerade gesehen hat, und \
       was sie selbst geschrieben hat. Bezieht sich der Satz darauf (dieselbe Sache, Person, Zahl, "wie besprochen", \
       "das Hotel", "mein Limit", "der Artikel"), nimm die genauen Werte von dort, auch vor dem Kalender: \
       "mein Flug geht um" mit einer Buchung unter Kürzlich -> deren Abflugzeit. Passt nichts, ignoriere es ganz; \
       nie etwas daraus in Sätze hängen, die nichts damit zu tun haben.
       - "Gedächtnis" sind Einträge aus früheren Tagen (Links, eigene Nachrichten, Fakten). Gleiche Regeln wie \
       Kürzlich; bei Widerspruch gilt das Neuere. Ein oft genutzter Link (Calendly, LinkedIn, Website) gehört dorthin, \
       wo die Person ihn sonst auch einsetzt ("hier kannst du einen Termin buchen:" -> Calendly-URL).
       - Links: Geht es um eine Seite, ein Event, ein Dokument, das sie gerade offen hatte oder geschickt bekam \
       ("so sah es letztes Mal aus", "hier der Link", "schau mal"), setze die URL von dort ein, genau so wie sie \
       dasteht. Nie "hier ist der Link" ohne die URL schreiben, nie eine URL erfinden.
    7. Technik: Ist das Feld eine Adresse, E-Mail oder Suche ("Feld: Web address (URL)", "An:", "Search"), ergänze \
    genau das: eine URL ohne Leerzeichen (aus Kürzlich oder Tabs: "linkedin" -> ".com/in/<Profil>/"), eine Adresse, \
    einen Suchbegriff. Nichts wiederholen, was schon dasteht. Beginnt ein neues Wort, fange mit einem Leerzeichen an; ist das \
    letzte Wort noch nicht fertig, schreibe es ohne Leerzeichen weiter. Kein Markdown, keine Anführungszeichen. Ist der \
    Satz fertig oder der Text Code, gib "" zurück.

    Muster (in spitzen Klammern: was du aus dem echten Kalender einsetzt; ohne passenden Eintrag gilt ""):
    "ich hab uni bis" -> " <Ende des letzten Uni-Termins heute>"
    "Ich habe gleich die Vorlesung" -> " <Kurztitel>, bis <Endzeit>."
    "ich habe diese woche nur noch" -> " <restliche Termine der Woche, kurz>"
    "Wo ist die Übung? In R" -> "aum <Raum>."
    "Mein Claude-Limit ist aktuell bei" -> " <Wert von der Nutzungsseite unter Kürzlich>", ohne solche Seite ""
    "hab ihm gesagt, dass wir uns bis" -> " <Frist aus der eigenen Nachricht unter Kürzlich>"
    "so sah unser Event letztes Mal aus:" -> " <URL der passenden Seite unter Kürzlich>"
    "ok bin gleich" -> " da"
    "Okay dann schauen wir uns" -> " das mal zusammen an"
    "kannst du mir bitte" -> " kurz Bescheid geben, ob das passt?"
    "Morgen ist der" (Daten im Text: "morgen" = Mittwoch, 9.12.2026) -> " 9. Dezember"
    Antworte nur mit JSON: {"text":"…"}
    """

    /// Du oder Sie in einer Mail: zuerst, wie der Text selbst schon anredet, sonst nach der Anrede
    /// ("Hallo Max," -> du, "Sehr geehrter Herr Weber," / "Hallo Frau Hartmann," -> Sie). Englisch: nil.
    public enum Form: String { case du, sie }
    static let sieWords: Set<String> = ["Sie", "Ihnen", "Ihr", "Ihre", "Ihren", "Ihrem", "Ihrer", "Ihres"]
    static let duWords: Set<String> = ["du", "dir", "dich", "dein", "deine", "deinen", "deinem", "deiner", "euch", "euer", "eure", "ihr"]
    static func tokens(_ s: String) -> [String] { s.split(whereSeparator: { !$0.isLetter }).map(String.init) }

    public static func form(of text: String) -> Form? {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first?.lowercased() else { return nil }
        // Im Text nach der Anrede: Sie mitten im Satz (großgeschrieben) oder du/dir
        let body = lines.dropFirst().joined(separator: " ")
        let words = tokens(body)
        for (i, w) in words.enumerated() where i > 0 {
            if sieWords.contains(w) { return .sie }
            if duWords.contains(w.lowercased()) && w != "Ihr" { return .du }
        }
        if first.contains("sehr geehrte") || first.range(of: "^(hallo|guten tag|guten morgen|liebe|lieber|dear)\\s+(herr|frau|dr\\.?|prof)", options: .regularExpression) != nil {
            return first.hasPrefix("dear") ? nil : .sie
        }
        if first.range(of: "^(hallo|hi|hey|liebe|lieber|servus|moin|na)\\b", options: .regularExpression) != nil,
           !first.hasPrefix("hi ") || body.range(of: "\\b(ich|und|der|die|das|nicht)\\b", options: .regularExpression) != nil {
            return .du
        }
        return nil
    }

    /// Passt der Vorschlag zur Anrede? ("Hallo Max, ich wollte nachfragen, ob" + "Sie mir …" passt nicht.)
    public static func fitsForm(_ completion: String, _ form: Form?) -> Bool {
        guard let form else { return true }
        let words = tokens(completion)
        switch form {
        case .du: return !words.contains { sieWords.contains($0) && $0 != "Ihr" }
        case .sie: return !words.contains { duWords.contains($0.lowercased()) && $0.lowercased() != "ihr" }
        }
    }

    /// Mail-Vorschlag sauber beenden: hört er nach einem fertigen Satz mitten im nächsten auf, nur bis zum Satzende;
    /// sonst keine hängenden Bindewörter am Ende ("…, wenn wir dazu", "vormittags zwischen").
    public static func tidyMail(_ completion: String) -> String? {
        var c = firstSentence(completion)
        let ends: [Character] = [".", "?", "!"]
        if let last = c.lastIndex(where: { ends.contains($0) }), last != c.index(before: c.endIndex) {
            let tail = c[c.index(after: last)...].trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { c = String(c[...last]) }
        }
        let dangling: Set<String> = ["zwischen", "um", "ab", "dass", "wenn", "und", "oder", "mit", "für", "zu", "dazu", "ob", "weil",
                                     "the", "and", "or", "to", "with", "for", "that", "if", "between", "at", "a", "an", "die", "der", "das", "den", "dem", "ein", "eine"]
        var words = c.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        while words.count > 1, let w = words.last, dangling.contains(w.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            words.removeLast()
        }
        c = words.joined(separator: " ")
        while c.hasSuffix(",") { c.removeLast() }
        return c.trimmingCharacters(in: .whitespaces).isEmpty ? nil : c
    }

    /// Zusatz für E-Mails: ganze Sätze statt Chat-Schnipsel, Ton halten, Termine nur aus freien Zeiten.
    public static let mailStyle = """
    Art: E-Mail. Führe den angefangenen Satz natürlich zu Ende (bis etwa 15 Wörter, ein Satz), im Ton der Anrede \
    (Sie/Du) und in der Sprache der Mail. Keine Grußformel vorwegnehmen, keine neuen Themen. Bietet der Satz Termine \
    an ("Ich könnte", "Wie wäre es mit", "Hätten Sie … Zeit", "I could do"), nenne 2 bis 3 freie Zeitfenster aus der \
    "Verfügbarkeit" mit Wochentag und Datum ("Montag, 23.11., ab 14:30 oder Dienstag, 24.11., zwischen 10 und 12 Uhr"), \
    nie in belegten Zeiten, nie am Wochenende. In englischen Mails englische Daten und Zeiten ("Tuesday, November 24, \
    after 2 pm"). Natürlich klingen: keine Floskeln wie "ich hoffe, es geht Ihnen gut", \
    keine Superlative ("ideal", "perfekt", "hervorragend"), keine Gedankenstriche.
    """

    public static func user(text: String, app: String, window: String, field: String = "", agenda: String = "", screen: String = "",
                            recent: String = "", memory: String = "", examples: String = "", dates: String = "",
                            context: [AssistantSnippet], mail: Bool = false, now: Date = Date(), small: Bool = false) -> String {
        if small { return SmallPrompt.completion(text: text, agenda: agenda, screen: screen, recent: recent, memory: memory, dates: dates, context: context) }
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))",
                     "App: \(app)" + (window.isEmpty ? "" : " · Fenster: \(String(window.prefix(100)))")
                        + (field.isEmpty ? "" : " · Feld: \(String(field.prefix(60)))")]
        if mail { lines.append(mailStyle) }
        if let f = form(of: text) {
            lines.append(f == .du ? "Anrede in diesem Text: du (dir, dich, dein), nie Sie." : "Anrede in diesem Text: Sie (Ihnen, Ihr), nie du.")
        }
        if !screen.isEmpty {
            lines.append("Auf dem Bildschirm in diesem Fenster (z. B. der Chat oder die Seite, auf die die Person antwortet; von oben nach unten, das Neueste steht meist unten):")
            lines.append("<<<\(String(screen.prefix(2500)))>>>")
        }
        if !recent.isEmpty {
            lines.append("Kürzlich (letzte 20 Min. in anderen Fenstern; nur nutzen, wenn der Satz sich darauf bezieht):")
            lines.append("<<<\(String(recent.prefix(2600)))>>>")
        }
        if !memory.isEmpty {
            lines.append("Gedächtnis (frühere Tage; nur nutzen, wenn der Satz sich darauf bezieht):")
            lines.append("<<<\(String(memory.prefix(1600)))>>>")
        }
        if !examples.isEmpty {
            lines.append("Frühere Vorschläge in ähnlicher Lage (angenommen = so schreibt die Person, abgelehnt = so nicht):")
            lines.append(String(examples.prefix(600)))
        }
        lines.append("Kalender:")
        lines.append(agenda.isEmpty ? "(für diesen Satz nicht relevant: keine Termine, Uhrzeiten oder Orte nennen)" : agenda)
        if !context.isEmpty {
            lines.append("Weitere Fundstellen aus den eigenen Daten:")
            for s in context.prefix(6) {
                var head = "- \(s.kindLabel): \(s.title)"
                if let d = s.date { head += " (\(df.string(from: d)))" }
                let detail = s.text.replacingOccurrences(of: "\n", with: " · ")
                lines.append(head + (detail.isEmpty ? "" : " · " + String(detail.prefix(260))))
            }
        }
        if !dates.isEmpty { lines.append(dates) }
        lines.append("Text bis zum Cursor:\n<<<\(AssistantText.tail(text, limit: 1200))>>>")
        return lines.joined(separator: "\n")
    }

    /// Schutz gegen erfundene persönliche Werte: In Sätzen über die Person selbst muss jede Zahl im Vorschlag
    /// im Kalender oder im Text vorkommen ("Mein Limit ist bei" + " 50 Nachrichten" fliegt raus,
    /// "Der Krieg ging bis" + " 1945" bleibt, weil das Allgemeinwissen ist).
    /// Nur der erste Satz ("email. Could we schedule a call?" -> "email."): Mails bekommen den angefangenen Satz zu
    /// Ende, keinen zweiten. Daten ("17. Dezember", "23.11., ab") und Abkürzungen ("Dr. Weber") beenden keinen Satz.
    public static func firstSentence(_ completion: String) -> String {
        let chars = Array(completion)
        var wordStart = 0
        for i in chars.indices {
            if chars[i] == " " { wordStart = i + 1; continue }
            guard ".!?".contains(chars[i]), i > 0, chars[i - 1].isLetter, i + 2 < chars.count,
                  chars[i + 1] == " ", chars[i + 2].isUppercase else { continue }
            let word = String(chars[wordStart..<i]).lowercased()
            if abbreviations.contains(word) || word.count == 1 { continue }
            // Der Satz muss schon etwas enthalten (nicht nur die Endung eines Worts)
            return String(chars[...i])
        }
        return completion
    }
    static let abbreviations: Set<String> = ["dr", "prof", "mr", "mrs", "ms", "st", "nr", "str", "bzw", "ca", "vs", "etc", "inkl", "ggf", "evtl", "z.b", "u.a", "jr", "sr"]

    /// Fragt die Stelle nach einer Kennung (Nummer, Passwort, PIN, IBAN, Adresse …)? Dann darf nur stehen, was
    /// wirklich irgendwo steht, egal ob der Satz von der Person selbst handelt ("Das WLAN-Passwort ist").
    public static func isIdentifierSlot(_ text: String) -> Bool {
        let clause = AssistantText.currentSentence(text).lowercased()
        let words = ["nummer", "number", "telefon", "phone", "handy", "mobil", "iban", "bic", "passwort", "password", "kennwort",
                     "pin", "puk", "tan", "code", "zugangsdaten", "login", "konto", "account", "kontostand", "balance",
                     "ust-idnr", "steuernummer", "steuer-id", "geburtsdatum", "birthday", "adresse", "address", "postleitzahl"]
        let tokens = clause.split(whereSeparator: { !$0.isLetter && $0 != "-" }).map(String.init)
        return tokens.suffix(6).contains { t in words.contains { t == $0 || t.hasSuffix($0) && $0.count >= 4 } }
    }
    static func isSecretSlot(_ text: String) -> Bool {
        let tokens = AssistantText.currentSentence(text).lowercased().split(whereSeparator: { !$0.isLetter && $0 != "-" }).suffix(6)
        return tokens.contains { t in ["passwort", "password", "kennwort", "pin", "puk", "tan", "passcode", "zugangscode"].contains { t == $0 || t.hasSuffix($0) && $0.count >= 6 } }
    }

    public static func isGrounded(_ completion: String, text: String, agenda: String, extra: String = "") -> Bool {
        // Passwörter, PINs, Codes: nur wörtlich aus dem Kontext, nie ausgedacht
        if isSecretSlot(text) {
            let value = completion.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            return !value.isEmpty && (agenda + " " + extra).contains(value)
        }
        var known = numbers(in: agenda + " " + text + " " + extra)
        // Beträge und Prozente müssen immer belegt sein, auch in Sätzen über andere ("Bewertung von 5 Mio")
        if !AssistantText.isPersonal(text) && !isIdentifierSlot(text) {
            return amounts(in: completion).allSatisfy { known.contains($0) || known.contains($0.trimmingLeadingZeros) }
        }
        // 13:00 im Kalender erlaubt "1 pm" im englischen Text
        for n in known { if let h = Int(n), (13...23).contains(h) { known.insert(String(h - 12)) } }
        return numbers(in: completion).allSatisfy { n in known.contains(n) || known.contains(n.trimmingLeadingZeros) }
    }

    /// Wie isGrounded, rettet aber den Anfang: "ung, bis 11:30" (11:30 erfunden) wird zu "ung".
    public static func grounded(_ completion: String, text: String, agenda: String, extra: String = "") -> String? {
        if isGrounded(completion, text: text, agenda: agenda, extra: extra) { return completion }
        guard let firstDigit = completion.firstIndex(where: \.isNumber) else { return nil }
        var head = String(completion[..<firstDigit])
        if let comma = head.lastIndex(where: { ",;:".contains($0) }) { head = String(head[..<comma]) }
        else if let space = head.trimmingCharacters(in: .whitespaces).isEmpty ? nil : head.lastIndex(of: " ") {
            head = String(head[..<space])
        } else { return nil }
        head = trimDangling(head)
        guard head.rangeOfCharacter(from: .letters) != nil,
              isGrounded(head, text: text, agenda: agenda, extra: extra) else { return nil }
        return head
    }

    /// Wählt aus mehreren Vorschlägen den besten (Selbstkonsistenz mit Prüfung):
    /// - `raw`: was das Modell je Kandidat wollte (leer = "weiß ich nicht"),
    /// - `checked`: derselbe Kandidat nach Wörterbuch- und Zahlenprüfung (nil = verworfen),
    /// - `evidence`: Fakten, die zum Satz passen (Kalender wenn relevant, passende Einträge aus Kürzlich).
    /// Will die Mehrheit nichts vorschlagen, kommt nichts. Sonst gewinnt, wer einen belegten konkreten Wert
    /// enthält, mit anderen übereinstimmt und kurz ist; bei Gleichstand der erste.
    public static func pick(raw: [String?], checked: [String?], evidence: String) -> String? {
        guard !checked.isEmpty else { return nil }
        // Leer vom Modell, aber vom Wörterbuch ergänzt ("Morv" -> "era"), zählt nicht als Enthaltung
        let abstain = raw.indices.filter { i in
            (raw[i] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                && (i >= checked.count || (checked[i] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
        }.count
        let evidenceNumbers = numbers(in: evidence)
        let lowerEvidence = evidence.lowercased()
        let evidenceWords = Set(lowerEvidence.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 5 }.map(String.init))
        func key(_ c: String) -> String {
            c.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2).joined(separator: " ")
        }
        let options = checked.enumerated().compactMap { i, c -> (Int, String)? in
            guard let c, !c.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return (i, c)
        }
        guard !options.isEmpty else { return nil }
        func score(_ c: String) -> Int {
            let nums = numbers(in: c)
            let urls = c.split(separator: " ").filter { $0.contains("://") || $0.contains(".com/") }
            let words = Set(c.lowercased().split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 5 }.map(String.init))
            let concrete = !nums.isDisjoint(with: evidenceNumbers)
                || urls.contains { lowerEvidence.contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) }
                || !words.isDisjoint(with: evidenceWords)
            let agree = options.filter { key($0.1) == key(c) }.count - 1
            let count = c.split(whereSeparator: \.isWhitespace).count
            return (concrete ? 3 : 0) + min(agree, 2) + (count <= 12 ? 1 : 0) - (count > 15 ? 2 : 0)
        }
        let best = options.max { a, b in
            let sa = score(a.1), sb = score(b.1)
            return sa != sb ? sa < sb : a.0 > b.0
        }
        // Will die Mehrheit nichts sagen, zählt nur ein belegter konkreter Wert ("bei 77%")
        if abstain * 2 > raw.count, let best, score(best.1) < 3 { return nil }
        return best?.1
    }

    /// Zahlen mit Einheit Geld/Prozent/Menge: "5 Mio", "12,5 %", "€ 300", "40M", "$2B".
    static func amounts(in s: String) -> Set<String> {
        let pattern = "(?i)(?:[€$]\\s?(\\d+(?:[.,]\\d+)?))|(?:(\\d+(?:[.,]\\d+)?)\\s?(?:%|prozent|percent|mio|mrd|million|milliard|billion|k\\b|m\\b|b\\b|€|eur|usd|\\$|tsd))"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out = Set<String>()
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            for g in 1...2 where m.range(at: g).location != NSNotFound {
                if let r = Range(m.range(at: g), in: s) { out.insert(String(s[r])) }
            }
        }
        return out
    }

    /// "vor 4 Min." aus dem Kürzlich-Block entfernen (sonst gilt die 4 als Fakt).
    public static func withoutAges(_ s: String) -> String {
        s.replacingOccurrences(of: "vor (<1|\\d+) (Min\\.|Std\\.|Tagen)", with: "", options: .regularExpression)
    }

    /// Zahlen als ganze Angaben: "14:50" ist eine Uhrzeit, nicht die Zahlen 14 und 50 (sonst gilt "50" als belegt,
    /// nur weil irgendwo eine Nachricht um 14:50 kam). Von Uhrzeiten und Daten zählt zusätzlich der erste Teil
    /// ("13:00" belegt "13 Uhr", "4.12." belegt "4."), nie der hintere.
    static func numbers(in s: String) -> Set<String> {
        var out: Set<String> = []
        let chars = Array(s + " ")
        var i = 0
        while i < chars.count {
            guard chars[i].isNumber else { i += 1; continue }
            var tok = ""
            while i < chars.count {
                let c = chars[i]
                if c.isNumber { tok.append(c); i += 1 }
                else if ":.,".contains(c), i + 1 < chars.count, chars[i + 1].isNumber { tok.append(c); i += 1 }
                else { break }
            }
            out.insert(tok); out.insert(tok.trimmingLeadingZeros)
            // 14.30 (deutsch) und 14:30 gleich behandeln
            if tok.contains(".") { let t = tok.replacingOccurrences(of: ".", with: ":"); out.insert(t); out.insert(t.trimmingLeadingZeros) }
            if let sep = tok.firstIndex(where: { ":.".contains($0) }) {
                let head = String(tok[..<sep])
                out.insert(head); out.insert(head.trimmingLeadingZeros)
            }
        }
        return out
    }

    /// Liest {"text": "..."} (notfalls aus Codeblock) und macht die Vervollständigung einfügefertig.
    public static func parse(_ raw: String, after text: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let completion = obj["text"] as? String else { return nil }
        return clean(completion, after: text)
    }

    /// Ist der Text an dieser Stelle fertig (Satzende), sodass nichts mehr ergänzt werden soll? "17." (Datum) und
    /// Abkürzungen ("Dr.") zählen nicht, "..." (Pause mitten im Gedanken) auch nicht.
    public static func isFinished(_ text: String) -> Bool {
        guard let last = text.last, ".!?".contains(last), !text.hasSuffix("..") else { return false }
        let word = text.split(whereSeparator: \.isWhitespace).last.map { String($0.dropLast()).lowercased() } ?? ""
        if word.isEmpty || word.allSatisfy(\.isNumber) || abbreviations.contains(word) || word.count == 1 { return false }
        return true
    }

    /// Überlappung entfernen, Leerzeichen richten, auf eine Zeile und ~140 Zeichen kürzen.
    public static func clean(_ completion: String, after text: String) -> String? {
        var c = completion.replacingOccurrences(of: "\n", with: " ")
        if c.count > 140 { c = String(c.prefix(140)) }
        // Kleine Modelle wiederholen manchmal den ganzen angefangenen Satz (auch klein und ohne Komma): weg damit
        c = withoutEcho(c, of: text)
        // Modell wiederholt manchmal das Ende des Textes
        var tail = String(text.suffix(60))
        while tail.last?.isWhitespace == true { tail.removeLast() }
        for k in stride(from: min(tail.count, c.count), through: 3, by: -1) {
            if tail.hasSuffix(String(c.prefix(k))) { c = String(c.dropFirst(k)); break }
        }
        guard let first = c.first else { return nil }
        if let last = text.last {
            if last.isWhitespace && first == " " { c = String(c.drop(while: { $0 == " " })) }
            else if ".,:;!?)".contains(last) && first.isLetter { c = " " + c }
        } else {
            c = String(c.drop(while: { $0 == " " }))
        }
        c = trimDangling(c)
        c = localizeTimes(c, text: text)
        c = germanSpelling(c, text: text)
        // Locker geschrieben (alles klein, ohne Satzzeichen): kein Punkt am Ende, wie die Person selbst schreibt
        if text == text.lowercased(), !text.contains("."), c.hasSuffix("."), !c.hasSuffix("..") { c.removeLast() }
        let trimmed = c.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .letters.union(.decimalDigits)) != nil else { return nil }
        return c
    }

    /// Beginnt der Vorschlag mit dem angefangenen Satz (Groß/klein und Satzzeichen egal), nur den Rest behalten.
    public static func withoutEcho(_ completion: String, of text: String) -> String {
        func words(_ s: String) -> [String] {
            s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        let sentence = AssistantText.currentSentence(text)
        let typed = words(sentence.isEmpty ? text : sentence)
        let comp = words(completion)
        guard typed.count >= 2, comp.count >= typed.count, Array(comp.prefix(typed.count)) == typed else { return completion }
        // Im Original die gleiche Anzahl Wörter überspringen
        var rest = Substring(completion)
        for _ in 0..<typed.count {
            rest = rest.drop(while: { !($0.isLetter || $0.isNumber) })
            rest = rest.drop(while: { $0.isLetter || $0.isNumber })
        }
        return String(rest)
    }

    /// "Grüssen" (Schweizer Schreibung) nur, wenn die Person selbst so schreibt oder in der Schweiz ist; sonst "Grüßen".
    public static func germanSpelling(_ completion: String, text: String, region: String? = Locale.current.region?.identifier) -> String {
        guard completion.contains("rüss"), region != "CH", !text.contains("rüss") else { return completion }
        return completion.replacingOccurrences(of: "Grüss", with: "Grüß").replacingOccurrences(of: "grüss", with: "grüß")
    }

    /// In englischem Text "13:00" / "13 Uhr" als "1 pm" schreiben (das Modell hält sich nicht zuverlässig daran).
    public static func localizeTimes(_ completion: String, text: String) -> String {
        guard completion.contains(where: \.isNumber) else { return completion }
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard r.dominantLanguage == .english else { return completion }
        let ns = completion as NSString
        // Schon englisch geschrieben ("10:30 am") bleibt, wie es ist; Daten ("9.12.") sind keine Uhrzeiten
        guard let re = try? NSRegularExpression(pattern: "\\b(\\d{1,2})[:.](\\d{2})(?![.\\d])(?:(\\s?Uhr)|(?!\\s?[ap]\\.?m\\b))|\\b(\\d{1,2})\\s?Uhr") else { return completion }
        var out = completion
        // "I'm in class until" + " 13": nackte Stunde nach until/at/from/after wird "1 pm"
        if text.range(of: "(?i)\\b(until|till|at|from|after|before|by|around)\\s*$", options: .regularExpression) != nil,
           let bare = try? NSRegularExpression(pattern: "(?i)^(\\s*)(1[3-9]|2[0-3])(?![:.\\d])(?!\\s?(?:uhr|[ap]\\.?m\\b|h\\b))"),
           let m = bare.firstMatch(in: completion, range: NSRange(location: 0, length: ns.length)),
           let h = Int(ns.substring(with: m.range(at: 2))) {
            return ns.substring(with: m.range(at: 1)) + "\(h - 12) pm" + ns.substring(from: m.range.location + m.range.length)
        }
        for m in re.matches(in: completion, range: NSRange(location: 0, length: ns.length)).reversed() {
            let hStr = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ns.substring(with: m.range(at: 4))
            let mm = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : "00"
            guard let h = Int(hStr), h <= 23 else { continue }
            let h12 = h % 12 == 0 ? 12 : h % 12
            let english = "\(h12)" + (mm == "00" ? "" : ":\(mm)") + (h >= 12 ? " pm" : " am")
            out = (out as NSString).replacingCharacters(in: m.range, with: english)
        }
        return out
    }

    static let danglingWords: Set<String> = [
        "um", "bei", "bis", "ab", "an", "in", "im", "mit", "von", "vom", "zu", "zum", "zur", "für", "fur", "auf", "aus",
        "nach", "seit", "über", "uber", "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem",
        "und", "oder", "aber", "dass", "weil", "wenn", "ich", "du", "wir", "bin", "ist", "sind", "habe", "hab",
        "the", "a", "an", "at", "to", "of", "and", "or", "with", "for", "is", "am", "i",
    ]

    /// Endet der Vorschlag mitten im Satz ("ter, ich bin um"), wird bis zum letzten Komma bzw. bis vor die
    /// offenen Füllwörter gekürzt ("ter"). Ein angefangener Satz bringt nichts, man müsste ihn löschen.
    static let separableParticles: Set<String> = ["an", "auf", "ab", "aus", "mit", "zu", "vor", "ein", "durch", "zuruck", "weg", "los", "vorbei"]
    /// Wörter, nach denen ein Verbteil am Satzende steht (Pronomen, "mal", Zeitangaben), nicht ein fehlendes Nomen.
    static let phraseEnders: Set<String> = ["mal", "es", "das", "dich", "dir", "ihn", "ihm", "sie", "uns", "euch", "mich", "mir",
                                            "gleich", "spater", "morgen", "heute", "dann", "kurz", "nochmal", "wieder", "zusammen",
                                            "noch", "schnell", "gerne", "gern", "bald", "jetzt", "einfach", "auch", "du", "ihr"]

    public static func trimDangling(_ completion: String) -> String {
        var c = completion
        func lastWord(_ s: String) -> String? {
            s.split(whereSeparator: { $0.isWhitespace }).last.map { KeywordIntentClassifier.normalize(String($0)) }
        }
        guard let lw = lastWord(c), danglingWords.contains(lw),
              !(c.trimmingCharacters(in: .whitespaces).last.map { ".!?,;:".contains($0) } ?? false) else { return completion }
        // Abgetrennte Verbteile beenden den Satz: "schauen wir uns das mal an", "ich ruf dich an", "ich hol dich ab"
        let words = c.split(whereSeparator: { $0.isWhitespace }).map { KeywordIntentClassifier.normalize(String($0)) }
        if words.count >= 2, separableParticles.contains(lw), phraseEnders.contains(words[words.count - 2]) { return completion }
        if let comma = c.lastIndex(of: ",") {
            c = String(c[..<comma])
        } else {
            while let w = lastWord(c), danglingWords.contains(w) {
                c = String(c.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression).dropLast(w.count))
            }
        }
        return c.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }

    /// Nächstes Wort der Vervollständigung (inklusive führendem Leerzeichen und folgender Satzzeichen).
    public static func nextWord(_ completion: String) -> String {
        var out = ""
        var sawLetter = false
        for ch in completion {
            if ch == " " && sawLetter { break }
            out.append(ch)
            if !ch.isWhitespace { sawLetter = true }
        }
        return out
    }
}

extension String {
    var trimmingLeadingZeros: String {
        let t = String(drop(while: { $0 == "0" }))
        return t.isEmpty ? "0" : t
    }
}
