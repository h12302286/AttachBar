import Foundation

/// Mailantworten für das kleine Modell auf dem Gerät.
///
/// Frei gebeten, schreibt es Amtsdeutsch ("ich nehme das Angebot an, ich wähle den Termin") und schreibt Regeln als
/// Überschrift ab. Darum entscheidet der Code, worum es geht: Terminvorschläge beantwortet er selbst mit dem Kalender,
/// für den Rest bekommt das Modell genau ein Vorbild von der passenden Art. Die Überschriften kommen immer von hier.
public enum SmallMail {
    public enum Kind: String, Codable, Sendable { case request, invitation, question, info }

    public struct Form: Codable, Equatable, Sendable {
        public var kind: Kind
        public var formal: Bool
        /// Mehrere Fragen in einer Mail: Das Vorbild beantwortet dann auch zwei.
        public var several = false
        public init(kind: Kind, formal: Bool, several: Bool = false) { self.kind = kind; self.formal = formal; self.several = several }
        public init(mail: String, formal: Bool) {
            self.init(kind: SmallMail.kind(mail), formal: formal, several: SmallMail.body(mail).filter { $0 == "?" }.count > 1)
        }
    }

    // MARK: Worum geht es?

    static func has(_ p: String, _ s: String) -> Bool { s.range(of: "(?i)" + p, options: .regularExpression) != nil }

    /// Sätze und Zeilen; "07.01." und "z. B." beenden keinen Satz.
    static func sentences(_ s: String) -> [String] {
        s.components(separatedBy: "\n").flatMap { line -> [String] in
            var out: [String] = [], from = line.startIndex
            if let r = try? NSRegularExpression(pattern: #"(?<=[\p{L}\p{N})]{2}[.!?])(?<!\d\.)\s+(?=[\p{Lu}"„])"#) {
                for m in r.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    guard let x = Range(m.range, in: line) else { continue }
                    out.append(String(line[from..<x.lowerBound])); from = x.upperBound
                }
            }
            return out + [String(line[from...])]
        }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Ohne Anrede, Gruß und Höflichkeiten am Ende.
    static func body(_ mail: String) -> String {
        var lines = MailBody.withoutFooter(mail).components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if let f = lines.first, ToneSignals.hasGreeting(f), f.count <= 60 {
            // "Hallo Alex, passt dir morgen?": Nur die Anrede weg, der Rest ist die Mail
            let rest = f.firstIndex(where: { ",!".contains($0) }).map { f[f.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? ""
            if rest.contains(where: \.isLetter) { lines[0] = rest } else { lines.removeFirst() }
        }
        if let i = lines.indices.dropFirst().first(where: { i in
            let l = lines[i].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!"))
            return l.count <= 45 && ToneSignals.signOffStarts.contains { l == $0 || l.hasPrefix($0 + " ") }
        }) { lines.removeSubrange(i...) }
        let polite = #"(bei fragen|falls (du|sie) (noch )?fragen|melde dich gern|melden sie sich gern|let me know if you have any questions|feel free to|ich freue mich|wir freuen uns|looking forward)"#
        return sentences(lines.joined(separator: "\n")).filter { !has(polite, $0) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func kind(_ mail: String) -> Kind {
        let t = body(mail)
        if has(#"\b(lade|laden|einladen|einladung|eingeladen)\b|\b(lust|interesse)\b.*\?|\b(dabei sein|teilnehmen|mitmachen|mitkommen|join us|would you like to|invite|invitation|interested in)\b"#, t) { return .invitation }
        if has(#"\b(kannst|könntest|können|könnten|magst|würdest|würden) (du|sie|ihr)\b|\bbitte\b|\b(can|could|would) you\b|\bplease\b"#, t),
           !has(#"\b(kannst du dich erinnern|können sie sich erinnern)\b"#, t) { return .request }
        if t.contains("?") { return .question }
        return .info
    }

    // MARK: Vorbilder

    struct Sample { let mail: String; let replies: [String] }

    /// Beschriftung und Schema-Feld je Richtung.
    static func directions(_ kind: Kind, _ lang: String) -> [(key: String, label: String, what: String)] {
        let en = lang == "en"
        switch kind {
        case .request:
            return en ? [("yes", "Will do", "agree"), ("later", "A bit later", "agree, but it takes a little longer"), ("ask", "Ask back", "agree and ask one useful question")]
                : [("yes", "Mach ich", "zusagen"), ("later", "Dauert etwas", "zusagen, aber es dauert etwas"), ("ask", "Rückfrage", "eine nützliche Rückfrage")]
        case .invitation:
            return en ? [("yes", "Accept", "accept"), ("no", "Decline", "decline kindly"), ("ask", "Ask back", "interested, one useful question")]
                : [("yes", "Zusagen", "gern dabei"), ("no", "Absagen", "freundlich absagen"), ("ask", "Rückfrage", "interessiert, eine nützliche Rückfrage")]
        case .question:
            return en ? [("yes", "Yes", "yes"), ("no", "No", "no, not yet"), ("check", "Will check", "find out and get back")]
                : [("yes", "Ja", "ja"), ("no", "Nein", "nein, noch nicht"), ("check", "Kläre ich", "nachschauen und melden")]
        case .info:
            return en ? [("thanks", "Thanks", "short thanks"), ("react", "I'll look", "thanks, will take a look"), ("ask", "Ask back", "thanks and one useful question")]
                : [("thanks", "Danke", "kurz danken"), ("react", "Schau ich an", "danken und anschauen"), ("ask", "Rückfrage", "danken und eine nützliche Rückfrage")]
        }
    }

    static func samples(_ f: Form, _ lang: String) -> [Sample] {
        if lang == "en" {
            switch f.kind {
            case .request: return [
                .init(mail: "Could you send me the photos from the booth?", replies: ["Sure, I'll send you the photos.", "Will do! The photos will take me a little longer though, is that okay?", "Happy to. Do you need all the photos or just the best ones?"]),
                .init(mail: "Can you check the guest list? Two names are missing.", replies: ["Thanks for spotting that, I'll add the two names to the guest list.", "I'll fix the guest list, just give me a little time.", "Sure! Which two names are missing from the guest list?"])]
            case .invitation: return [
                .init(mail: "Would you like to join our podcast?", replies: ["Thanks for thinking of me, I'd love to join the podcast!", "Thanks a lot for asking! Sadly I can't make the podcast this time.", "That sounds interesting! What is the podcast about, and how long would it take?"])]
            case .question: return [
                .init(mail: "Does the big hall work for you? And do you have the ladder?", replies: ["Yes, the big hall works for me, and I have the ladder.", "The big hall doesn't work for me, and I don't have the ladder either.", "The big hall should be fine. I still have to check about the ladder."]),
                .init(mail: "Do you know if the van is booked?", replies: ["Yes, the van is booked.", "No, the van isn't booked yet.", "I'm not sure about the van. Let me check and get back to you."])]
            case .info: return [
                .init(mail: "The new flyer is ready, see attached.", replies: ["Thanks, got the flyer!", "Great, thanks! I'll take a look at the flyer and let you know.", "Thanks! Where will the flyer be handed out?"])]
            }
        }
        switch (f.kind, f.formal) {
        case (.request, false): return [
            .init(mail: "Kannst du mir die Fotos vom Stand schicken?", replies: ["Klar, ich schicke dir die Fotos.", "Mach ich! Für die Fotos brauche ich aber noch ein bisschen, ist das okay für dich?", "Gern! Brauchst du alle Fotos oder nur die besten?"]),
            .init(mail: "In der Gästeliste fehlen zwei Namen. Kannst du das bitte anpassen?", replies: ["Danke für den Hinweis, ich ergänze die zwei Namen in der Gästeliste.", "Danke dir, die Gästeliste passe ich an. Ich komme aber nicht sofort dazu.", "Klar, welche zwei Namen fehlen denn in der Gästeliste?"])]
        case (.request, true): return [
            .init(mail: "Könnten Sie uns bitte noch das ausgefüllte Formular zusenden?", replies: ["Danke für die Erinnerung, das Formular schicke ich Ihnen zu.", "Das Formular bekommen Sie von mir. Ich brauche dafür noch ein paar Tage, passt das für Sie?", "Gern. Reicht Ihnen das Formular als PDF oder brauchen Sie es im Original?"]),
            .init(mail: "Ihr Exposé ist mir noch zu lang. Bitte kürzen Sie es.", replies: ["Danke für die Rückmeldung. Ich kürze das Exposé und schicke es Ihnen noch einmal.", "Danke für den Hinweis. Ich kürze das Exposé, brauche dafür aber noch etwas Zeit.", "Danke für die Rückmeldung. Welchen Teil vom Exposé soll ich vor allem kürzen?"])]
        case (.invitation, false): return [
            .init(mail: "Hättest du Lust, bei unserem Podcast mitzumachen?", replies: ["Danke für die Einladung! Beim Podcast bin ich gern dabei.", "Danke, dass du an mich gedacht hast! Beim Podcast schaffe ich es diesmal leider nicht.", "Das klingt spannend! Worum geht es im Podcast genau, und wie viel Zeit sollte ich einplanen?"])]
        case (.invitation, true): return [
            .init(mail: "Wir möchten Sie herzlich zu unserem Podcast einladen.", replies: ["Vielen Dank für die Einladung! Beim Podcast bin ich gern dabei.", "Vielen Dank für die Einladung. Beim Podcast schaffe ich es diesmal leider nicht.", "Vielen Dank für die Einladung. Können Sie mir noch sagen, wie lange der Podcast ungefähr dauert?"])]
        case (.question, false): return [
            .init(mail: "Passt dir der große Saal? Und hast du die Leiter?", replies: ["Ja, der große Saal passt mir, und die Leiter habe ich.", "Der große Saal passt mir leider nicht, und die Leiter habe ich auch nicht.", "Der große Saal sollte passen. Wegen der Leiter muss ich noch nachsehen."]),
            .init(mail: "Weißt du, ob der Transporter schon gebucht ist?", replies: ["Ja, der Transporter ist gebucht.", "Nein, der Transporter ist noch nicht gebucht.", "Das weiß ich gerade nicht. Ich schau wegen dem Transporter nach und melde mich bei dir."])]
        case (.question, true): return [
            .init(mail: "Passt Ihnen der große Saal? Und haben Sie die Leiter?", replies: ["Ja, der große Saal passt mir, und die Leiter habe ich.", "Der große Saal passt mir leider nicht, und die Leiter habe ich auch nicht.", "Der große Saal sollte passen. Wegen der Leiter muss ich noch nachsehen."]),
            .init(mail: "Ist der Transporter schon gebucht?", replies: ["Ja, der Transporter ist gebucht.", "Nein, der Transporter ist noch nicht gebucht.", "Das muss ich kurz nachsehen. Ich melde mich wegen dem Transporter bei Ihnen."])]
        case (.info, false): return [
            .init(mail: "Der neue Flyer ist fertig, siehe Anhang.", replies: ["Danke dir, der Flyer ist angekommen!", "Super, danke dir! Ich schau mir den Flyer an und melde mich, wenn mir was auffällt.", "Danke dir! Wo soll der Flyer denn ausliegen?"])]
        case (.info, true): return [
            .init(mail: "Anbei erhalten Sie den neuen Flyer.", replies: ["Vielen Dank, der Flyer ist angekommen.", "Vielen Dank! Ich sehe mir den Flyer an und melde mich, falls mir etwas auffällt.", "Vielen Dank für den Flyer. Wo wird er denn ausliegen?"])]
        }
    }

    /// Wörter aus den Vorbildern, die nie in eine Antwort gehören, wenn sie nicht in der Mail stehen.
    static let sampleWords = ["podcast", "transporter", "flyer", "gästeliste", "guest list", "exposé", "formular", "fotos", "photos", "the van", "leiter", "ladder", "große saal", "großen saal", "big hall"]

    /// Hier klang das Modell immer holprig ("die Ergänzung dauert noch etwas Zeit"). Der Satz passt auf jede Bitte.
    static func fixed(_ f: Form, _ lang: String) -> [String: String] {
        switch f.kind {
        case .request where lang == "en": return ["later": "Will do! It will take me a little longer though, is that okay for you?"]
        case .request where lang == "de":
            return ["later": f.formal ? "Das mache ich gern. Ich brauche dafür aber noch ein paar Tage, passt das für Sie?"
                                      : "Mach ich! Ich brauche dafür aber noch ein bisschen, ist das okay für dich?"]
        default: return [:]
        }
    }

    /// "Welche Farbe sollen die Shirts haben?": Die Antwort kennt nur die Person selbst, das Modell erfand "rot".
    static func openReplies(_ mail: String, lang: String, formal: Bool) -> [InboxPrompt.Suggestion]? {
        guard ["de", "en"].contains(lang), kind(mail) == .question else { return nil }
        let asked = sentences(body(mail)).filter { $0.hasSuffix("?") }
        let open = #"^(und |and |aber |also |but |so )?((auf|für|in|mit|von|bis|an|at|for|with|by) )?(welche\w*|was|wer|wen|wem|wie|wo|wohin|woher|wann|warum|wieso|what|which|who|where|when|why|how)\b"#
        guard !asked.isEmpty, asked.allSatisfy({ has(open, $0) }) else { return nil }
        let en = lang == "en"
        var out: [InboxPrompt.Suggestion] = [.init(label: en ? "Will check" : "Kläre ich", text: en ? "Good question, let me check and get back to you."
            : formal ? "Das kläre ich kurz und melde mich dann bei Ihnen." : "Gute Frage, das kläre ich kurz und melde mich bei dir.")]
        // Nach Geschmack oder Meinung gefragt: zurückspielen passt
        if has(#"\b(soll\w*|möchte\w*|hättest|hätten|gefällt|findest|finden sie|lieber|should|prefer|would you like)\b"#, asked.joined(separator: " ")) {
            out.append(.init(label: en ? "You choose" : formal ? "Sie wählen" : "Du wählst", text: en ? "I'm open on that. What would you suggest?"
                : formal ? "Da bin ich offen. Was würden Sie vorschlagen?" : "Da bin ich offen. Was würdest du vorschlagen?"))
        }
        return out
    }

    /// Mails, die nur etwas mitteilen. Das Modell verwechselte dabei, wer wem etwas geschickt hat.
    static func infoReplies(_ mail: String, lang: String, formal: Bool) -> [InboxPrompt.Suggestion]? {
        let t = body(mail)
        guard ["de", "en"].contains(lang), !t.isEmpty, kind(mail) == .info else { return nil }
        let en = lang == "en"
        func one(_ label: String, _ text: String) -> InboxPrompt.Suggestion { .init(label: label, text: text) }
        if has(#"\b(verstorben|gestorben|todesfall|beerdigung|trauerfall|passed away|funeral)\b"#, t) {
            return [one(en ? "Condolences" : "Beileid", en ? "I'm so sorry to hear that. My sincere condolences."
                : "Das tut mir sehr leid. Mein herzliches Beileid.")]
        }
        if has(#"\b(bin|ist|sind|liege|liegt)\b.{0,25}\b(krank|krankgeschrieben|erkältet|flach)\b|\b(I'm|I am|is) (sick|ill)\b"#, t) {
            return [one(en ? "Get well" : "Gute Besserung", en ? "Oh no, get well soon! Take your time."
                : formal ? "Danke für die Nachricht und gute Besserung!" : "Oh je, gute Besserung! Meld dich einfach, wenn es wieder besser geht.")]
        }
        if has(#"\b(leider|absagen|abgesagt|absage|verschieb\w*|verspät\w*|klappt nicht|unfortunately|sadly|cancell?ed|postponed)\b"#, t) {
            return [one(en ? "No problem" : "Kein Problem", en ? "No problem, thanks for letting me know!" : formal ? "Kein Problem, vielen Dank für die Nachricht." : "Kein Problem, danke dir fürs Bescheidgeben!"),
                    one(en ? "Too bad" : "Schade", en ? "That's a pity, but thanks for letting me know!" : formal ? "Das ist schade, aber vielen Dank für die Nachricht." : "Schade, aber danke dir fürs Bescheidgeben!")]
        }
        if has(#"\b(ich|wir) (habe|haben)\b.{0,60}\b(gewonnen|bestanden|geschafft|die zusage)\b|\b(I|we)( have|'ve)? (won|passed|made it|got the)\b"#, t) {
            return [one(en ? "Congrats" : "Glückwunsch", en ? "That's great news, congratulations!" : formal ? "Das freut mich sehr, herzlichen Glückwunsch!" : "Wie cool, herzlichen Glückwunsch!")]
        }
        if has(#"\b(anbei|anhang|angehängt|beigefügt|attached|attachment|enclosed)\b|https?://"#, t) {
            return [one(en ? "Thanks" : "Danke", en ? "Thanks, got it!" : formal ? "Vielen Dank, ist angekommen." : "Danke dir, ist angekommen!"),
                    one(en ? "I'll look" : "Schau ich an", en ? "Great, thanks! I'll take a look and let you know if anything comes up."
                        : formal ? "Vielen Dank! Ich sehe es mir an und melde mich, falls mir etwas auffällt." : "Super, danke dir! Ich schau es mir an und melde mich, wenn mir was auffällt.")]
        }
        return [one(en ? "Thanks" : "Danke", en ? "Thanks for letting me know!" : formal ? "Vielen Dank für die Information." : "Danke dir für die Info!"),
                one(en ? "Got it" : "Alles klar", en ? "Perfect, thanks! Then I'm up to date." : formal ? "Alles klar, vielen Dank! Dann weiß ich Bescheid." : "Perfekt, danke dir! Dann weiß ich Bescheid.")]
    }

    static func instructions(_ f: Form, _ lang: String) -> String {
        let en = lang == "en", dirs = directions(f.kind, lang)
        func json(_ s: Sample) -> String {
            "{" + zip(dirs, s.replies).map { "\"\($0.key)\":\"\($1)\"" }.joined(separator: ",") + "}"
        }
        let list = dirs.map { "\"\($0.key)\": \($0.what)" }.joined(separator: en ? "; " : "; ")
        var picked = samples(f, lang)
        if f.kind == .question { picked = [f.several ? picked[0] : picked[picked.count - 1]] }
        let shown = picked.map { (en ? "Mail: " : "Mail: ") + $0.mail + "\n" + json($0) }.joined(separator: "\n\n")
        if en {
            return """
            You answer a mail for "Me", in English, the way a friendly person quickly types it. Three replies: \(list).
            - 1 or 2 short sentences. No greeting, no sign-off, no name.
            - Name the thing the mail is about. Answer every question in the mail.
            - Do not invent facts, dates, times or reasons.

            \(shown)
            """
        }
        return """
        Du beantwortest eine Mail für "Ich", auf \(SmallPrompt.german(lang)), so wie ein freundlicher Mensch schnell tippt\(lang == "de" ? (f.formal ? ", mit Sie" : ", mit du") : ""). Drei Antworten: \(list).
        - 1 oder 2 kurze Sätze. Keine Anrede, kein Gruß, kein Name.
        - Nenne die Sache aus der Mail beim Namen. Beantworte jede Frage aus der Mail.
        - Erfinde keine Fakten, Tage, Uhrzeiten oder Gründe.

        \(shown)
        """
    }

    public static func schema(_ f: Form, _ lang: String) -> [String: Any] {
        let keys = directions(f.kind, lang).map(\.key)
        return ["type": "object", "properties": Dictionary(uniqueKeysWithValues: keys.map { ($0, ["type": "string"]) }), "required": keys, "ordered": true]
    }

    /// Steife Wendungen, die niemand in eine Mail tippt.
    static func isStiff(_ t: String) -> Bool {
        has(#"\bich (nehme (das|ihr|dein|euer) angebot|wähle den termin|bestätige|kann (das|dies) nicht leisten|akzeptiere)\b|\bI (accept|hereby|select|confirm receipt)\b|\bteile (dir|ihnen) mit\b"#, t)
    }

    /// Antwort des Modells mit festen Überschriften; Abgeschriebenes und Steifes fliegt raus.
    public static func replies(_ raw: String, _ f: Form, _ lang: String, mail: String) -> [InboxPrompt.Suggestion] {
        guard let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}"),
              let d = try? JSONSerialization.jsonObject(with: Data(String(raw[a...b]).utf8)) as? [String: Any] else { return [] }
        let low = mail.lowercased()
        var out: [InboxPrompt.Suggestion] = []
        let fixed = fixed(f, lang)
        for dir in directions(f.kind, lang) {
            if let t = fixed[dir.key] { out.append(.init(label: dir.label, text: t)); continue }
            guard var t = (d[dir.key] as? String).map({ SmallPrompt.grounded($0, known: mail) }), let end = t.last else { continue }
            if end.isLetter || end.isNumber { t += "." }
            if isStiff(t) || sampleWords.contains(where: { t.lowercased().contains($0) && !low.contains($0) }) { continue }
            let address = ToneSignals.address(t)
            if lang == "de", address != .none, (address == .sie) != f.formal { continue }
            if out.contains(where: { ReplyEvalFile.hasNearDuplicates([$0.text, t]) }) { continue }
            out.append(.init(label: dir.label, text: t))
        }
        return out
    }

    // MARK: Terminvorschläge ("Donnerstag, 07.01., 16:30 Uhr oder Freitag, 08.01., 13:00 Uhr")

    public struct Slot: Equatable, Sendable {
        public var day: Date
        public var minutes: Int
        /// So, wie es in der Mail steht: "Freitag, 08.01." und "13:00 Uhr".
        public var dayText: String
        public var timeText: String
    }

    private static let weekdays = "montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag|monday|tuesday|wednesday|thursday|friday|saturday|sunday"
    private static let months = "januar|februar|märz|april|mai|juni|juli|august|september|oktober|november|dezember|january|february|march|may|june|july|october|december"
    private static let clock = #"\d{1,2}[:.]\d{2}(?:\s*(?:uhr|h|am|pm))?|\d{1,2}\s*(?:uhr|h\b|am|pm)"#

    /// Alle angebotenen Termine, oder leer, wenn etwas unklar bleibt (Zeiträume, mehrere Zeiten je Tag).
    public static func slots(in mail: String, now: Date = Date(), calendar cal: Calendar = .current) -> [Slot] {
        let text = body(mail)
        if has(#"\d\s*(uhr)?\s*(-|–|bis|und|to)\s*\d{1,2}([:.]\d{2})?\s*(uhr|am|pm)\b"#, text) { return [] }
        // Tag: Wochentag und/oder Datum
        let date = "\\d{1,2}\\.\\s?\\d{1,2}\\.(?:\\d{2,4})?|\\d{1,2}\\.\\s?(?:\(months))|(?:\(months))\\s+\\d{1,2}(?:st|nd|rd|th)?"
        let day = "((?:\(weekdays))(?:,?\\s*(?:den|dem|the)?\\s*(?:\(date)))?|\(date))"
        let found = Addressing.groups(day + "\\s*,?\\s*(?:um|ab|gegen|at|@)?\\s*(\(clock))", text)
        // Jede Uhrzeit im Text muss zu einem Tag gehören
        guard !found.isEmpty, found.count == Addressing.groups("(?<![\\d.])(\(clock))(?!\\d|\\.\\d)", withoutDates(text, date)).count else { return [] }
        var out: [Slot] = []
        for g in found {
            let days = DateMentions.days(in: g[1].replacingOccurrences(of: "(?i)^(\(weekdays)),?\\s*(den|dem|the)?\\s*(?=\\d|[a-z])", with: "", options: .regularExpression), now: now, calendar: cal)
            guard let d = days.first ?? DateMentions.days(in: g[1], now: now, calendar: cal).first, let m = minutes(g[2]) else { return [] }
            let slot = Slot(day: d, minutes: m, dayText: g[1].trimmingCharacters(in: .whitespaces), timeText: g[2].trimmingCharacters(in: .whitespaces))
            if !out.contains(where: { $0.day == slot.day && $0.minutes == slot.minutes }) { out.append(slot) }
        }
        return out
    }

    private static func withoutDates(_ s: String, _ date: String) -> String {
        s.replacingOccurrences(of: "(?i)(?:\(date))", with: " ", options: .regularExpression)
    }

    private static func minutes(_ s: String) -> Int? {
        let n = s.split { !$0.isNumber }.compactMap { Int($0) }
        guard var h = n.first, h < 24 else { return nil }
        let low = s.lowercased()
        if low.contains("pm"), h < 12 { h += 12 }
        if low.contains("am"), h == 12 { h = 0 }
        return h * 60 + (n.count > 1 ? n[1] : 0)
    }

    /// Frei laut `Agenda.availability`? nil = der Kalender sagt dazu nichts.
    static func isFree(_ s: Slot, _ availability: String, calendar cal: Calendar = .current) -> Bool? {
        let key = " \(cal.component(.day, from: s.day)).\(cal.component(.month, from: s.day))."
        guard let line = availability.components(separatedBy: "\n").first(where: { $0.contains(" · ") && ($0 + " ").contains(key) }) else { return nil }
        if line.contains("keine Termine") { return true }
        func ranges(_ part: String) -> [(Int, Int)] {
            Addressing.groups(#"(\d{1,2}):(\d{2})–(\d{1,2}):(\d{2})"#, part).map { g in
                ((Int(g[1]) ?? 0) * 60 + (Int(g[2]) ?? 0), (Int(g[3]) ?? 0) * 60 + (Int(g[4]) ?? 0))
            }
        }
        let busy = line.components(separatedBy: " · ").filter { $0.hasPrefix("belegt") }.flatMap(ranges)
        return !busy.contains { $0.0 < s.minutes + 30 && $0.1 > s.minutes }
    }

    /// Fertige Antworten auf Terminvorschläge. nil: keine Vorschläge, oder die Mail will noch etwas anderes.
    public static func slotReplies(_ mail: String, lang: String, formal: Bool, availability: String, now: Date = Date(),
                                   calendar cal: Calendar = .current) -> [InboxPrompt.Suggestion]? {
        guard ["de", "en"].contains(lang) else { return nil }
        let all = slots(in: mail, now: now, calendar: cal), text = body(mail)
        guard !all.isEmpty, all.count <= 6 else { return nil }
        let asks = #"\b(pass\w*|bescheid|vorschl\w*|zur auswahl|lieber|zeit|klappt|ginge|recht|works?|suits?|prefer|let me know|available|options?)\b|\?"#
        guard has(asks, text), !has(#"\b(abgesagt|verschoben|cancell?ed|postponed)\b"#, text) else { return nil }
        // Noch eine Bitte in der Mail: dann soll das Modell alles beantworten. Eine weitere Frage bleibt nicht unerwähnt.
        let rest = sentences(text).filter { s in
            !has(clock, s) && !has(asks.replacingOccurrences(of: "|\\?", with: ""), s)
        }
        if rest.contains(where: { has(#"\b(bitte|please|kannst du|können sie|könnten sie|could you)\b"#, $0) }) { return nil }

        let en = lang == "en"
        let more = !rest.contains { $0.contains("?") } ? "" : en ? " I'll get back to you on your other question."
            : formal ? " Zu Ihrer anderen Frage melde ich mich noch." : " Zu deiner anderen Frage melde ich mich noch."
        func when(_ s: Slot) -> String { s.dayText + (en ? " at " : s.dayText.hasSuffix(".") ? ", um " : " um ") + s.timeText }
        func label(_ s: Slot) -> String {
            let w = s.dayText.split { $0 == "," || $0 == " " }.first.map(String.init) ?? s.dayText
            return (w.first?.isLetter == true ? String(w.prefix(en ? 3 : 2)) : w) + " " + s.timeText
        }
        // Online, aber noch kein Link: danach fragt man
        let online = has(#"\b(online|video\w*|zoom|teams|meet)\b"#, text), promised = has(#"https?://|\b(link|einladung|invite|invitation)\b"#, text)
        let link = !online || promised ? "" : en ? " Could you send me the link?" : formal ? " Schicken Sie mir noch den Link?" : " Schickst du mir noch den Link?"
        let thanks = en ? "Thanks! " : formal ? "Vielen Dank! " : "Danke dir! "
        let free = all.filter { isFree($0, availability, calendar: cal) != false }
        var out = free.prefix(all.count > 2 ? 2 : 3).map { s in
            InboxPrompt.Suggestion(label: label(s), text: thanks + when(s) + (en ? " works for me." : " passt mir gut.") + link + more)
        }
        if free.count == all.count, all.count >= 2 {
            let both = all.count == 2
            out.append(.init(label: en ? (both ? "Both work" : "All work") : both ? "Beides passt" : "Alle passen",
                             text: thanks + (en ? "\(both ? "Both" : "All of them") work for me, just pick what suits you best."
                                : "Mir \(both ? "passen beide Termine" : "passen alle Termine"), " + (formal ? "nehmen Sie gern den, der Ihnen besser passt." : "nimm gern den, der dir besser passt.")) + link + more))
        } else {
            let one = all.count == 1
            let text = en ? (one ? "Unfortunately I can't make \(when(all[0])). Is there another time that works for you?" : "Unfortunately none of these times work for me. Do you have any other options?")
                : (one ? when(all[0]) + " schaffe ich leider nicht. " : "Leider schaffe ich keinen der Termine. ")
                    + (formal ? "Hätten Sie noch einen anderen Vorschlag?" : "Hast du noch einen anderen Vorschlag?")
            out.append(.init(label: en ? "Another time" : "Anderer Termin", text: thanks + text))
        }
        return Array(out.prefix(3))
    }

    // MARK: "Wann hast du Zeit?"

    /// Zwei freie Zeitfenster aus dem Kalender. nil: keine offene Terminfrage oder nichts Freies bekannt.
    public static func timeReplies(_ mail: String, lang: String, formal: Bool, availability: String, now: Date = Date(),
                                   calendar cal: Calendar = .current) -> [InboxPrompt.Suggestion]? {
        let text = body(mail)
        guard lang == "de" || lang == "en", !availability.isEmpty, !has(clock, text),
              has(#"\b(wann (passt|hast|hätte|haben|können|kannst|ginge|wäre)|wann .*\bzeit\b|when (are you|would|could|can|do you have|works)|what time)"#, text),
              text.filter({ $0 == "?" }).count <= 1 else { return nil }
        let en = lang == "en", names = DateFormatter()
        names.locale = Locale(identifier: en ? "en_US" : "de_DE")
        names.dateFormat = en ? "EEEE, MMMM d" : "EEEE, d.M."
        var found: [(String, String)] = []
        for line in availability.components(separatedBy: "\n") where line.contains(" · ") && !line.contains("ganztägig") && !line.contains("Wochenende") {
            guard found.count < 2, let g = Addressing.groups(#"(\d{1,2}\.\d{1,2}\.)"#, line).first, let d = DateMentions.days(in: g[1], now: now, calendar: cal).first else { continue }
            let window: (Int, Int)? = line.contains("keine Termine") ? (10, 16) : line.components(separatedBy: " · ").first { $0.hasPrefix("frei") }.flatMap { part in
                Addressing.groups(#"(\d{1,2}):(\d{2})–(\d{1,2}):"#, part).compactMap { g -> (Int, Int)? in
                    guard let a = Int(g[1]), let m = Int(g[2]), let b = Int(g[3]) else { return nil }
                    let start = max(9, m > 0 ? a + 1 : a)
                    return b - start >= 1 ? (start, b) : nil
                }.max { $0.1 - $0.0 < $1.1 - $1.0 }
            }
            guard let w = window else { continue }
            found.append((names.string(from: d), en ? "between \(w.0):00 and \(w.1):00" : "zwischen \(w.0) und \(w.1) Uhr"))
        }
        guard let a = found.first else { return nil }
        let you = en ? "you" : formal ? "Ihnen" : "dir"
        var out: [InboxPrompt.Suggestion] = []
        if found.count == 2 {
            let b = found[1]
            out.append(.init(label: en ? "Two options" : "Zwei Termine", text: en ? "\(a.0) \(a.1) or \(b.0) \(b.1) would work for me. Does one of those suit you?"
                : "Bei mir ginge es am \(a.0), \(a.1), oder am \(b.0), \(b.1). Passt \(you) davon etwas?"))
        }
        out.append(.init(label: en ? "One option" : "Ein Termin", text: en ? "How about \(a.0) \(a.1)?" : "Wie wäre es am \(a.0), \(a.1)?"))
        out.append(.init(label: en ? "You choose" : formal ? "Sie wählen" : "Du wählst", text: en ? "I'm fairly flexible. Just send me two or three times that suit you."
            : "Ich bin da recht flexibel. " + (formal ? "Nennen Sie mir gern zwei, drei Termine, die Ihnen passen." : "Schick mir gern zwei, drei Termine, die dir passen.")))
        return out
    }

    /// Antworten, die ohne Modell feststehen.
    /// `history`: Es gab schon Nachrichten davor, dort kann die Antwort auf eine offene Frage stehen.
    static func ready(_ mail: String, lang: String, formal: Bool, availability: String, history: Bool = false, now: Date = Date()) -> [InboxPrompt.Suggestion]? {
        slotReplies(mail, lang: lang, formal: formal, availability: availability, now: now)
            ?? timeReplies(mail, lang: lang, formal: formal, availability: availability, now: now)
            ?? infoReplies(mail, lang: lang, formal: formal)
            ?? (history ? nil : openReplies(mail, lang: lang, formal: formal))
    }
}
