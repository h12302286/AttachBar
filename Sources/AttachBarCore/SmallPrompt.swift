import Foundation
import NaturalLanguage

/// Anfragen für das kleine Modell auf dem Gerät (Apple Intelligence).
///
/// Die langen Anweisungen für Gemini und Claude überfordern es: Es übersieht Regeln, kopiert Beispiele und wird mit
/// jedem Zeichen langsamer. Hier bekommt es nur, was es für genau diese eine Aufgabe braucht, in der Sprache der
/// Antwort, und alles, was der Code sicher kann (Anrede, Grußformel, Name), macht der Code.
///
/// Eine Anfrage beginnt mit einer Kopfzeile (`marker` + JSON), an der `AppleLLM` die passende kurze Anweisung erkennt.
public struct SmallRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case completion, chatReplies, mailReplies, mailBody, chatReply, mailNotes }

    public var kind: Kind
    public var lang: String
    /// Text vor dem Cursor (Vervollständigung).
    public var text = ""
    /// Werden vom Code um den Mailtext gesetzt.
    public var greeting = ""
    public var signOff = ""
    /// Steht die Antwort schon fest (Link, feste Wendung, Ende der Vorlesung), wird das Modell nicht gefragt.
    public var ready: String?
    /// Die Person schreibt groß: Satzanfänge großschreiben (das kleine Modell übernimmt sonst die Beispiele).
    /// Chat: does the last message ask something, or does it tell something?
    public var asks = false
    /// Mail: worum es geht (bestimmt Anweisung und Überschriften) und, wenn sie schon feststehen, die Antworten.
    public var mail: SmallMail.Form?
    public var replies: [InboxPrompt.Suggestion]?
    public var capital = false

    public init(kind: Kind, lang: String, text: String = "", greeting: String = "", signOff: String = "", ready: String? = nil) {
        self.kind = kind; self.lang = lang; self.text = text; self.greeting = greeting; self.signOff = signOff; self.ready = ready
    }

    static let marker = "\u{1}small "

    public func encoded(_ body: String) -> String {
        let head = (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Self.marker + head + "\n" + body
    }

    public static func decode(_ user: String) -> (request: SmallRequest, body: String)? {
        guard user.hasPrefix(marker), let nl = user.firstIndex(of: "\n") else { return nil }
        let head = user[user.index(user.startIndex, offsetBy: marker.count)..<nl]
        guard let r = try? JSONDecoder().decode(SmallRequest.self, from: Data(head.utf8)) else { return nil }
        return (r, String(user[user.index(after: nl)...]))
    }

    public var instructions: String {
        let en = lang == "en"
        switch kind {
        case .completion: return en ? SmallPrompt.completionEN : SmallPrompt.completionDE
        case .chatReplies: return asks ? SmallPrompt.answers(lang) : SmallPrompt.reactions(lang)
        case .mailReplies: return SmallMail.instructions(mail ?? .init(kind: .info, formal: false), lang)
        case .mailBody: return SmallPrompt.mailReply(lang)
        case .chatReply: return SmallPrompt.chatReply(lang)
        case .mailNotes: return MailNotes.instructions(lang, formal: mail?.formal ?? false)
        }
    }
}

public enum SmallPrompt {
    static func language(_ code: String) -> String { TranslatePrompt.names[code] ?? "German" }

    /// Text für das Modell auf das Nötige kürzen: Ende behalten (dort steht das Neueste).
    static func tail(_ s: String, _ n: Int) -> String {
        guard s.count > n else { return s }
        let t = s.suffix(n)
        return String(t.drop(while: { !$0.isWhitespace }).drop(while: \.isWhitespace))
    }

    // MARK: Vervollständigen

    static let completionDE = """
    Du bist eine Autovervollständigung. Schreibe NUR die Wörter, die direkt nach dem Text kommen, bis der Satz fertig ist \
    (1 bis 8 Wörter). Wiederhole den Text nicht. Gleiche Sprache und Schreibweise wie im Text, du oder Sie wie im Text. \
    Uhrzeiten, Orte, Namen und Zahlen nur aus dem Kontext. Weißt du es nicht, schreibe nur: ?

    Text: Ich melde mich bei dir, sobald ich
    Weiter: mehr weiß.
    Text: Könnten Sie mir kurz sagen, ob das
    Weiter: so in Ordnung ist?
    """

    static let completionEN = """
    You are an autocomplete. Write ONLY the words that come right after the text until the sentence is complete (1 to 8 \
    words). Do not repeat the text. Match its style. Times, places, names and numbers only from the context. If you \
    cannot know it, write only: ?

    Text: I'll get back to you as soon as I
    Next: know more.
    Text: Could you let me know whether that
    Next: works for you?
    """

    /// Kontext knapp, der angefangene Satz zuletzt.
    static func completion(text: String, agenda: String, screen: String, recent: String, memory: String, dates: String,
                           context: [AssistantSnippet]) -> String {
        let lang = TranslatePrompt.source(of: AssistantText.tail(text, limit: 300), context: "") == "en" ? "en" : "de"
        let en = lang == "en"
        var facts: [String] = []
        if !agenda.isEmpty { facts.append(String(compactAgenda(agenda, places: asksPlace(text)).prefix(1000))) }
        if !dates.isEmpty { facts.append(dates) }
        for s in context.prefix(3) { facts.append("\(s.title): \(String(s.text.replacingOccurrences(of: "\n", with: " ").prefix(160)))") }
        if !recent.isEmpty { facts.append(String(recent.prefix(700))) }
        if !memory.isEmpty { facts.append(String(memory.prefix(500))) }
        if !screen.isEmpty { facts.append(tail(screen, 500)) }
        let shown = AssistantText.tail(text, limit: 400)
        let body = (facts.isEmpty ? "" : (en ? "Context: " : "Kontext: ") + facts.joined(separator: "\n") + "\n")
            + "Text: \(shown.trimmingCharacters(in: .whitespacesAndNewlines))\n" + (en ? "Next:" : "Weiter:")
        let ready = phrase(text) ?? endOfDay(text, agenda: agenda) ?? link(for: text, known: recent + "\n" + memory)
        return SmallRequest(kind: .completion, lang: lang, text: text, ready: ready).encoded(body)
    }

    // MARK: Was der Code selbst sicher weiß

    /// Feste Wendungen: sofort da und nie falsch gebeugt.
    static let phrases: [(String, String)] = [
        ("mit freundlichen", "Grüßen"), ("mit besten", "Grüßen"), ("mit herzlichen", "Grüßen"), ("liebe", "Grüße"), ("viele", "Grüße"), ("beste", "Grüße"),
        ("alles gute zum", "Geburtstag!"), ("herzlichen glückwunsch zum", "Geburtstag!"), ("happy", "birthday!"),
        ("danke für die schnelle", "Antwort!"), ("sorry für die späte", "Antwort!"), ("entschuldige die späte", "Antwort!"),
        ("thanks for the quick", "reply!"), ("sorry for the late", "reply!"), ("looking forward to hearing", "from you."),
        ("kind", "regards"), ("best", "regards"), ("schönes", "Wochenende!"), ("schönen", "Abend!"), ("gute", "Besserung!"), ("hey, wie", "geht's?"),
        ("hallo, wie", "geht's?"), ("hi, how are", "you?"), ("danke dir, bis", "später!"), ("bis", "später!"), ("see you", "soon!"),
        ("ich freue mich auf ihre", "Rückmeldung."), ("bei fragen melden sie sich", "gerne."), ("vielen dank im", "Voraus!"),
    ]

    static func phrase(_ text: String) -> String? {
        // Nur wenn die Wendung die ganze Zeile ist ("Beste" als Zeile, nicht "das beste")
        let line = (text.components(separatedBy: "\n").last ?? "").trimmingCharacters(in: .whitespaces)
        // Der Gruß steht oft auch gleich hinter dem letzten Satz ("Anbei die Folien. Viele")
        let end = (line.components(separatedBy: CharacterSet(charactersIn: ".!?")).last ?? "").trimmingCharacters(in: .whitespaces)
        guard let hit = phrases.first(where: { $0.0 == line.lowercased() || ($0.1.hasPrefix("Grüße") && $0.0 == end.lowercased() && end != line) }) else { return nil }
        let casual = text.first?.isLowercase == true && text.count < 80
        return casual ? hit.1.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!")) : hit.1
    }

    /// "ich hab heute uni bis" -> Ende des letzten Uni-Termins, "die Vorlesung geht bis" -> Ende des laufenden Termins.
    static func endOfDay(_ text: String, agenda: String) -> String? {
        let sentence = AssistantText.sentences(text, count: 1).last?.lowercased() ?? ""
        let words = sentence.split { !$0.isLetter }.map(String.init)
        guard words.last == "bis" || sentence.hasSuffix("fertig um") else { return nil }
        // Ein anderer Tag ist gemeint
        guard !words.contains(where: { $0.hasPrefix("morgen") || otherDays.contains($0) }) else { return nil }
        for line in agenda.components(separatedBy: "\n") where line.hasPrefix("Heute je Kalender: ") {
            for part in line.dropFirst("Heute je Kalender: ".count).components(separatedBy: "; ") {
                guard let r = part.range(of: #" \d\d:\d\d bis "#, options: .regularExpression) else { continue }
                if words.contains(part[..<r.lowerBound].lowercased()) { return String(part[r.upperBound...]) }
            }
        }
        guard words.contains("geht") || words.contains("dauert") || words.contains("noch"),
              let now = agenda.components(separatedBy: "\n").first(where: { $0.contains("[läuft gerade") }),
              let end = now.range(of: #"(?<=–)\d\d:\d\d"#, options: .regularExpression) else { return nil }
        return String(now[end])
    }
    static let otherDays: Set<String> = ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag", "übermorgen", "gestern", "woche", "januar",
                                         "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober", "november", "dezember"]

    /// Kündigt der Text einen Link an ("hier ist der Link zum Data Room", "anbei mein Lebenslauf:"), kommt der aus den
    /// zuletzt offenen Seiten oder dem Gedächtnis. Das kleine Modell schreibt Adressen falsch ab.
    static func link(for text: String, known: String) -> String? {
        let last = (text.components(separatedBy: "\n").last ?? "").trimmingCharacters(in: .whitespaces)
        let words = Set(LinkSuggest.words(last))
        let named = !words.isDisjoint(with: ["link", "links", "url"])
        guard named || last.hasSuffix(":"), !last.hasSuffix("?"), !known.isEmpty else { return nil }
        // Gleichbedeutende Wörter mitsuchen: "Termin buchen" findet den Calendly-Link
        let skip: Set<String> = ["link", "links", "hier", "der", "die", "das", "den", "zum", "zur", "ist", "mein", "meine", "anbei", "here", "the", "for", "mir", "dir",
                                 "dich", "einen", "eine", "kannst", "you", "can", "und", "von", "für"]
        var wanted = words.subtracting(skip)
        for group in MemoryStore.synonymGroups where !group.isDisjoint(with: words) { wanted.formUnion(group) }
        var best: (url: String, score: Int)?
        var copied: String?
        for line in known.components(separatedBy: "\n") {
            guard let r = line.range(of: #"https?://[^\s,)>\]]+"#, options: .regularExpression) else { continue }
            let url = String(line[r])
            let have = Set(line.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init) + LinkSuggest.words(line))
            let score = wanted.filter { w in have.contains(w) || (w.count >= 5 && have.contains { $0.hasPrefix(w) || ($0.count >= 5 && w.hasPrefix($0)) }) }.count
            if score > (best?.score ?? 0) { best = (url, score) }
            if copied == nil, line.lowercased().contains("kopiert") { copied = url }
        }
        return best?.url ?? (named ? copied : nil)
    }

    /// "Wo ist das Review?", "Der Workshop morgen ist in": nur dann stehen Orte im Tagesplan.
    static func asksPlace(_ text: String) -> Bool {
        let words = (AssistantText.sentences(text, count: 2).joined(separator: " ")).lowercased().split { !$0.isLetter }.map(String.init)
        return words.contains("wo") || words.contains("where") || words.contains("raum") || words.contains("room")
            || ["in", "im", "bei", "at", "der"].contains(words.last ?? "")
    }

    /// Tagesplan ohne alles, was das kleine Modell verwirrt: Vergangenes, Kalendernamen, lange Orte, "Mo." statt Montag.
    static func compactAgenda(_ agenda: String, places: Bool = false) -> String {
        var out: [String] = []
        for raw in agenda.components(separatedBy: "\n") where !raw.contains("[vorbei]") {
            var l = raw
            for (p, r) in [(#" · Kalender: ([^·\[]+?)(?= ·| \[|$)"#, " ($1)"), (#" · Ort: ([^·\[]*)(?= \[|$)"#, places ? ", Ort: $1" : ""), (#" \[läuft gerade[^\]]*\]"#, " (läuft gerade)"),
                           (#" \[beginnt[^\]]*\]"#, ""), (#"–"#, " bis ")] {
                l = l.replacingOccurrences(of: p, with: r, options: .regularExpression)
            }
            for (short, long) in [("Mo.", "Montag"), ("Di.", "Dienstag"), ("Mi.", "Mittwoch"), ("Do.", "Donnerstag"), ("Fr.", "Freitag"), ("Sa.", "Samstag"), ("So.", "Sonntag")] {
                l = l.replacingOccurrences(of: #"\b"# + short.dropLast() + #"\. (?=\d)"#, with: long + " ", options: .regularExpression)
            }
            out.append(l)
        }
        return out.joined(separator: "\n")
    }

    /// Rohtext des Modells zu dem, was genau am Cursor eingesetzt wird. `isWord`: ist das letzte getippte Wort schon
    /// vollständig? Das Modell kann nicht zeigen, ob es ein Wort zu Ende schreibt oder ein neues beginnt.
    public static func continuation(_ raw: String, after text: String, isWord: (String) -> Bool) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.components(separatedBy: "\n").first ?? ""
        for p in ["Weiter:", "Next:", "Text:"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"„“”"))
        if s.hasSuffix(" ?") { s = String(s.dropLast(2)) }
        // "?" allein heißt: weiß ich nicht
        guard s.rangeOfCharacter(from: .alphanumerics) != nil else { return "" }
        // Nur wiederholt, was schon dasteht
        let bare = s.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if bare.count >= 8, text.lowercased().contains(bare) { return "" }
        guard let last = text.last, !last.isWhitespace, let first = s.first, first.isLetter || first.isNumber else { return s }
        let word = String(text.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "-" }.reversed())
        guard !word.isEmpty else { return " " + s }
        let lead = s.prefix { $0.isLetter || $0.isNumber || $0 == "-" }
        // Ganzes Wort wiederholt ("Entschuld" + "Entschuldigung"): nur den Rest nehmen
        if lead.count > word.count, lead.lowercased().hasPrefix(word.lowercased()), !isWord(word) || isWord(String(lead)) {
            return String(s.dropFirst(word.count))
        }
        // Zweiter Teil einer Zusammensetzung wiederholt ("Auftragsbest" + "Bestätigung"): Überlappung weglassen
        for k in stride(from: min(word.count - 1, lead.count - 1), through: 4, by: -1) where word.lowercased().hasSuffix(lead.prefix(k).lowercased()) {
            return String(s.dropFirst(k))
        }
        if lead.lowercased() == word.lowercased() { return String(s.dropFirst(lead.count)) }
        if isWord(word) || first.isNumber { return " " + s }
        // Angefangenes Wort, aber das Modell schreibt ein anderes: das Wortende kommt aus dem Wörterbuch
        return isWord(word + lead) ? s : ""
    }

    // MARK: Antworten

    /// Apple's wording for other languages than English; without it the replies drift away from the message.
    static func locale(_ lang: String) -> String {
        lang == "en" ? "" : "The person's locale is \(["de": "de_DE", "sv": "sv_SE", "da": "da_DK", "cs": "cs_CZ"][lang] ?? "\(lang)_\(lang.uppercased())"). "
            + "You MUST respond in \(language(lang)).\n"
    }

    /// The last message asks or requests something. First the model writes down what ("asks"), then the replies.
    static func answers(_ lang: String) -> String {
        let en = lang == "en"
        return """
        \(locale(lang))\
        You are an expert at writing chat messages exactly like a real person. Write three replies from "\(en ? "Me" : "Ich")" to the last message, in \(language(lang)).
        First fill "asks": everything the last message is about, in \(language(lang)). Use the earlier messages to understand what it refers to.
        Then write "replies":
        - Each reply covers everything in "asks" and names the thing it is about.
        - One short casual sentence, no greeting, no sign-off.
        - Three different directions: yes / no or later / a question back.
        - DO NOT invent times, places or reasons. If the news is bad, show sympathy first.
        Example, last message \(en ? "\"Did the garage call? When is the car ready?\"" : "\"Hat die Werkstatt angerufen? Wann ist das Auto fertig?\""):
        \(en ? """
        {"asks":"whether the garage called and when the car is ready","replies":[{"label":"Not yet","text":"no, the garage hasn't called yet, the car takes longer"},{"label":"Good news","text":"yes, the garage called, the car is ready!"},{"label":"Later","text":"I'll call the garage tomorrow and let you know"}]}
        """ : """
        {"asks":"ob die Werkstatt angerufen hat und wann das Auto fertig ist","replies":[{"label":"Noch nicht","text":"nee, die Werkstatt hat noch nicht angerufen, das Auto dauert noch"},{"label":"Fertig","text":"ja, Werkstatt hat angerufen, das Auto ist fertig!"},{"label":"Später","text":"ich ruf morgen in der Werkstatt an und sag dir Bescheid"}]}
        """)
        """
    }

    /// The last message tells something. The small model took the sender's news for the person's own ("ich bin so
    /// glücklich"), so it first writes down whose news it is. The examples are general enough to fit anywhere.
    static func reactions(_ lang: String) -> String {
        let en = lang == "en"
        return """
        \(locale(lang))\
        You are an expert at writing chat messages exactly like a real person. The sender tells "\(en ? "Me" : "Ich")" something. Write three replies from "\(en ? "Me" : "Ich")" to the sender, in \(language(lang)).
        First fill "kind" and "about": what happened to the sender, or what the sender says. Use the earlier messages to understand what it refers to.
        Then write "replies":
        - The news belongs to the sender. React to it and talk to the sender directly.
        - Good news: be happy for them. Bad news: sympathy first. A reminder or complaint: say sorry and that it gets done.
        - Name the thing from "about". One short casual sentence, no greeting, no sign-off. Three different replies.
        - DO NOT invent times, places or reasons.
        Examples:
        \(en ? """
        "passed my driving test!!"
        {"kind":"good news","about":"the sender passed the driving test","replies":[{"label":"Congrats","text":"congrats on the test!!"},{"label":"Ask","text":"amazing, how was the test?"},{"label":"Celebrate","text":"so happy for you, we have to celebrate!"}]}
        "can't make it to practice, I'm sick"
        {"kind":"bad news","about":"the sender is sick and misses practice","replies":[{"label":"Sympathy","text":"oh no, get well soon!"},{"label":"No stress","text":"no worries about practice, get some rest"},{"label":"Help","text":"oh no, do you need anything?"}]}
        """ : """
        "hab den führerschein bestanden!!"
        {"kind":"good news","about":"die andere Person hat den Führerschein bestanden","replies":[{"label":"Glückwunsch","text":"glückwunsch zum führerschein!!"},{"label":"Nachfragen","text":"mega, wie lief die prüfung?"},{"label":"Feiern","text":"freu mich so für dich, das müssen wir feiern!"}]}
        "schaff es nicht zum training, bin krank"
        {"kind":"bad news","about":"die andere Person ist krank und fehlt beim Training","replies":[{"label":"Mitgefühl","text":"oh nein, gute besserung!"},{"label":"Kein Stress","text":"kein stress wegen dem training, erhol dich"},{"label":"Hilfe","text":"oh nein, brauchst du was?"}]}
        """)
        """
    }

    /// Does the message want an answer? People often leave out the question mark.
    static func asksSomething(_ text: String) -> Bool {
        text.contains("?") || text.range(of: #"(?i)(^|[\n.!,] *|\b(und|and|hey|sag mal) +)(kannst|könntest|könnt|kommst|hast|willst|magst|bist|weißt|wer|wann|wo|was|wie|welche[rs]?|can|could|do|did|are|will|would|who|when|where|what|how|which) +(du|ihr|sie|you|we|wir|is|ist|kommt|bringt|macht|besorgt)\b"#,
                                          options: .regularExpression) != nil
    }

    /// Eine einzelne Mailantwort (Entwurf im Textfeld).
    static func mailReply(_ lang: String) -> String {
        if lang == "en" {
            return """
            You answer a mail for "Me", in English, the way a friendly person quickly types it. Write only the body: no greeting, no sign-off, no name.
            - Answer everything the mail asks or requests in 1 to 3 short sentences. Name the thing it is about.
            - If they ask for a time, name one or two free days with times from the calendar. Never mention other appointments.
            - Do not invent facts, dates or reasons. If a fact is missing, ask for it.
            """
        }
        return """
        Du beantwortest eine Mail für "Ich", auf \(german(lang)), so wie ein freundlicher Mensch schnell tippt. Schreibe nur den Inhalt: keine Anrede, kein Gruß, kein Name.
        - Beantworte alles, was die Mail fragt oder erbittet, in 1 bis 3 kurzen Sätzen. Nenne die Sache beim Namen.
        - Fragt die Mail nach Zeit, nenne ein bis zwei freie Tage mit Uhrzeit aus dem Kalender. Andere Termine nie erwähnen.
        - Erfinde keine Fakten, Tage oder Gründe. Fehlt etwas, frag nach.
        """
    }

    static func chatReply(_ lang: String) -> String {
        """
        You write one chat reply for "Ich" to the last message, in \(language(lang)). One short casual sentence, no greeting, \
        no sign-off. Answer exactly what is asked. Times and facts only from the calendar or the chat, never invented. \
        If the last message needs no reply (ok, thanks), write only: ?
        """
    }

    static func german(_ code: String) -> String {
        ["de": "Deutsch", "fr": "Französisch", "es": "Spanisch", "it": "Italienisch", "nl": "Niederländisch", "pt": "Portugiesisch",
         "pl": "Polnisch", "tr": "Türkisch", "sv": "Schwedisch"][code] ?? "Deutsch"
    }

    static func replies(_ c: Conversation, tone: ToneProfile, myName: String, agenda: String, availability: String, memory: String, now: Date = Date(), notes: String = "") -> String {
        let lang = InboxPrompt.replyLanguage(c) ?? (tone.sampleCount > 0 ? tone.language : "de")
        let address = InboxPrompt.address(c, tone: tone)
        let mail = c.channel == .mail
        if !notes.isEmpty {
            let f = frame(c, tone: tone, address: address, lang: lang, myName: myName)
            var r = SmallRequest(kind: .mailNotes, lang: lang, text: notes, greeting: f.greeting, signOff: f.signOff)
            r.mail = .init(kind: .info, formal: address == .sie)
            return r.encoded(String((c.unanswered.last ?? c.messages.last)?.text.prefix(3000) ?? ""))
        }
        // Gruppe: nur das, was an einen selbst geht; alles andere ist Verlauf
        let mine = c.isGroup ? Addressing.forMe(c, myNames: myName.split(separator: " ").map(String.init), now: c.last?.date ?? Date()) : []
        let open = !mine.isEmpty ? mine : c.unanswered.isEmpty ? Array(c.messages.suffix(1)) : mail ? Array(c.unanswered.suffix(1)) : c.unanswered
        let question = open.map(\.promptText).joined(separator: "\n")
        var lines: [String] = []
        let before = c.messages.filter { m in !open.contains { $0.id == m.id } }.suffix(mail ? 3 : 8)
        if !before.isEmpty {
            lines.append(lang == "en" ? "Earlier:" : "Vorher:")
            for m in before {
                let who = m.isFromMe ? (lang == "en" ? "Me" : "Ich") : (m.sender.isEmpty ? c.name : m.sender)
                lines.append("\(who): \(String(m.promptText.replacingOccurrences(of: "\n", with: " ").prefix(mail ? 500 : 180)))")
            }
        }
        // Mails: Kalender nur, wenn nach Zeit gefragt wird. "Feedback bis morgen" bekam sonst freie Termine angeboten.
        let schedule = mail && !asksTime(question) ? ""
            : !availability.isEmpty ? availability : (AssistantText.wantsCalendar(text: question, screen: "") ? agenda : "")
        if !schedule.isEmpty { lines.append((lang == "en" ? "My calendar:\n" : "Mein Kalender:\n") + String(calendar(schedule, lang).prefix(900))) }
        if !memory.isEmpty { lines.append((lang == "en" ? "Known:\n" : "Bekannt:\n") + String(memory.prefix(300))) }
        var style: [String] = []
        if lang == "de", let address { style.append(address == .sie ? "Sie-Form" : "du-Form") }
        if mail, tone.sampleCount >= 3, tone.medianWords <= 35 { style.append(lang == "en" ? "very short, 1 or 2 sentences" : "sehr kurz, 1 bis 2 Sätze") }
        if !mail, tone.sampleCount >= 3 {
            style.append(lang == "en" ? "about \(max(3, tone.medianWords)) words" : "etwa \(max(3, tone.medianWords)) Wörter")
            if tone.lowercaseStart >= 0.7 { style.append(lang == "en" ? "all lowercase" : "alles klein geschrieben") }
        }
        if !style.isEmpty { lines.append((lang == "en" ? "Style: " : "Stil: ") + style.joined(separator: ", ")) }
        let from = open.last.map { $0.sender.isEmpty ? c.name : $0.sender } ?? c.name
        lines.append((lang == "en" ? "Last message, from \(from):\n" : "Letzte Nachricht, von \(from):\n") + String(question.prefix(mail ? 1800 : 600)))
        var r = SmallRequest(kind: mail ? .mailReplies : .chatReplies, lang: lang)
        r.asks = asksSomething(question)
        r.capital = mail || tone.lowercaseStart < 0.4
        // Wer dieser Person auch im Chat mit Anrede und Gruß schreibt (Oma, Vermieter), tut es hier auch
        if !mail, tone.isWith(c.name) != false, tone.sampleCount >= 3 {
            // In der eigenen Schreibweise aus dem Verlauf ("Hallo Oma,", "Liebe Grüße")
            func own(_ pattern: String) -> String? {
                c.ownHistory.reversed().lazy.compactMap { m in m.range(of: pattern, options: [.regularExpression, .caseInsensitive]).map { String(m[$0]) } }.first
            }
            if tone.greetingRate >= 0.5, !tone.greeting.isEmpty {
                r.greeting = (own("^" + NSRegularExpression.escapedPattern(for: tone.greeting) + "[^,.!?\\n]{0,25}(?=[,!])") ?? tone.greeting) + ","
            }
            if tone.signOffRate >= 0.5, !tone.signOff.isEmpty { r.signOff = own(NSRegularExpression.escapedPattern(for: tone.signOff)) ?? tone.signOff }
        }
        if mail {
            let f = frame(c, tone: tone, address: address, lang: lang, myName: myName)
            r.greeting = f.greeting
            r.signOff = f.signOff
            let formal = address == .sie
            r.mail = .init(mail: question, formal: formal)
            r.replies = SmallMail.ready(question, lang: lang, formal: formal, availability: availability, history: c.messages.count > 1, now: now)
        }
        return r.encoded(lines.joined(separator: "\n"))
    }

    /// Sätze mit Zahlen oder Uhrzeiten, die nirgends stehen ("The time is 10 AM"), fliegen raus. Mit Kalender in der
    /// Anfrage sind Uhrzeiten erlaubt; ob sie frei sind, prüft danach `Agenda.conflicts`.
    public static func grounded(_ text: String, known: String) -> String {
        let calendar = known.contains("Mein Kalender:") || known.contains("My calendar:")
        let tokens = NLTokenizer(unit: .sentence)
        tokens.string = text
        return tokens.tokens(for: text.startIndex..<text.endIndex).map { String(text[$0]) }
            .filter { ReplyPrompt.isGrounded($0, known: known, freeTimes: calendar) }
            .joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func asksTime(_ text: String) -> Bool {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        return !words.isDisjoint(with: ["zeit", "wann", "termin", "termine", "treffen", "telefonieren", "sprechen", "call", "meeting", "gespräch", "interview", "passt",
                                        "uhr", "when", "time", "times", "available", "availability", "meet", "chat", "coffee", "kaffee", "verfügbar", "slot", "pm"])
    }

    /// Kalender in der Sprache der Antwort ("Dienstag 2.3. · frei: 9 bis 18 Uhr" in einer englischen Mail wird sonst abgeschrieben).
    static func calendar(_ s: String, _ lang: String) -> String {
        var out = compactAgenda(s)
        guard lang == "en" else { return out }
        for (de, en) in [("Kalender-Antwort auf die Frage (so entscheiden)", "Answer from the calendar"), ("Verfügbarkeit an den genannten Tagen", "Availability"),
                         ("Arbeitszeit", "working hours"), ("den ganzen Tag frei", "free all day"), ("keine freie Zeit", "no free time"), ("keine Termine", "no appointments"),
                         ("belegt durch", "busy:"), ("belegt", "busy"), ("frei", "free"), ("ganztägig", "all day"), (" Uhr", ""), (" bis ", " to "), ("Heute", "Today"), ("Morgen", "Tomorrow"),
                         ("Montag", "Monday"), ("Dienstag", "Tuesday"), ("Mittwoch", "Wednesday"), ("Donnerstag", "Thursday"), ("Freitag", "Friday"),
                         ("Samstag", "Saturday"), ("Sonntag", "Sunday")] { out = out.replacingOccurrences(of: de, with: en) }
        return out
    }

    /// Chatantwort mit der Anrede und dem Gruß, die diese Person hier immer benutzt, in einer Zeile.
    public static func chatText(_ text: String, _ r: SmallRequest) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.capital, r.greeting.isEmpty { t = t.prefix(1).uppercased() + t.dropFirst() }
        if !r.greeting.isEmpty, !ToneSignals.hasGreeting(t) { t = r.greeting + " " + t }
        if !r.signOff.isEmpty, !ToneSignals.hasSignOff(t) {
            if let l = t.last, l.isLetter || l.isNumber { t += "." }
            t += " " + r.signOff
        }
        return t
    }

    /// Mail im Textfeld: Die Anrede steht schon da.
    static func mailField(before: String, original: String, availability: String, agenda: String, memory: String, name: String, single: Bool) -> String {
        let own = InboxPrompt.ownPart(original)
        let lang = TranslatePrompt.source(of: before.count > 40 ? before : own, context: "") ?? "de"
        let formal = ToneSignals.address(before + " " + own) == .sie || before.lowercased().contains("geehrte")
        var lines: [String] = []
        let schedule = [availability, agenda].filter { !$0.isEmpty }.joined(separator: "\n")
        if !schedule.isEmpty, asksTime(own) { lines.append((lang == "en" ? "My calendar:\n" : "Mein Kalender:\n") + String(calendar(schedule, lang).prefix(1000))) }
        if !memory.isEmpty { lines.append((lang == "en" ? "Known:\n" : "Bekannt:\n") + String(memory.prefix(400))) }
        if lang == "de" { lines.append("Stil: " + (formal ? "Sie-Form" : "du-Form")) }
        lines.append((lang == "en" ? "Mail to answer:\n" : "Mail, auf die du antwortest:\n") + String(own.prefix(1800)))
        var r = SmallRequest(kind: single ? .mailBody : .mailReplies, lang: lang, signOff: signOff(lang: lang, formal: formal, name: name))
        if !single {
            r.mail = .init(mail: own, formal: formal)
            r.replies = SmallMail.ready(own, lang: lang, formal: formal, availability: availability)
        }
        return r.encoded(lines.joined(separator: "\n"))
    }

    static func chatField(screen: String, last: String, agenda: String, memory: String) -> String {
        let lang = TranslatePrompt.source(of: last.count > 12 ? last : tail(screen, 300), context: "") ?? "de"
        var lines: [String] = []
        if !agenda.isEmpty { lines.append("Kalender:\n" + String(agenda.prefix(1000))) }
        if !memory.isEmpty { lines.append("Bekannt:\n" + String(memory.prefix(300))) }
        lines.append("Chat:\n" + tail(screen, 700))
        lines.append("Letzte Nachricht: \(String(last.prefix(400)))\nAntwort:")
        return SmallRequest(kind: .chatReply, lang: lang).encoded(lines.joined(separator: "\n"))
    }

    // MARK: Anrede und Gruß

    /// Anrede und Grußformel so, wie die Person diesem Menschen zuletzt geschrieben hat; sonst passend zur Förmlichkeit.
    public static func frame(_ c: Conversation, tone: ToneProfile, address: ToneProfile.Address?, lang: String, myName: String)
    -> (greeting: String, signOff: String) {
        let first = c.name.contains("@") ? "" : displayFirst(c.name)
        let formal = address == .sie
        // Schreibt dieser Person immer ohne Anrede und Gruß: dabei bleiben
        if tone.isWith(c.name) != false, tone.sampleCount >= 3, tone.greetingRate < 0.2, tone.signOffRate < 0.2 { return ("", "") }
        if tone.isWith(c.name) != false, let own = c.ownHistory.last(where: { $0.contains("\n") }),
           TranslatePrompt.source(of: own, context: "") == lang {
            let lines = own.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let g = lines.first, g.hasSuffix(","), g.count <= 60, let n = ToneSignals.nameTokens(c.name).last,
               ToneSignals.nameTokens(g).contains(where: { ToneSignals.nameTokens(c.name).contains($0) }) || g.lowercased().contains(n) {
                // Grußformel: die letzten ein bis drei kurzen Zeilen
                let end = lines.suffix(3)
                if let i = end.firstIndex(where: { l in ToneProfile.signOffs.contains { l.lowercased().hasPrefix($0) } }) {
                    return (g, end[i...].joined(separator: "\n"))
                }
                return (g, tone.signOffRate < 0.15 && tone.sampleCount >= 3 ? "" : signOff(lang: lang, formal: formal, name: myName))
            }
        }
        let greeting: String
        if lang == "en" {
            let casual = c.unanswered.contains { casualEnglish($0.text) }
            greeting = first.isEmpty ? "Hello," : casual ? "Hi \(first)," : "Dear \(c.name),"
            return (greeting, signOff(lang: lang, formal: !casual, name: myName))
        }
        guard lang == "de" else { return ("", "") }
        greeting = first.isEmpty ? "Hallo," : formal ? "Guten Tag \(formalName(c.name))," : "Hallo \(first),"
        return (greeting, signOff(lang: lang, formal: formal, name: myName))
    }

    /// "Dr. Jonas Reuter" → "Dr. Reuter"; ohne Titel bleibt der volle Name (Frau oder Herr ist nicht bekannt).
    static func formalName(_ name: String) -> String {
        let parts = name.split(separator: " ").map(String.init)
        let titles = parts.prefix { $0.hasSuffix(".") && $0.count >= 3 }
        guard !titles.isEmpty, let last = parts.last, parts.count > titles.count else { return name }
        return (titles + [last]).joined(separator: " ")
    }

    /// "Hi Alex, …" oder "Cheers" am Ende: Vorname und "Best," statt "Dear …".
    static func casualEnglish(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["hi", "hey", "hello"].contains { t.hasPrefix($0 + " ") || t.hasPrefix($0 + ",") } || t.contains("\ncheers") || t.contains("\nthanks")
    }

    static func displayFirst(_ name: String) -> String {
        // "Keller, Petra" -> "Petra"
        if let comma = name.firstIndex(of: ",") {
            return name[name.index(after: comma)...].split(separator: " ").first.map(String.init) ?? ""
        }
        return name.split(separator: " ").first { !$0.hasSuffix(".") }.map(String.init) ?? ""
    }

    static func signOff(lang: String, formal: Bool, name: String) -> String {
        let first = name.split(separator: " ").first.map(String.init) ?? name
        switch lang {
        case "de": return (formal ? "Mit freundlichen Grüßen\n" : "Viele Grüße\n") + (formal ? name : first)
        case "en": return (formal ? "Best regards,\n" : "Best,\n") + (formal ? name : first)
        default: return first
        }
    }

    /// Nach "Hallo Lena," geht es im Deutschen klein weiter. Nur Wörter, die sicher weder Nomen noch "Sie" sind.
    static func lowercasedStart(_ text: String) -> String {
        let word = String(text.prefix { $0.isLetter })
        guard let first = word.first, first.isUppercase, small.contains(word.lowercased()) else { return text }
        return first.lowercased() + text.dropFirst()
    }
    static let small: Set<String> = [
        "ich", "wir", "das", "die", "der", "den", "dem", "ein", "eine", "einen", "es", "ja", "nein", "vielen", "danke", "gerne", "gern", "leider",
        "kann", "kannst", "können", "könnten", "könntest", "könnte", "hast", "haben", "wann", "wie", "was", "wo", "welche", "welcher", "welches",
        "bis", "am", "im", "in", "für", "zu", "zum", "zur", "natürlich", "klar", "passt", "mein", "meine", "unser", "unsere", "anbei", "soll", "sollen",
        "brauchst", "brauchen", "gibt", "ist", "sind", "bin", "sorry", "entschuldige", "bitte", "wäre", "würde", "dann", "noch", "mir", "morgen", "heute",
        "da", "mach", "oh", "kein", "schade", "super", "perfekt", "alles", "bei", "wegen", "daran", "davon", "sollte", "freut", "gute", "weiß",
        "schicke", "schick", "mache", "bringe", "komme", "nehme", "habe", "hab", "hätte", "werde", "melde", "bräuchte", "brauche",
    ]

    /// Anrede davor, Gruß dahinter; hat das Modell trotzdem selbst welche geschrieben, nicht doppelt.
    public static func framed(_ body: String, greeting: String, signOff: String, lang: String = "") -> String {
        var lines = body.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        func isGreeting(_ l: String) -> Bool {
            let t = l.trimmingCharacters(in: .whitespaces).lowercased()
            return t.count <= 60 && (t.hasSuffix(",") || t.hasSuffix("!")) && ToneProfile.greetings.contains { t.hasPrefix($0 + " ") || t == $0 + "," }
        }
        if let f = lines.first, isGreeting(f) { lines.removeFirst() }
        while let l = lines.last?.trimmingCharacters(in: .whitespaces), lines.count > 1 {
            let t = l.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let isName = !signOff.isEmpty && signOff.lowercased().hasSuffix(t) && !t.isEmpty
            guard l.isEmpty || isName || ToneProfile.signOffs.contains(t) else { break }
            lines.removeLast()
        }
        var text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if lang == "de", greeting.hasSuffix(",") { text = lowercasedStart(text) }
        return [greeting, text, signOff].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Die nächsten Tage fertig gerechnet: Wochentage in Daten umzurechnen kann das kleine Modell nicht zuverlässig.
    public static func dates(now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEEE yyyy-MM-dd"
        let names = [0: "heute", 1: "morgen", 2: "übermorgen"]
        return "Daten: " + (0..<8).map { i in
            (names[i].map { $0 + " = " } ?? "") + df.string(from: now.addingTimeInterval(Double(i) * 86400))
        }.joined(separator: ", ")
    }

    // MARK: Übrige Aufgaben (Anfrage wie bei den großen Modellen, nur die Anweisung ist kurz)

    /// Neue Nachricht als einfacher Text ("Betreff: …" in der ersten Zeile). Mit JSON-Schema schrieb das Modell nach dem
    /// Ende des Textes weiter, bis zur Längengrenze (11 s).
    public static func composed(_ raw: String) -> [String: String] {
        var lines = raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        var subject = ""
        if let f = lines.first, let r = f.range(of: #"^\**(Betreff|Subject):\**\s*"#, options: [.regularExpression, .caseInsensitive]) {
            subject = String(f[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " *"))
            lines.removeFirst()
        }
        return ["subject": subject, "text": lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// Eigene, flachere Schemas: verschachtelte Listen mit elf freiwilligen Feldern hat das kleine Modell nicht geschafft.
    public static let replySchema: [String: Any] = [
        "type": "object",
        "properties": ["replies": ["type": "array", "minItems": 3, "maxItems": 3, "items": [
            "type": "object", "properties": ["label": ["type": "string"], "text": ["type": "string"]], "required": ["label", "text"],
        ]]],
        "required": ["replies"],
    ]
    /// Schema for `reactions`.
    public static let kindSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "kind": ["type": "string", "enum": ["question", "good news", "bad news", "other"]], "about": ["type": "string"],
            "replies": ["type": "array", "minItems": 3, "maxItems": 3, "items": [
                "type": "object", "properties": ["label": ["type": "string"], "text": ["type": "string"]], "required": ["label", "text"],
            ]],
        ],
        "required": ["kind", "about", "replies"],
    ]
    /// Schema for `answers`.
    public static let askSchema: [String: Any] = [
        "type": "object",
        "properties": ["asks": ["type": "string"], "replies": ["type": "array", "minItems": 3, "maxItems": 3, "items": [
            "type": "object", "properties": ["label": ["type": "string"], "text": ["type": "string"]], "required": ["label", "text"],
        ]]],
        "required": ["asks", "replies"],
    ]

    public static let schemas: [String: [String: Any]] = [
        AssistantChat.system: [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["answer"] + AssistantChat.smallActions],
                "title": ["type": "string"], "date": ["type": "string"], "start": ["type": "string"], "location": ["type": "string"],
                "items": ["type": "array", "items": ["type": "string"]], "numbers": ["type": "array", "items": ["type": "integer"]],
                "query": ["type": "string"], "day": ["type": "integer"], "reply": ["type": "string"],
            ],
            "required": ["action", "title", "date", "start", "items", "query", "reply"],
        ],
    ]

    public static let compact: [String: String] = [
        AppointmentPrompt.system: """
        Finde Termine, die beide Seiten fest ausgemacht haben: Tag und Uhrzeit stehen im Text, und die andere Seite hat zugesagt. \
        Eine Einladung mit Tag, Uhrzeit und Video-Link zählt auch. Keine bloßen \
        Vorschläge, keine Absagen, keine Fristen, nichts Vergangenes.
        title: zwei bis fünf Wörter, worum es im Text geht und mit wem. date: JJJJ-MM-TT, "morgen" und Wochentage ab dem \
        Datum der Nachricht. start und end: HH:MM, end leer, wenn nicht genannt. location: Ort oder Link, sonst leer. \
        quote: der Satz mit der Zusage, wörtlich aus dem Text. Meistens gibt es keinen festen Termin: dann leere Liste.
        """,
        QuestionPrompt.system: """
        Beantworte die Frage nur mit den Fundstellen. answerable ist true, wenn eine Fundstelle die Antwort wirklich \
        enthält, sonst false. answer: kurz, nur die Antwort selbst (Datum mit Uhrzeit, Link, Zahl, Name), in der Sprache der \
        Frage. source: die ID in eckigen Klammern. note: ein kurzer Satz, wo es steht. Erfinde nichts.
        """,
        AssistantChat.system: """
        Du bist die Assistentin einer Person in WhatsApp. Wähle für ihre neue Nachricht genau eine Aktion (action):
        - add_event: sie will etwas im Kalender eingetragen haben ("Trag Zahnarzt am Montag um 9 ein"). title kurz, date \
        JJJJ-MM-TT aus der Datenliste, start HH:MM. Mittag ist 12:00, Nachmittag 15:00, Abend 19:00.
        - add_todo: Notiz, Aufgabe, Einkauf, "schreib auf die Liste" ("Brot kaufen und Oma anrufen"): jeder Punkt einzeln in items.
        - done_todo: etwas aus der To-do-Liste ist erledigt, numbers sind die Nummern. show_todos: sie will die Liste sehen.
        - lookup: Frage nach ihren Terminen, Mails, Links, Dateien, Chats ("Wann ist der Zahnarzt?"), query ist die Suche.
        - unanswered: wer wartet auf Antwort. meetings: alle Termine heute (day 0) oder morgen (day 1).
        - answer: alles andere, zum Beispiel übersetzen, formulieren, erklären. Nur dann eine kurze Antwort in reply.
        """,
        ComposePrompt.system: """
        Schreibe eine fertige Nachricht für "Name der Person" an den Empfänger zu genau diesem Anliegen. Nur das Anliegen, \
        2 bis 4 kurze Sätze, keine erfundenen Zeiten, Gründe oder Fakten. Du oder Sie wie im Ton-Profil, sonst Sie bei \
        Unbekannten. Mail: die erste Zeile ist "Betreff: " mit einem kurzen Betreff, dann die Anrede mit dem Namen des Empfängers ("Hallo" und Vorname, bei Sie "Guten Tag Frau" oder "Guten Tag Herr" und Nachname, danach ein Komma), Leerzeile, Text, Leerzeile, \
        Gruß, Name. Chat: nur der Text, ohne Betreff, Anrede und Gruß. Kein JSON.
        """,
        MeetingPrompt.system: """
        Bereite die Person auf den Termin vor, auf Deutsch und kurz. Nur Fakten aus Termin und Fundstellen.
        summary: 2 Sätze, worum es geht. status: 1 bis 3 Punkte zum letzten Stand. open: 0 bis 3 offene Punkte. topics: 2 bis 4 \
        Themen zum Ansprechen. questions: 2 bis 4 Fragen an die anderen. source: die ID der Fundstelle, sonst leer.
        """,
    ]
}
