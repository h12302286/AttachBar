import Foundation

/// Antwort-Vorschläge: Das Eingabefeld im Chat ist leer, die letzte Nachricht kam von jemand anderem.
/// Dann schlägt AttachBar gleich eine ganze, kurze Antwort vor (⇥ übernimmt, Enter bleibt unberührt).
public enum ReplyPrompt {
    /// Chat-Apps, in denen bei leerem Feld eine Antwort vorgeschlagen wird.
    public static let chatApps: Set<String> = [
        "net.whatsapp.WhatsApp", "desktop.WhatsApp", "com.apple.MobileSMS", "ru.keepcoder.Telegram",
        "org.telegram.desktop", "org.whispersystems.signal-desktop", "com.tinyspeck.slackmacgap",
        "com.microsoft.teams2", "com.microsoft.teams", "com.hnc.Discord", "com.facebook.archon",
        "com.facebook.archon.developerID", "com.linkedin.LinkedIn",
    ]
    /// Chat-Webseiten (Fenstertitel im Browser).
    public static let chatTitles = ["WhatsApp", "Slack", "Microsoft Teams", "Messenger", "Telegram", "Discord", "Messaging | LinkedIn"]

    public enum Last: Equatable {
        case incoming(String)   // letzte Nachricht kam von der anderen Person
        case own                // letzte Nachricht ist von einem selbst: nichts vorschlagen
        case unknown(String)    // Format unbekannt: das Modell entscheidet anhand des Verlaufs
    }

    private static let ownPrefixes = ["your message", "you sent", "you:", "sent message", "deine nachricht",
                                      "du:", "gesendete nachricht", "ich:", "me:"]
    private static let otherPrefixes = ["message from ", "nachricht von ", "received message", "empfangene nachricht"]
    /// Neuere WhatsApp-Versionen: "message, Danke, 11:08, Received from Anna" und
    /// "Your message, ja, 11:07, Sent to Anna, Read". Wer geschrieben hat, steht hinten.
    private static let ownMarkers = [", sent to ", ", gesendet an "]
    private static let otherMarkers = [", received from ", ", empfangen von "]

    /// Letzte Nachricht im Verlauf (unterste passende Zeile).
    public static func lastMessage(in screen: String) -> Last? {
        let lines = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        for line in lines.reversed() {
            let l = line.lowercased()
            if ownPrefixes.contains(where: { l.hasPrefix($0) }) || ownMarkers.contains(where: { l.contains($0) }) { return .own }
            if otherPrefixes.contains(where: { l.hasPrefix($0) }) || otherMarkers.contains(where: { l.contains($0) }) {
                return .incoming(line)
            }
        }
        return .unknown(lines.suffix(3).joined(separator: " / "))
    }

    /// Geht die letzte Nachricht auf dem Bildschirm an jemand anderen? (Chats, die AttachBar nicht aus der Datenbank kennt.)
    public static func isForOther(_ last: String, screen: String, myNames: [String]) -> Bool {
        // "message, @Mia hast du …, 11:08, Received from Tom": nur der Text, nicht der Absender
        var text = last
        if let r = text.range(of: #", (received from|empfangen von) .*$"#, options: [.regularExpression, .caseInsensitive]) { text.removeSubrange(r.lowerBound...) }
        if let r = text.range(of: #"^(message|nachricht|received message|empfangene nachricht)[,:]\s*"#, options: [.regularExpression, .caseInsensitive]) { text.removeSubrange(r) }
        let members = Addressing.senders(onScreen: screen)
        return Addressing.target(text, myNames: myNames, members: members.count > 1 ? Array(members) : []) == .other
    }

    public static let system = """
    Du schlägst einer Person eine Antwort auf die letzte Chatnachricht vor, die sie bekommen hat. Sie sieht den \
    Vorschlag grau im leeren Eingabefeld und übernimmt ihn mit einer Taste. Schreibe genau den Text, den sie abschicken \
    würde.

    1. Nur wenn die letzte Nachricht im Verlauf von der anderen Person kommt und eine Antwort erwartet (Frage, Bitte, \
    Vorschlag, Neuigkeit). Zeilen mit "Ich:" oder "Your message" sind von der Person selbst. Ist die letzte Nachricht \
    von ihr selbst, ein reines "ok", \
    "danke", ein Sticker oder schon beantwortet: gib "" zurück.
    In Gruppen: Geht die letzte Nachricht an jemand anderen ("@Name", direkt mit Namen angesprochen, Antwort in einem \
    Gespräch zwischen anderen), gib "" zurück.
    2. Kurz wie im echten Chat: meist 3 bis 15 Wörter, höchstens 2 Sätze. Sprache, Du/Sie, Groß-/Kleinschreibung, \
    Emojis und Ton übernimmst du aus den eigenen Nachrichten der Person im Verlauf. Schreibt sie klein und ohne \
    Punkt, dann du auch.
    3. Fakten nur aus Kalender, Bildschirm, "Kürzlich" oder Fundstellen: Fragt jemand "wann hast du Zeit?", nimm \
    echte freie Zeiten aus dem Kalender; fragt jemand nach einem Link, den die Person kürzlich offen hatte, setze die \
    URL ein. Nichts Persönliches erfinden (keine Uhrzeiten, Orte, Zahlen, Zusagen, die nirgends stehen). \
    Fragt jemand nach einem Bereich ("Uni", "Arbeit"), zählen nur Termine aus diesem Kalender: "wann bist du mit der \
    Uni fertig?" -> Ende des letzten Uni-Termins (siehe "Heute je Kalender"), andere Termine danach höchstens kurz \
    erwähnen.
    4. Fragt jemand, ob die Person an einem Tag oder zu einer Zeit Zeit hat, entscheide nach "Verfügbarkeit" bzw. \
    Kalender: belegt -> freundlich absagen mit kurzem Grund und einen freien Tag anbieten, wenn einer bekannt ist; \
    frei -> zusagen. Nicht ausweichen ("muss ich prüfen"), wenn die Antwort im Kalender steht.
    5. Bei Entscheidungen, die nur die Person treffen kann (Einladungen, Geld, Persönliches), antworte offen und \
    freundlich ohne festzulegen ("Klingt gut, ich schau kurz in meinen Kalender und melde mich"). Ist eine passende \
    Zeit im Kalender frei, darfst du sie anbieten.
    6. Kein Markdown, keine Anführungszeichen, keine Anrede-Floskeln, die sie sonst nicht nutzt.
    Antworte nur mit JSON: {"text":"…"}
    """

    public static func user(app: String, window: String, screen: String, last: String, agenda: String,
                            recent: String, memory: String = "", context: [AssistantSnippet], now: Date = Date(), small: Bool = false) -> String {
        if small { return SmallPrompt.chatField(screen: screen, last: last, agenda: agenda, memory: memory) }
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))",
                     "App: \(app)" + (window.isEmpty ? "" : " · Chat: \(String(window.prefix(100)))"),
                     "Verlauf (von oben nach unten, das Neueste unten):",
                     "<<<\(String(screen.suffix(3000)))>>>",
                     "Letzte Nachricht: \(String(last.prefix(400)))"]
        if !recent.isEmpty {
            lines.append("Kürzlich (letzte 20 Min. in anderen Fenstern; nur nutzen, wenn die Nachricht sich darauf bezieht):")
            lines.append("<<<\(String(recent.prefix(2000)))>>>")
        }
        if !memory.isEmpty {
            lines.append("Gedächtnis (frühere Tage, eigene Nachrichten, Links, Fakten; nur wenn passend):")
            lines.append("<<<\(String(memory.prefix(1600)))>>>")
        }
        lines.append("Kalender:")
        lines.append(agenda.isEmpty ? "(für diese Nachricht nicht relevant)" : agenda)
        if !context.isEmpty {
            lines.append("Weitere Fundstellen:")
            for s in context.prefix(4) { lines.append("- \(s.kindLabel): \(s.title) · \(String(s.text.prefix(200)))") }
        }
        return lines.joined(separator: "\n")
    }

    /// Antwort einfügefertig machen: ohne Anführungszeichen und Zeilenumbrüche, nicht zu lang.
    public static func parse(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var text = obj["text"] as? String else { return nil }
        text = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"„“”"))
        guard text.rangeOfCharacter(from: .letters) != nil, text.count <= 280 else { return nil }
        return text
    }

    /// Zahlen in der Antwort müssen belegt sein (Verlauf, Kalender, Kürzlich).
    /// `freeTimes`: Uhrzeiten innerhalb freier Fenster vorschlagen ist erlaubt (Kalender liefert "frei 9–18"),
    /// deshalb zählen Uhrzeiten dann nicht als erfunden, alle anderen Zahlen schon.
    public static func isGrounded(_ reply: String, known: String, freeTimes: Bool = false) -> Bool {
        let k = CompletionPrompt.numbers(in: known)
        var known = k
        for n in k { if let h = Int(n), (13...23).contains(h) { known.insert(String(h - 12)) } }
        let lower = reply.lowercased()
        return CompletionPrompt.numbers(in: reply).allSatisfy { n in
            if known.contains(n) || known.contains(n.trimmingLeadingZeros) { return true }
            guard freeTimes else { return false }
            if n.contains(":") { return true }
            // "10 Uhr", "3 pm", "2–4 pm"
            guard let h = Int(n), (1...23).contains(h) else { return false }
            // Stunden in Zeitangaben ("zwischen 10 und 12 Uhr", "von 14 bis 16 Uhr", "2–4 pm")
            return [" uhr", " am", " pm", "am ", "pm ", ":"].contains { lower.contains($0) } && !lower.contains("\(n).\(n)")
        }
    }
}

/// Mail-Entwürfe: Der Cursor steht in einer Antwortmail direkt nach der Anrede (oder ganz am Anfang), darunter die
/// zitierte Mail. Dann schlägt AttachBar den ganzen Text bis zur Grußformel vor.
public enum MailPrompt {
    public static let mailApps: Set<String> = ["com.microsoft.Outlook", "com.apple.mail", "com.readdle.smartemail-Mac",
                                               "com.superhuman.electron", "com.mimestream.Mimestream"]
    public static let webTitles = ["Gmail", "Outlook", "Mail -"]

    /// Steht der Cursor am Anfang einer Antwort (nur Anrede davor, zitierte Mail danach)?
    public static func isReplyStart(before: String, after: String) -> Bool {
        let line = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        guard line.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let written = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard written.count <= 80, written.split(separator: "\n").count <= 1 else { return false }
        // Nur bei einer echten zitierten Mail. Eine neue Mail, in der der eigene Text unter dem Cursor steht,
        // ist keine Antwort. Zwischen Cursor und Zitat darf höchstens die eigene Signatur stehen.
        guard let q = quoteStart(after) else { return false }
        guard after[..<q].trimmingCharacters(in: .whitespacesAndNewlines).count <= 250 else { return false }
        return original(after).count >= 40
    }

    /// Beginn der zitierten Mail: Kopfzeile ("From:", "Von:"), "Am … schrieb", "On … wrote:",
    /// "Original Message" oder die erste mit ">" zitierte Zeile. Nil: nichts zitiert (neue Mail).
    public static func quoteStart(_ after: String) -> String.Index? {
        var idx = after.startIndex
        while idx < after.endIndex {
            let end = after[idx...].firstIndex(of: "\n") ?? after.endIndex
            let l = after[idx..<end].trimmingCharacters(in: .whitespaces).lowercased()
            let header = ["from:", "von:", "de:"].contains { l.hasPrefix($0) } && l.count > 6
            let wrote = (l.hasPrefix("on ") || l.hasPrefix("am ")) && (l.hasSuffix("wrote:") || l.hasSuffix("schrieb:"))
            let marker = l.contains("original message") || l.contains("ursprüngliche nachricht")
            if header || wrote || marker || l.hasPrefix(">") { return idx }
            idx = end < after.endIndex ? after.index(after: end) : end
        }
        return nil
    }

    /// Die zitierte Mail ohne Kopfzeilen und ohne "Sent from"-Zeilen.
    public static func original(_ after: String) -> String {
        let after = quoteStart(after).map { String(after[$0...]) } ?? after
        let skip = ["from:", "von:", "date:", "datum:", "sent:", "gesendet:", "to:", "an:", "cc:", "subject:", "betreff:",
                    "sent from", "gesendet von", "von meinem"]
        return after.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { l in !l.isEmpty && !skip.contains { l.lowercased().hasPrefix($0) } && !l.hasPrefix(">") || l.hasPrefix(">") && l.count > 2 }
            .map { $0.hasPrefix(">") ? String($0.dropFirst()).trimmingCharacters(in: .whitespaces) : $0 }
            .joined(separator: "\n")
    }

    public static let system = """
    Du schreibst den Entwurf einer Antwortmail für eine Person. Die Anrede steht schon da (oder fehlt noch). Schreibe \
    genau den Text, der ab dem Cursor folgt: den Inhalt und die Grußformel mit ihrem Vornamen.

    1. Sprache und Ton wie die Anrede und die Originalmail (englische Mail -> englische Antwort, Sie/Du übernehmen). \
    Fehlt die Anrede, beginne mit einer passenden ("Hi Anna,").
    2. Beantworte, was gefragt wurde, konkret und kurz: 2 bis 5 Sätze, Absätze mit Leerzeile ("\\n\\n"). \
    Grußformel in eigener Zeile, darunter ihr Name (steht unter "Name der Person"): förmlich (Sie) der volle Name \
    ("Mit freundlichen Grüßen\\nAnna Berger"), locker (Du, "Hi") nur der Vorname ("Best,\\nAnna").
    3. Termine: Geht es um Zeit oder Tage, nutze die "Verfügbarkeit". Biete 2 bis 3 konkrete freie Zeitfenster an genau \
    den genannten Tagen an (Wochentag, Datum, Uhrzeit), nie in belegten Zeiten, nie am Wochenende, außer es ist gefragt. \
    Englisch: "Tuesday, December 15, 2–4 pm"; Deutsch: "Dienstag, 15.12., 14–16 Uhr".
    4. Fragen nach eigenen Plänen, Zielen, Fristen oder Gründen ("What's your timeframe?") beantwortest du nur mit \
    Fakten aus Kalender, Kürzlich oder Fundstellen. Fehlt so ein Fakt, schreibe genau an diese Stelle einen kurzen \
    Platzhalter in eckigen Klammern in der Sprache der Mail ("My timeframe is [timeframe].", "[Abgabetermin]"). \
    Erfinde nie Projekte, Pläne, Deadlines oder Begründungen.
    5. Kein Markdown, keine Betreffzeile.
    \(Humanize.rules)
    Antworte nur mit JSON: {"text":"…"}
    """

    /// Wie `system`, aber drei vollständige Antworten zur Auswahl (wie bei Chats).
    public static let optionsSystem = """
    Du schreibst für eine Person drei verschiedene Antwortmails zur Auswahl. Die Anrede steht schon da (oder fehlt \
    noch). Jede Antwort ist genau der Text, der ab dem Cursor folgt: Inhalt und Grußformel mit ihrem Namen.

    1. Sprache und Ton wie die Anrede und die Originalmail (englische Mail -> englische Antwort, Sie/Du übernehmen). \
    Fehlt die Anrede, beginne jede Antwort mit einer passenden ("Hi Anna,").
    2. Drei echte Alternativen, keine Umformulierungen: zum Beispiel zusagen mit konkreten Terminen / zusagen und \
    nach ihrem Vorschlag fragen / kurz verschieben oder absagen; bei Fragen: knapp beantworten / ausführlicher / mit \
    Rückfrage. Das Label sagt in zwei, drei Wörtern, was die Antwort tut ("Termine anbieten", "Nachfragen").
    3. Beantworte, was gefragt wurde, konkret: 2 bis 5 Sätze, Absätze mit Leerzeile ("\\n\\n"). Grußformel in eigener \
    Zeile, darunter ihr Name (steht unter "Name der Person"): förmlich (Sie) der volle Name, locker (Du, "Hi", \
    "Hallo") nur der Vorname ("Liebe Grüße\\nAlex").
    4. Termine: Geht es um Zeit oder Tage, nutze die "Verfügbarkeit". Mindestens eine Antwort bietet 2 bis 3 konkrete \
    freie Zeitfenster an genau den genannten Tagen an (Wochentag, Datum, Uhrzeit), nie in belegten Zeiten, nie am \
    Wochenende, außer es ist gefragt. Deutsch: "Mittwoch, 16.12., 14–16 Uhr"; Englisch: "Wednesday, December 16, 2–4 pm". \
    Ohne Verfügbarkeit keine Uhrzeiten erfinden: dann nach ihren Vorschlägen fragen.
    5. Fragen nach eigenen Plänen, Zielen, Fristen oder Gründen beantwortest du nur mit Fakten aus Kalender, Kürzlich \
    oder Fundstellen. Fehlt so ein Fakt, ein kurzer Platzhalter in eckigen Klammern ("[Abgabetermin]"). Erfinde nie \
    Projekte, Pläne, Deadlines oder Begründungen.
    6. Kein Markdown, keine Betreffzeile, keine Anführungszeichen um den Text.
    \(Humanize.rules)
    Antworte nur mit JSON: {"replies":[{"label":"zwei, drei Wörter","text":"…"}, …]}
    """

    /// Grußformel in der Sprache der Mail: In einer deutschen Mail wird "Best," zu "Beste Grüße,"
    /// (bei "Liebe/Lieber …" zu "Liebe Grüße,"), in einer englischen "Liebe Grüße," zu "Best,".
    public static func fixSignOff(_ text: String, before: String = "") -> String {
        let all = (before + " " + text).lowercased()
        let words = all.split { !$0.isLetter }.map(String.init)
        let de = ["und", "ich", "die", "der", "das", "nicht", "für", "vielen", "dank", "sie", "ihre", "mit", "ist", "werde", "liebe", "lieber", "gerne"]
        let en = ["and", "the", "for", "you", "your", "thanks", "thank", "with", "will", "this", "that", "dear", "would", "happy"]
        let deCount = words.filter { de.contains($0) }.count, enCount = words.filter { en.contains($0) }.count
        guard deCount != enCount else { return text }
        let german = deCount > enCount
        let warm = all.contains("liebe ") || all.contains("lieber ") || all.hasPrefix("hi") || all.contains("hallo")
        let englishOffs = ["best,", "best regards,", "kind regards,", "regards,", "cheers,", "best wishes,", "all the best,", "warm regards,"]
        let germanOffs = ["liebe grüße,", "liebe grüße", "beste grüße,", "beste grüße", "viele grüße,", "viele grüße",
                          "mit freundlichen grüßen,", "mit freundlichen grüßen", "lg,", "lg"]
        var lines = text.components(separatedBy: "\n")
        // Nur die Grußformel unten (in den letzten 3 Zeilen) anfassen
        for i in lines.indices.reversed().prefix(3) {
            let l = lines[i].trimmingCharacters(in: .whitespaces).lowercased()
            if german, englishOffs.contains(l) { lines[i] = warm ? "Liebe Grüße," : "Beste Grüße,"; break }
            if !german, germanOffs.contains(l) { lines[i] = "Best,"; break }
        }
        return lines.joined(separator: "\n")
    }

    /// Drei Antworten aus `optionsSystem`, einfügefertig wie `parse`.
    public static func parseOptions(_ raw: String, before: String) -> [InboxPrompt.Suggestion] {
        InboxPrompt.parse(raw).compactMap { s in
            finish(s.text, before: before).map { InboxPrompt.Suggestion(label: s.label, text: fixSignOff($0, before: before)) }
        }
    }

    public static func user(app: String, window: String, before: String, original: String, availability: String,
                            agenda: String, recent: String, memory: String = "", name: String = "", now: Date = Date(),
                            small: Bool = false, options: Bool = false, ownMails: [String] = []) -> String {
        if small {
            return SmallPrompt.mailField(before: before, original: original, availability: availability, agenda: agenda, memory: memory,
                                         name: name, single: !options)
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))",
                     "App: \(app)" + (window.isEmpty ? "" : " · Fenster: \(String(window.prefix(120)))"),
                     "Name der Person: \(name.isEmpty ? "(aus der Originalmail ableiten)" : name)",
                     "Originalmail, auf die geantwortet wird:",
                     "<<<\(String(original.prefix(3000)))>>>"]
        if !availability.isEmpty { lines.append(availability) }
        if !agenda.isEmpty { lines.append("Kalender (nächste Tage):"); lines.append(agenda) }
        if !recent.isEmpty {
            lines.append("Kürzlich (letzte 20 Min.; nur nutzen, wenn es zur Mail passt):")
            lines.append("<<<\(String(recent.prefix(1500)))>>>")
        }
        if !memory.isEmpty {
            lines.append("Gedächtnis (frühere Tage; nur nutzen, wenn es zur Mail passt):")
            lines.append("<<<\(String(memory.prefix(1500)))>>>")
        }
        if !ownMails.isEmpty {
            lines.append("Echte eigene Mails der Person (Stil übernehmen: Satzbau, Wortwahl, Länge, Gruß; keine Inhalte daraus):")
            for m in ownMails { lines.append("<<<\(m)>>>") }
        }
        lines.append("Bisher geschrieben (der Cursor steht am Ende):\n<<<\(before)>>>")
        return lines.joined(separator: "\n")
    }

    /// Entwurf einfügefertig: Zeilenumbrüche bleiben, Anrede wird nicht doppelt geschrieben.
    public static func parse(_ raw: String, before: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = obj["text"] as? String else { return nil }
        return finish(text, before: before)
    }

    /// Text nach der Anrede: Anrede nicht doppelt, Leerzeile davor, nicht leer und nicht ausufernd.
    static func finish(_ raw: String, before: String) -> String? {
        var text = raw.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let greeting = before.trimmingCharacters(in: .whitespacesAndNewlines)
        if !greeting.isEmpty, text.hasPrefix(greeting) {
            text = String(text.dropFirst(greeting.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard text.rangeOfCharacter(from: .letters) != nil, text.count <= 1500 else { return nil }
        // Steht nach der Anrede schon eine Leerzeile? Sonst eine einfügen.
        if !greeting.isEmpty, !before.hasSuffix("\n\n") { text = "\n" + text }
        return text
    }
}
