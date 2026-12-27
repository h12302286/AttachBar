import Foundation

/// Messbare Ton-Merkmale einer Nachricht: Anrede, Begrüßung, Schluss, Länge, Emojis, Kleinschreibung.
/// Für die Antwort-Eval (Tests/eval/replies.json) und für die Nachbearbeitung der Vorschläge.
public enum ToneSignals {
    public enum Address: String, Sendable { case du, sie, none }

    static let sieForms: Set<String> = ["Sie", "Ihnen", "Ihr", "Ihre", "Ihren", "Ihrem", "Ihrer", "Ihres"]
    static let duForms: Set<String> = ["du", "dir", "dich", "dein", "deine", "deinen", "deinem", "deiner", "deines",
                                       "euch", "euer", "eure", "euren", "eurem", "eurer",
                                       // Verbformen zu "ihr" sind eindeutig informell ("habt ihr", "plant ihr")
                                       "habt", "seid", "könnt", "wollt", "müsst"]

    /// Du oder Sie. "Sie" am Satzanfang kann auch "sie" (3. Person) sein und zählt nur mit weiteren Sie-Formen.
    public static func address(_ text: String) -> Address {
        var du = 0, sie = 0
        for sentence in AssistantText.sentences(text, count: 60) {
            let words = sentence.split(whereSeparator: { !$0.isLetter }).map(String.init)
            for (i, w) in words.enumerated() {
                // "ihr" klein ist mehrdeutig ("ich habe ihr geschrieben"), darum nur die eindeutigen Formen
                if duForms.contains(w.lowercased()) { du += 1; continue }
                guard sieForms.contains(w) else { continue }
                if i == 0 && (w == "Sie" || w == "Ihr") { continue }
                sie += 1
            }
        }
        if sie > 0 && sie >= du { return .sie }
        return du > 0 ? .du : .none
    }

    static let greetingStarts = ["hallo", "hi", "hey", "hello", "liebe", "lieber", "liebes", "sehr geehrte", "dear", "guten tag",
                                 "guten morgen", "guten abend", "good morning", "good afternoon", "moin", "servus", "grüß gott",
                                 "hej", "hallöchen", "salut", "ciao"]
    public static let signOffStarts = ["lg", "liebe grüße", "liebe grüsse", "viele grüße", "viele grüsse", "beste grüße", "beste grüsse",
                                "mit freundlichen grüßen", "mit freundlichen grüssen", "freundliche grüße", "herzliche grüße",
                                "schöne grüße", "grüße", "gruß", "vg", "mfg", "best", "best regards", "kind regards", "regards",
                                "cheers", "thanks,", "many thanks,", "warm regards", "all the best", "bis bald,", "xx", "xoxo"]

    /// Beginnt mit einer Begrüßung ("Hallo Jana,", "Sehr geehrte Frau Kessler,", "Hi Sam!").
    public static func hasGreeting(_ text: String) -> Bool {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return greetingStarts.contains { g in
            guard first.hasPrefix(g) else { return false }
            let rest = first.dropFirst(g.count)
            return rest.first.map { !$0.isLetter } ?? true
        }
    }

    /// Letzter Satz der letzten Zeile ("… Freu mich. Liebe Grüße, Alex" -> "Liebe Grüße, Alex").
    public static func lastSegment(_ text: String) -> String {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.last(where: { !$0.isEmpty }) ?? ""
        let chars = Array(line)
        var start = 0
        for i in chars.indices.dropLast() where ".!?".contains(chars[i]) && chars[i + 1] == " " { start = i + 2 }
        return String(chars[min(start, chars.count)...]).trimmingCharacters(in: .whitespaces)
    }

    static let titles: Set<String> = ["herr", "frau", "dr", "prof", "mr", "mrs", "ms", "miss", "dear", "liebe", "lieber"]
    static let groupWords: Set<String> = ["zusammen", "alle", "allerseits", "team", "leute", "everyone", "all", "folks", "there", "damen", "herren"]

    /// Namensteile ohne Titel ("Dr. Katrin Seidel" -> katrin, seidel).
    public static func nameTokens(_ name: String) -> [String] {
        KeywordIntentClassifier.tokenize(name).filter { $0.count >= 2 && !titles.contains($0) }
    }

    /// Wen die Begrüßung anspricht ("Hi Jana," -> jana, "Sehr geehrte Frau Kessler," -> kessler), sonst nil.
    public static func greetedName(_ text: String) -> String? {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
        let head = first.split(whereSeparator: { ",!:".contains($0) }).first.map(String.init) ?? first
        let lower = head.lowercased()
        guard let g = greetingStarts.first(where: { lower.hasPrefix($0) }) else { return nil }
        let rest = KeywordIntentClassifier.tokenize(String(head.dropFirst(g.count)))
            .filter { !titles.contains($0) && !["geehrte", "geehrter"].contains($0) }
        guard rest.count <= 3, let name = rest.last, name.count >= 2, !groupWords.contains(name) else { return nil }
        return name
    }

    /// Endet mit einer Grußformel, auch mit Namen darunter ("Viele Grüße\nAlex", "Best,\nAlex", "LG") oder im
    /// selben Absatz ("… Bis bald. Liebe Grüße, Alex").
    public static func hasSignOff(_ text: String, myName: String = "") -> Bool {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let first = myName.split(separator: " ").first.map { String($0).lowercased() } ?? ""
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let segment = lastSegment(text)
        // Mehrzeilig: die letzten Zeilen (ohne die erste, dort steht die Begrüßung) und der letzte Satz;
        // einzeilig: nur ein Schlusssatz hinter anderem Text, oder die ganz kurze Nachricht selbst ("LG")
        var candidates = lines.count > 1 ? Array(lines.dropFirst().suffix(3)) : []
        if segment != whole || whole.count < 25 { candidates.append(segment) }
        for line in candidates {
            let l = line.lowercased()
            if signOffStarts.contains(where: { s in l.hasPrefix(s) && (l.count == s.count || !l[l.index(l.startIndex, offsetBy: s.count)].isLetter) }) { return true }
        }
        // Nur der eigene Name in der letzten Zeile ("…\nAlex")
        if lines.count >= 2, !first.isEmpty, let last = lines.last?.lowercased().trimmingCharacters(in: .punctuationCharacters),
           last == first || last == myName.lowercased() { return true }
        return false
    }

    public static func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    public static func isEmoji(_ s: Unicode.Scalar) -> Bool {
        s.properties.isEmojiPresentation || (s.properties.isEmoji && s.value > 0x238C && s.value != 0xFE0F)
    }
    public static func hasEmoji(_ text: String) -> Bool { text.unicodeScalars.contains(where: isEmoji) }

    /// Erster Buchstabe klein ("klar, bin dabei").
    public static func startsLowercase(_ text: String) -> Bool {
        text.first(where: \.isLetter)?.isLowercase ?? false
    }
}

/// Testfälle für die Antwortvorschläge der Nachrichten-Zentrale: Unterhaltung, eigene frühere Nachrichten,
/// und was am Ton stimmen muss.
public struct ReplyEvalFile: Decodable {
    public struct Message: Decodable {
        public let from: String          // "me" oder Name
        public let text: String
        public let minutesAgo: Double?
    }
    public struct Expect: Decodable {
        public let address: String?      // "du" / "sie"
        public let greeting: Bool?
        public let signOff: Bool?
        public let minWords: Int?
        public let maxWords: Int?
        public let emoji: Bool?          // true: mindestens ein Vorschlag mit Emoji; false: keiner
        public let lowercase: Bool?      // true: beginnt klein; false: beginnt groß
        public let language: String?
        public let none: [String]?
        /// Bezug auf den Verlauf: mindestens zwei von drei Antworten enthalten aus jeder Gruppe ein Wort.
        public let mentions: [[String]]?
    }
    public struct Case: Decodable {
        public let cat: String
        public let channel: String
        public let name: String
        public let group: Bool?
        public let subject: String?
        public let others: [String]?
        public let messages: [Message]
        public let own: [String]?
        /// Stichworte: daraus soll die fertige Mail werden (statt drei Vorschlägen).
        public let notes: String?
        public let expect: Expect
    }
    public let now: Date
    public let myName: String
    public let events: [CompletionEvalFile.Event]?
    public let cases: [Case]

    public static func load(_ url: URL) throws -> ReplyEvalFile {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(ReplyEvalFile.self, from: Data(contentsOf: url))
    }

    public func conversation(_ c: Case) -> Conversation {
        let ch = Channel(rawValue: c.channel) ?? .whatsapp
        let msgs = c.messages.enumerated().map { i, m in
            InboxMessage(id: "\(i)", sender: m.from == "me" ? "" : m.from, text: m.text,
                         date: now.addingTimeInterval(-(m.minutesAgo ?? Double(10 * (c.messages.count - i))) * 60), isFromMe: m.from == "me")
        }
        return Conversation(channel: ch, chatID: c.name, name: c.name, isGroup: c.group ?? false, handle: "",
                            messages: msgs, ownHistory: c.own ?? [], subject: c.subject ?? "", others: c.others ?? [])
    }

    public var agendaEvents: [AgendaEvent] {
        (events ?? []).map { AgendaEvent(title: $0.title, start: $0.start, end: $0.end, allDay: $0.allDay ?? false,
                                         calendar: $0.calendar ?? "", location: $0.location ?? "") }
    }

    /// Fehler je Vorschlag (leer = passt). Emoji "true" wird über alle Vorschläge geprüft (siehe `failures`).
    public func check(_ text: String, _ e: Expect) -> [String] {
        var out: [String] = []
        if let a = e.address {
            let got = ToneSignals.address(text)
            if got != .none, got.rawValue != a { out.append("address \(got.rawValue)") }
        }
        if let g = e.greeting, ToneSignals.hasGreeting(text) != g { out.append(g ? "no greeting" : "greeting") }
        if let s = e.signOff, ToneSignals.hasSignOff(text, myName: myName) != s { out.append(s ? "no sign-off" : "sign-off") }
        let w = ToneSignals.words(text)
        if let mx = e.maxWords, w > mx { out.append("long (\(w))") }
        if let mn = e.minWords, w < mn { out.append("short (\(w))") }
        if e.emoji == false, ToneSignals.hasEmoji(text) { out.append("emoji") }
        if let l = e.lowercase, ToneSignals.startsLowercase(text) != l { out.append(l ? "capitalized" : "lowercase") }
        if let lang = e.language, let got = InboxPrompt.language(of: text), got != lang { out.append("language \(got)") }
        if let none = e.none, let bad = none.first(where: { text.lowercased().contains($0.lowercased()) }) { out.append("contains \"\(bad)\"") }
        if text.contains("—") { out.append("em dash") }

        return out
    }

    /// Zwei Vorschläge, die fast dieselben Wörter benutzen, sind keine echte Auswahl.
    public static func hasNearDuplicates(_ s: [String]) -> Bool {
        let sets = s.map { Set($0.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)) }
        for i in sets.indices { for j in sets.indices where j > i {
            let union = sets[i].union(sets[j]).count
            if union >= 4, Double(sets[i].intersection(sets[j]).count) / Double(union) >= 0.75 { return true }
        } }
        return false
    }

    public func failures(_ suggestions: [String], _ e: Expect) -> [String] {
        guard !suggestions.isEmpty else { return ["no suggestions"] }
        var out = suggestions.flatMap { check($0, e) }
        if e.emoji == true, !suggestions.contains(where: ToneSignals.hasEmoji) { out.append("no emoji at all") }
        if Self.hasNearDuplicates(suggestions) { out.append("near-duplicates") }
        // Bezug auf den Verlauf: mindestens zwei von drei Vorschlägen nennen die Sache (einer darf z. B. absagen)
        for g in e.mentions ?? [] {
            let hits = suggestions.filter { s in g.contains { s.lowercased().contains($0.lowercased()) } }.count
            if hits * 3 < suggestions.count * 2 { out.append("misses \(g.first ?? "") (\(hits)/\(suggestions.count))") }
        }
        return Array(Set(out)).sorted()
    }
}
