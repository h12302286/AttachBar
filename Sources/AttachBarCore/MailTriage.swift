import Foundation

/// Welche Mails wirklich eine Antwort brauchen, und auf welche eigenen Mails noch eine Antwort fehlt.
public enum MailTriage {
    static func has(_ p: String, _ s: String) -> Bool { s.range(of: "(?i)" + p, options: .regularExpression) != nil }

    /// Rundmail oder automatische Mail, erkennbar am Text (Abmeldelink, "bitte nicht antworten").
    public static func isBulk(_ text: String) -> Bool {
        has(#"\bunsubscribe\b|newsletter (abbestellen|abmelden)|abmeldelink|keine (weiteren )?(e-?mails|newsletter) mehr (erhalten|bekommen)|manage (your )?(email )?preferences|view (this email )?in (your )?browser|im browser (ansehen|anzeigen|öffnen)"#, text)
            || has(#"(diese|dies ist eine) (e-?mail|nachricht)?\s*(wurde )?(automatisch|maschinell) (erstellt|generiert|versendet|erzeugte)|(this is an |this )automat(ed|ically generated) (e-?mail|message)|bitte (antworten sie nicht|nicht) auf diese (e-?mail|nachricht)|(do not|don't) reply to this"#, text)
    }

    /// Allgemeine Postfächer (info@, office@): oft Werbung, manchmal aber ein echter Mensch mit einer Frage.
    public static func isSharedMailbox(_ sender: String) -> Bool {
        let box = sender.lowercased().split(separator: "@").first.map(String.init) ?? ""
        return ["info", "news", "hello", "hallo", "office", "team", "marketing", "events", "kontakt", "contact"].contains(box)
    }

    /// Will die Mail etwas von einem (Frage, Bitte, Einladung, "gib Bescheid")? Reine Infos und Danksagungen nicht.
    /// In anderen Sprachen als Deutsch und Englisch zählt im Zweifel ja.
    public static func asks(_ text: String) -> Bool {
        let body = SmallMail.body(text)
        guard !body.isEmpty else { return false }
        if SmallMail.kind(body) != .info { return true }
        // Auch im Schluss ("Freue mich auf deine Rückmeldung"), den `body` als Floskel weglässt
        if has(#"\b(gib|geben sie|gebt) (mir |uns )?(bitte |kurz |gern |gerne )*bescheid|\bmeld(e|en|et) (dich|sie sich|euch)\b(?!.{0,20}\b(gern|gerne|jederzeit|bei fragen)\b)|\b(rückmeldung|rückantwort|deine antwort|ihre antwort|feedback) (bis|wäre|würde|von dir|von ihnen)|(freue|freuen) (mich|uns) (auf|über) (deine|ihre|eure|eine) (kurze |baldige )?(rückmeldung|antwort)|\b(ich brauche|wir brauchen|benötige|benötigen) (noch|von)\b|\bwarte(n)? (noch )?auf\b"#, text) { return true }
        if has(#"\blet (me|us) know\b(?!,? if you have any (other |further )?questions)|\blooking forward to (hearing|your (reply|response|thoughts|feedback))|\b(i|we) (still )?need\b|\bget back to (me|us)\b|\bwaiting for your\b"#, text) { return true }
        if let l = InboxPrompt.language(of: body), !["de", "en"].contains(l) { return true }
        return false
    }

    /// Unterhaltung mit einer Mail, die nur informiert.
    public static func isJustInfo(_ c: Conversation) -> Bool {
        c.channel == .mail && !c.unanswered.isEmpty && !c.unanswered.contains { asks($0.text) }
    }

    /// Nur in CC, aber im Text direkt angesprochen und gefragt ("@Alex, kannst du das übernehmen?").
    public static func addressesMe(_ text: String, myName: String) -> Bool {
        guard let first = myName.split(separator: " ").first.map(String.init), first.count >= 3, asks(text) else { return false }
        let n = NSRegularExpression.escapedPattern(for: first)
        return has("(^|\\n|[.!?]\\s+|@|\\bund |\\band )" + n + "\\b\\s*[,:]|@" + n + "\\b", text)
    }

    /// Soll diese eingegangene Mail in die Liste? `direct`: im An-Feld. `known`: man hat der Person schon geschrieben.
    public static func wanted(sender: String, subject: String, text: String, raw: String = "", direct: Bool, focused: Bool = true,
                              known: Bool, myName: String) -> Bool {
        if MailBody.isAutomated(sender: sender, subject: subject) || (!known && (isBulk(text) || isBulk(raw))) { return false }
        if isSharedMailbox(sender), !known, !asks(text) { return false }
        if !direct, !addressesMe(text, myName: myName) { return false }
        // Outlook hat sie unter "Sonstige" einsortiert: nur zeigen, wenn man sich kennt und sie etwas will
        return focused || (known && asks(text))
    }
}

/// Eigene Mails mit einer Frage, auf die nach einigen Tagen noch niemand geantwortet hat.
public enum FollowUp {
    public static let prefix = "followup|"

    public struct Sent: Sendable {
        public var id: String, thread: String, subject: String, text: String, account: String
        public var to: [(name: String, email: String)]
        public var date: Date
        public init(id: String, thread: String, subject: String, text: String, account: String, to: [(name: String, email: String)], date: Date) {
            self.id = id; self.thread = thread; self.subject = subject; self.text = text; self.account = account; self.to = to; self.date = date
        }
    }
    public struct Received: Sendable {
        public var thread: String, from: String, date: Date
        public init(thread: String, from: String, date: Date) { self.thread = thread; self.from = from; self.date = date }
    }

    /// Frühestens nach drei Tagen, höchstens drei Wochen alt. Lieber eine zu wenig als eine peinliche Nachfrage:
    /// Hat die Person danach irgendetwas geschrieben, auch in einem anderen Verlauf, gilt die Mail als beantwortet.
    public static func open(_ sent: [Sent], received: [Received], mine: Set<String>, now: Date = Date(),
                            after: TimeInterval = 3 * 86400, until: TimeInterval = 21 * 86400) -> [Sent] {
        var newest: [String: Sent] = [:]
        for s in sent where (newest[s.thread]?.date ?? .distantPast) < s.date { newest[s.thread] = s }
        var seen = Set<String>()
        return newest.values.sorted { $0.date > $1.date }.filter { s in
            let age = now.timeIntervalSince(s.date)
            guard age >= after, age <= until else { return false }
            let people = s.to.map { $0.email.lowercased() }.filter { !mine.contains($0) }
            guard !people.isEmpty, people.count <= 3, !people.contains(where: { MailBody.isAutomated(sender: $0, subject: s.subject) }),
                  !MailBody.isAutomated(sender: "", subject: s.subject), asks(s.text) else { return false }
            guard !received.contains(where: { $0.date > s.date && ($0.thread == s.thread || people.contains($0.from.lowercased())) }) else { return false }
            // Mehrere offene Mails an dieselbe Person: nur die neueste
            return seen.insert(people.sorted().joined(separator: ",")).inserted
        }
    }

    /// Eine eigene Frage oder Bitte, auf die man eine Antwort erwartet ("Danke, können wir so machen!" ist keine).
    static func asks(_ text: String) -> Bool {
        let own = SmallMail.body(InboxPrompt.ownPart(text))
        if own.contains("?") { return true }
        return MailTriage.has(#"\b(kannst du|könntest du|können sie|könnten sie|gib mir bitte|geben sie mir bitte|bitte (schick|sende|prüf|schau)|let me know|could you|can you|please (send|check|review|share|confirm))\b|\b(freue|freuen) (mich|uns) (auf|über) (deine|ihre|eure) (rückmeldung|antwort)"#, text)
    }

    public static func conversation(_ s: Sent, source: String, own: [String], general: Bool) -> Conversation {
        let first = s.to.first ?? ("", "")
        var c = Conversation(channel: .mail, chatID: prefix + source + "|" + s.id, name: first.name.isEmpty ? first.email : first.name, isGroup: false,
                             handle: first.email, messages: [InboxMessage(id: s.id, sender: "", text: s.text, date: s.date, isFromMe: true)],
                             ownHistory: own, subject: s.subject, account: s.account, others: s.to.dropFirst().map(\.email))
        c.historyIsGeneral = general
        return c
    }

    static func weekday(_ d: Date, _ lang: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: lang == "en" ? "en_US" : "de_DE")
        f.dateFormat = lang == "en" ? "EEEE, MMMM d" : "EEEE, d. MMMM"
        return f.string(from: d)
    }

    static func topic(_ subject: String) -> String {
        var t = subject.trimmingCharacters(in: .whitespaces)
        while let r = t.range(of: #"^(re|aw|wg|fw|fwd|antw)\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) { t.removeSubrange(r) }
        return t
    }

    /// Freundliche Nachfragen ohne Modell: kurz, ohne Vorwurf, mit Bezug auf die Mail.
    public static func replies(_ c: Conversation, tone: ToneProfile, myName: String) -> [InboxPrompt.Suggestion] {
        guard let mail = c.messages.last else { return [] }
        let lang = InboxPrompt.language(of: mail.text) ?? "de"
        guard ["de", "en"].contains(lang) else { return [] }
        let formal = ToneSignals.address(mail.text) == .sie
        let f = SmallPrompt.frame(c, tone: tone, address: formal ? .sie : .du, lang: lang, myName: myName)
        let day = weekday(mail.date, lang), t = topic(c.subject)
        let list: [(String, String)]
        if lang == "en" {
            let about = t.isEmpty ? "my mail from \(day)" : "my mail about \"\(t)\" from \(day)"
            list = [("Quick nudge", "just checking in on \(about). Did you get a chance to look at it?"),
                    ("No pressure", "I know you are probably busy, so just a quick reminder of \(about). A short answer is enough for me."),
                    ("Offer a call", "I wanted to follow up on \(about). If it is easier, we can also talk about it on a quick call.")]
        } else {
            let about = t.isEmpty ? "meiner Mail vom \(day)" : "meiner Mail „\(t)“ vom \(day)"
            list = formal
                ? [("Kurz nachfragen", "ich wollte kurz nachfragen, was aus \(about) geworden ist. Konnten Sie schon einen Blick darauf werfen?"),
                   ("Ohne Druck", "eine kurze Erinnerung an \(about.replacingOccurrences(of: "meiner Mail", with: "meine Mail")). Eine knappe Antwort reicht mir völlig."),
                   ("Anruf anbieten", "ich melde mich noch einmal wegen \(about). Wenn es einfacher ist, können wir auch kurz telefonieren.")]
                : [("Kurz nachfragen", "ich wollte kurz nachfragen, was aus \(about) geworden ist. Hattest du schon Zeit, draufzuschauen?"),
                   ("Ohne Druck", "kleine Erinnerung an \(about.replacingOccurrences(of: "meiner Mail", with: "meine Mail")). Eine kurze Antwort reicht mir völlig."),
                   ("Anruf anbieten", "ich melde mich noch mal wegen \(about). Wenn es einfacher ist, können wir auch kurz telefonieren.")]
        }
        return list.map { l, b in
            let start = f.greeting.isEmpty || lang == "en" ? b.prefix(1).uppercased() + b.dropFirst() : b
            return .init(label: l, text: SmallPrompt.framed(start, greeting: f.greeting, signOff: f.signOff, lang: lang))
        }
    }

    /// Zusatz für die großen Modelle (statt "Schlage drei Antworten … vor").
    static func task(_ c: Conversation) -> String {
        """
        \(c.name) hat auf die letzte eigene Mail oben noch nicht geantwortet. Schreibe drei kurze, freundliche Nachfragen dazu \
        (1 bis 3 Sätze plus Anrede und Gruß): sag konkret, worum es ging und was noch offen ist, ohne Vorwurf und ohne die \
        ganze Mail zu wiederholen. Nichts Neues erfinden, keine Fristen, die dort nicht stehen. Sprache wie in der eigenen Mail.
        """
    }
}

public extension Conversation {
    /// Eigene Mail ohne Antwort (Liste "Waiting for them"), keine eingegangene.
    var isFollowUp: Bool { chatID.hasPrefix(FollowUp.prefix) }
}

/// Aus Stichworten ("ja passt, aber erst ab 15 uhr") die fertige Antwortmail machen.
public enum MailNotes {
    /// Was schon im Feld steht: eine getippte Anrede und die Stichworte darunter.
    public static func split(_ before: String) -> (greeting: String, notes: String) {
        var lines = before.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        guard let f = lines.first?.trimmingCharacters(in: .whitespaces), lines.count > 1, f.count <= 60, f.hasSuffix(",") || f.hasSuffix("!"),
              ToneSignals.hasGreeting(f) else { return ("", lines.joined(separator: "\n")) }
        lines.removeFirst()
        return (f, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Genug, um daraus eine Mail zu machen? ("ja" reicht, ein einzelner Buchstabe nicht.)
    public static func usable(_ notes: String) -> Bool {
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.count >= 2 && n.count <= 2500 && n.contains(where: \.isLetter)
    }

    public static let system = """
    Eine Person beantwortet eine Mail und hat nur Stichworte getippt. Du machst daraus ihre fertige Antwortmail, so wie \
    sie selbst sie schreiben würde.

    1. Alles aus den Stichworten muss vorkommen, mit genau derselben Bedeutung: Zusage bleibt Zusage, Absage bleibt Absage, \
    Zeiten, Zahlen und Namen unverändert. Nichts dazuerfinden: keine Gründe, Termine, Versprechen oder Fragen, die weder in \
    den Stichworten noch im Verlauf stehen.
    2. Die Stichworte sind Notizen an dich, kein Text zum Abschreiben: "frag ob er die folien hat" wird "Hast du die Folien?". \
    Steht darin, wie die Mail sein soll ("kurz", "auf Englisch", "freundlich absagen"), halte dich daran.
    3. Nutze den Verlauf, um die Sache beim Namen zu nennen ("ja passt" auf die Frage nach Dienstag 14 Uhr -> "Dienstag um \
    14 Uhr passt mir gut."). Andere offene Fragen der Mail, zu denen nichts in den Stichworten steht, nicht selbst beantworten.
    4. Ton, Anrede (du/Sie), Länge, Begrüßung und Gruß wie im Ton-Profil und in den echten Mails. Sprache der Mail, auf die \
    geantwortet wird, auch wenn die Stichworte in einer anderen Sprache sind. Vollständig mit Anrede, Gruß und Name, \
    Zeilenumbrüche mit \\n.
    5. Zwei Fassungen: zuerst die natürliche ("Fertig"), dann eine noch knappere ("Kürzer"). Kein Markdown.
    \(Humanize.rules)
    Antworte nur mit JSON: {"replies":[{"label":"Fertig","text":"…"},{"label":"Kürzer","text":"…"}]}
    """

    static func task(_ notes: String, _ c: Conversation, draft: String) -> String {
        var out = ""
        if !draft.isEmpty {
            out = "Bisheriger Entwurf (die Stichworte können ihn auch nur ändern wollen, zum Beispiel \"kürzer\"):\n<<<\(draft.prefix(2500))>>>\n"
        }
        return out + "Stichworte der Person für ihre Antwort an \(c.name):\n<<<\(notes)>>>\nSchreibe daraus die fertige Mail."
    }

    // MARK: Kleines Modell

    /// "ja passt, erst ab 15 uhr, frag ob online geht" -> einzelne Punkte. Kommas in Zahlen ("2,5") trennen nicht.
    static func parts(_ notes: String, formal: Bool = false) -> [String] {
        // "frag ob er …" meint die Person, an die geschrieben wird
        var n = notes.replacingOccurrences(of: #"(?i)\b(frag\w*)( ihn| ihr| ihm)?,? ob er\b"#, with: formal ? "$1 ob Sie" : "$1 ob du", options: .regularExpression)
        // "frag wann sie es abholen will": Das Verb in der Einzahl zeigt, dass eine Person gemeint ist und nicht "die Folien"
        n = n.replacingOccurrences(of: #"(?i)\b(frag\w*)( ihn| ihr| ihm| sie)?,? (ob|wann|wie|wo|was|warum) (er|sie)\b(?=[^,;\n]*\b(will|kann|hat|ist|braucht|möchte|mag|kommt|schafft|weiß)\s*([,;\n]|$))"#,
                                   with: formal ? "$1 $3 Sie" : "$1 $3 du", options: .regularExpression)
        n = n.replacingOccurrences(of: #"(?i)\bask( him| her| them)?,? (if|whether) (he|she|they)\b"#, with: "ask $2 you", options: .regularExpression)
        return n.replacingOccurrences(of: #",\s+|\s*;\s*|\n+"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// `mail`: worauf geantwortet wird, damit "ist überwiesen" weiß, dass es um die Rechnung geht.
    public static func prompt(_ notes: String, mail: String, lang: String, formal: Bool = false) -> String {
        let list = parts(notes, formal: formal).map { "- " + $0 }.joined(separator: "\n")
        let about = SmallMail.body(mail).replacingOccurrences(of: "\n", with: " ").prefix(500)
        return lang == "en" ? (about.isEmpty ? "" : "Their mail: \(about)\n") + "My notes:\n\(list)\nMy reply:"
            : (about.isEmpty ? "" : "Mail an mich: \(about)\n") + "Meine Notizen:\n\(list)\nMeine Antwort:"
    }

    static func instructions(_ lang: String, formal: Bool) -> String {
        if lang == "en" {
            return """
            I answer a mail and only jotted down notes. Write my reply from them, in natural English, the way a friendly person quickly types it. \
            Every note becomes part of the reply, with its exact meaning, times, numbers and names. "ask if …" becomes a question to them. Say nothing \
            that is not in my notes. Only the text, no greeting, no sign-off.

            Their mail: Could you send me the report by Monday?
            My notes:
            - yes
            - but tuesday is better
            - ask if pdf is ok
            My reply: Sure, but Tuesday would work better for me. Is a PDF okay for you?

            Their mail: Do you want to join the panel in May?
            My notes:
            - sounds great but no time in may
            My reply: That sounds great, but unfortunately I don't have time in May.
            """
        }
        let f = formal
        return """
        Ich beantworte eine Mail und habe nur Notizen gemacht. Schreibe daraus meine Antwort, in natürlichem \(SmallPrompt.german(lang)), so wie ein \
        freundlicher Mensch schnell tippt, \(f ? "in der Sie-Form" : "mit du"). Jede Notiz kommt darin vor, mit genau ihrer Bedeutung, ihren Zeiten, Zahlen \
        und Namen. "frag ob …" wird eine Frage an \(f ? "Sie" : "dich"). Sag nichts, was nicht in meinen Notizen steht. Nur der Text, keine Anrede, kein Gruß.

        Mail an mich: \(f ? "Könnten Sie mir den Bericht bis Montag schicken?" : "Kannst du mir den Bericht bis Montag schicken?")
        Meine Notizen:
        - ja
        - aber dienstag ist besser
        - frag ob pdf reicht
        Meine Antwort: Mache ich gern, aber Dienstag wäre mir lieber. Reicht \(f ? "Ihnen" : "dir") der Bericht als PDF?

        Mail an mich: \(f ? "Möchten Sie im Mai beim Podium dabei sein?" : "Magst du im Mai beim Podium dabei sein?")
        Meine Notizen:
        - klingt super aber im mai keine zeit
        Meine Antwort: Das klingt super, aber im Mai habe ich leider keine Zeit.

        Mail an mich: \(f ? "Haben Sie den Schlüssel schon abgegeben?" : "Hast du den Schlüssel schon abgegeben?")
        Meine Notizen:
        - liegt seit montag bei frau brandt
        Meine Antwort: Der Schlüssel liegt seit Montag bei Frau Brandt.
        """
    }

    static func numbers(_ s: String) -> Set<String> {
        Set(s.split { !$0.isNumber }.map { String($0.drop { $0 == "0" }) }.filter { !$0.isEmpty })
    }
    static let borrowed = ["bericht", "report", "podium", "panel", "schlüssel", "pdf", "brandt"]
    static let negations = #"\b(nicht|kein|keine|keinen|keinem|nein|leider|absagen|not|no|can't|cannot|don't|won't|unfortunately|decline)\b"#

    /// Steht alles Wichtige aus den Notizen drin und nichts Erfundenes? Zahlen in beide Richtungen, Verneinung bleibt erhalten.
    public static func isFaithful(_ text: String, notes: String, mail: String) -> Bool {
        let n = numbers(notes), t = numbers(text)
        guard n.isSubset(of: t), t.isSubset(of: n.union(numbers(mail))) else { return false }
        // Eine Frage, um die niemand gebeten hat, oder eine abgeschriebene Anweisung ("ich frage, ob …")
        // Wort aus den Beispielen in der Anweisung, das hier nichts zu suchen hat ("Der Schlüssel ist überwiesen")
        let source = (notes + " " + mail).lowercased(), lower = text.lowercased()
        if borrowed.contains(where: { lower.contains($0) && !source.contains($0) }) { return false }
        let asks = notes.contains("?") || MailTriage.has(#"\b(frag\w*|ob|ask|if|whether|wann|wie|wo|was|wer|when|where|who|how|what|kann|kannst|können|could|can)\b"#, notes)
        if !asks {
            // Aus den Notizen eine Frage zu machen ist in Ordnung ("lieber Mittwoch" -> "Passt Mittwoch?"), eine neue nicht
            let own = Set(notes.lowercased().split { !$0.isLetter }.filter { $0.count >= 4 }.map { $0.prefix(5) })
            for q in SmallMail.sentences(text) where q.hasSuffix("?") {
                if own.isDisjoint(with: q.lowercased().split { !$0.isLetter }.map { $0.prefix(5) }) { return false }
            }
        }
        if MailTriage.has(#"\b(ich )?frag(e|t)?,? (sie |dich |ihn )?(nach|ob)\b|\bask (if|whether|him|her|them)\b|\b(meine|my) (notizen|notes)\b"#, text) { return false }
        // "ask if …" muss auch als Frage ankommen
        if MailTriage.has(#"\b(frag|frage|ask)\b"#, notes), !text.contains("?") { return false }
        return !(MailTriage.has(negations, notes) && !MailTriage.has(negations, text))
    }

    /// Ohne Modell: die Notizen selbst, sauber als Sätze geschrieben.
    public static func plain(_ notes: String) -> String {
        notes.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { l in
            var s = l.prefix(1).uppercased() + l.dropFirst()
            s = s.replacingOccurrences(of: #"(\d) ?uhr\b"#, with: "$1 Uhr", options: .regularExpression)
            for d in ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"] {
                s = s.replacingOccurrences(of: "\\b\(d)", with: d.capitalized, options: .regularExpression)
            }
            if let e = s.last, e.isLetter || e.isNumber { s += "." }
            return s
        }.joined(separator: "\n")
    }
}

public extension MailNotes {
    /// Antwort des kleinen Modells ohne mitgeschriebene Überschrift, Anführungszeichen oder ein weiteres Beispiel.
    static func cleaned(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: #"\n+\s*(Notizen|Notes|Mail an mich|Their mail|Meine Notizen|My notes):"#, options: .regularExpression) { t = String(t[..<r.lowerBound]) }
        if let r = t.range(of: #"^(Text|Mail|Meine Antwort|My reply):\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        return Humanize.noDashes(t).trimmingCharacters(in: CharacterSet(charactersIn: "\"„“").union(.whitespacesAndNewlines))
    }
}
