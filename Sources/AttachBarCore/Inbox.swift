import Foundation
import NaturalLanguage

/// Nachrichten-Zentrale: offene Unterhaltungen aus WhatsApp, iMessage und Mail an einem Ort, mit Antwortvorschlägen
/// im Ton, in dem die Person mit genau diesem Menschen schreibt. Alles hier lebt nur im Speicher.
public enum Channel: String, Codable, Sendable, CaseIterable {
    case whatsapp, imessage, mail

    public var label: String {
        switch self {
        case .whatsapp: return "WhatsApp"
        case .imessage: return "iMessage"
        case .mail: return "Mail"
        }
    }
}

public struct InboxMessage: Equatable, Sendable, Codable {
    public let id: String
    public let sender: String      // Anzeigename (bei eigenen Nachrichten leer)
    public let text: String
    public let date: Date
    public let isFromMe: Bool
    /// Bild in der Nachricht (Foto, Screenshot, Sticker): Pfad der Datei auf dem Mac, falls geladen.
    public var imagePath: String?
    /// Lokale Beschreibung des Bildes (Apple Vision): was zu sehen ist und welcher Text darin steht.
    public var imageNote: String?
    /// Gruppe: an wen die Nachricht geht, wenn die Quelle es weiß (Erwähnung per Kennung, Antwort auf eine Nachricht).
    public var addressed: Addressing.Target?
    /// Textstücke zwischen Erwähnungen, um die Nachricht auf dem Bildschirm wiederzufinden (Namen stehen dort anders).
    public var screenParts: [String]?

    public init(id: String, sender: String, text: String, date: Date, isFromMe: Bool,
                imagePath: String? = nil, imageNote: String? = nil) {
        self.id = id; self.sender = sender; self.text = text; self.date = date; self.isFromMe = isFromMe
        self.imagePath = imagePath; self.imageNote = imageNote
    }

    /// Text für das Modell: Platzhalter wie "[Image]" werden durch die Bildbeschreibung ersetzt,
    /// eine Bildunterschrift bleibt stehen und bekommt die Beschreibung angehängt.
    public var promptText: String {
        guard let note = imageNote, !note.isEmpty else { return text }
        let image = "[Bild: \(note)]"
        return ChatImages.isPlaceholder(text) ? image : text + " " + image
    }
}

/// Bilder in Chats: welche Bilder das Modell sehen soll und wie sie als Text beschrieben werden.
public enum ChatImages {
    public static let placeholders: Set<String> = ["[Image]", "[Sticker]", "[Attachment]"]

    public static func isPlaceholder(_ text: String) -> Bool { placeholders.contains(text) }

    /// Die neuesten Bilder der anderen Person, auf die es für eine Antwort ankommt: zuerst die aus den
    /// unbeantworteten Nachrichten, sonst die aus den letzten Nachrichten. Älteste zuerst.
    public static func relevant(_ c: Conversation, max: Int = 3, lookback: Int = 8) -> [InboxMessage] {
        let open = c.unanswered.filter { $0.imagePath != nil }
        let recent = c.messages.suffix(lookback).filter { !$0.isFromMe && $0.imagePath != nil }
        return Array((open.isEmpty ? recent : open).suffix(max))
    }

    /// Kurzbeschreibung aus der lokalen Analyse, z. B. "Sticker · Text im Bild: \"Happy Birthday\"" oder
    /// "Foto, erkannt: dog, beach".
    public static func note(labels: [String], text: String, isSticker: Bool) -> String {
        var parts: [String] = []
        let ignored: Set<String> = ["structure", "material", "textile", "liquid", "consumer electronics"]
        let words = text.split(whereSeparator: \.isWhitespace)
        let isDocument = words.count >= 25 || labels.contains("document") || labels.contains("screenshot")
        let kind = isSticker ? "Sticker" : isDocument ? "Screenshot oder Dokument" : "Foto"
        let shown = labels.filter { !ignored.contains($0) && !(isDocument && ["document", "screenshot", "text"].contains($0)) }.prefix(6)
        parts.append(shown.isEmpty ? kind : "\(kind), erkannt: \(shown.joined(separator: ", "))")
        let clean = words.joined(separator: " ")
        if !clean.isEmpty {
            let cut = clean.count > 500 ? String(clean.prefix(500)) + " …" : clean
            parts.append("Text im Bild: \"\(cut)\"")
        }
        return parts.joined(separator: " · ")
    }
}

public struct Conversation: Equatable, Sendable, Identifiable, Codable {
    public var id: String { channel.rawValue + ":" + chatID }
    public let channel: Channel
    /// Kennung in der Quelle (WhatsApp-JID, iMessage-Chat-GUID, Mail-Konversation).
    public let chatID: String
    public var name: String
    public var isGroup: Bool
    /// Adresse zum Antworten (Telefonnummer, Mail-Adresse); bei Gruppen leer.
    public var handle: String
    /// Die letzten Nachrichten, älteste zuerst.
    public var messages: [InboxMessage]
    /// Für das Ton-Profil: eigene Nachrichten an diese Person (auch ältere), neueste zuletzt.
    public var ownHistory: [String]
    public var muted: Bool
    /// Mail: Betreff, Konto (eigene Adresse) und weitere Empfänger, die eine Antwort an alle bekäme.
    public var subject: String
    public var account: String
    public var others: [String]
    /// Mail: `ownHistory` sind eigene Mails an andere, weil es an diese Person noch keine gibt.
    /// nil = nicht bekannt (Chats: immer dieser Chat).
    public var historyIsGeneral: Bool?
    /// Mail: frühere Mails mit derselben Person zu anderen Themen (beide Richtungen), älteste zuerst.
    public var related: [InboxMessage]?

    public init(channel: Channel, chatID: String, name: String, isGroup: Bool, handle: String,
                messages: [InboxMessage], ownHistory: [String] = [], muted: Bool = false,
                subject: String = "", account: String = "", others: [String] = []) {
        self.channel = channel; self.chatID = chatID; self.name = name; self.isGroup = isGroup; self.handle = handle
        self.messages = messages; self.ownHistory = ownHistory; self.muted = muted
        self.subject = subject; self.account = account; self.others = others
    }

    public var last: InboxMessage? { messages.last }

    /// Die Nachrichten der anderen seit der letzten eigenen (das, worauf geantwortet werden soll).
    public var unanswered: [InboxMessage] {
        var out: [InboxMessage] = []
        for m in messages.reversed() {
            if m.isFromMe { break }
            out.insert(m, at: 0)
        }
        return out
    }

    /// Wartet seit (Zeitpunkt der ersten unbeantworteten Nachricht).
    public var waitingSince: Date? { unanswered.first?.date }
}

public enum Inbox {
    /// Reine Abschlüsse brauchen keine Antwort ("ok", "danke!", "👍", "haha").
    static let closers: Set<String> = ["ok", "okay", "oki", "k", "kk", "passt", "super", "top", "perfekt", "danke", "dankeschön",
                                       "danke dir", "danke schön", "vielen dank", "thanks", "thank you", "thx", "ty", "cool",
                                       "nice", "gut", "alles klar", "alles gut", "jo", "ja", "jap", "yes", "haha", "hahaha", "lol",
                                       "gerne", "gern", "sehr gut", "great", "sounds good", "klingt gut", "bis dann", "bis später",
                                       "gute nacht", "good night", "ciao", "tschüss", "bye", "liebe grüße", "lg", "vg", "mfg",
                                       "done", "erledigt", "kommt", "läuft", "lauft", "lfg", "omw", "unterwegs", "bin da",
                                       "bin unterwegs", "haha nice", "sehr nice", "geil", "stark", "word", "true", "same"]

    public static func isCloser(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        // Nur Emojis, Sticker, Reaktionen
        if t.unicodeScalars.allSatisfy({ $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x238C
            || CharacterSet.whitespacesAndNewlines.contains($0) || $0.value == 0xFE0F || $0.value == 0x200D }) { return true }
        // Jeder Teil ist ein Abschluss ("Super, danke! 👍", "ok passt")
        let noEmoji = String(String.UnicodeScalarView(t.unicodeScalars.filter { !$0.properties.isEmojiPresentation && $0.value != 0xFE0F }))
        let parts = noEmoji.components(separatedBy: CharacterSet(charactersIn: ",.!;:-–")).map {
            $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters).union(.symbols))
        }.filter { !$0.isEmpty }
        guard !parts.isEmpty, parts.count <= 4 else { return parts.isEmpty }
        return parts.allSatisfy { part in
            closers.contains(part) || part.split(separator: " ").allSatisfy { closers.contains(String($0)) }
        }
    }

    /// Braucht die Unterhaltung eine Antwort? Letzte Nachricht von jemand anderem, nicht zu alt, nicht nur ein
    /// Abschluss. In Gruppen nur, wenn die Person angesprochen ist (Name oder @) oder eine Frage an alle geht.
    public static func needsReply(_ c: Conversation, myNames: [String], now: Date = Date(), maxAge: TimeInterval? = nil) -> Bool {
        // Mails, die über eine Woche liegen, sind gerade die vergessenen
        let maxAge = maxAge ?? (c.channel == .mail ? 14 : 7) * 86400
        guard !c.muted, let last = c.last, !last.isFromMe, now.timeIntervalSince(last.date) <= maxAge else { return false }
        let open = c.unanswered
        guard !open.allSatisfy({ isCloser($0.text) }) else { return false }
        // Kurze Aussage ohne Frage, die schon über 12 Stunden liegt ("Ja in 1min", "bin gleich da"): erledigt sich von selbst
        let joined = open.map(\.text).joined(separator: " ")
        if !joined.contains("?"), joined.split(separator: " ").count <= 4, now.timeIntervalSince(last.date) > 12 * 3600 { return false }
        // Kanäle, Newsletter, Broadcasts: nie selbst geschrieben, aber viele Nachrichten
        if c.ownHistory.isEmpty, open.count >= 6 { return false }
        if c.isGroup {
            // Nur wenn eine der letzten Nachrichten der letzten 3 Tage an einen selbst oder ausdrücklich an alle geht.
            // Eine Erwähnung von jemand anderem zählt nie, auch wenn der eigene Name darin vorkommt.
            let recent = open.suffix(5).filter { now.timeIntervalSince($0.date) <= 3 * 86400 }
            let given = Addressing.givenNames(myNames)
            return recent.contains { m in
                switch Addressing.of(m, in: c, myNames: myNames) {
                case .me, .everyone: return true
                case .other: return false
                case nil: return !given.isDisjoint(with: m.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
                }
            }
        }
        // Mail an mehrere, die jemand anderen anspricht ("Hallo Tom, kannst du …")
        return !Addressing.mailIsForOther(c, myNames: myNames)
    }

    /// Reihenfolge: direkte Fragen und lange Wartezeit zuerst, Gruppen zuletzt.
    public static func priority(_ c: Conversation, now: Date = Date()) -> Double {
        let open = c.unanswered
        let text = open.map(\.text).joined(separator: " ")
        var p = 0.0
        if text.contains("?") { p += 2 }
        if c.channel == .mail { p += MailTriage.isJustInfo(c) ? -1.5 : 0.5 }
        if c.isGroup { p -= 1.5 }
        let hours = c.waitingSince.map { now.timeIntervalSince($0) / 3600 } ?? 0
        p += min(3, log(1 + hours))          // wer länger wartet, kommt nach oben (gedeckelt)
        if hours > 72 { p -= 1 }             // sehr Altes wieder etwas nach unten
        p += min(1, Double(open.count) * 0.25)
        return p
    }

    /// "vor 3 Std.", "gestern", "vor 4 Tagen".
    public static func waitingLabel(_ since: Date, now: Date = Date()) -> String {
        let m = Int(now.timeIntervalSince(since) / 60)
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        let h = m / 60
        if h < 24 { return "\(h) h ago" }
        let d = h / 24
        return d == 1 ? "yesterday" : "\(d) days ago"
    }
}

/// Wie die Person mit einem bestimmten Menschen schreibt, nur aus ihren eigenen Nachrichten berechnet (auf dem Gerät).
public struct ToneProfile: Equatable, Sendable, Codable {
    public enum Address: String, Codable, Sendable { case du, sie, unknown }

    public var sampleCount = 0
    public var language = "de"
    public var address = Address.unknown
    public var medianWords = 0
    public var emojiRate = 0.0          // Anteil Nachrichten mit Emoji
    public var lowercaseStart = 0.0     // Anteil Nachrichten, die klein beginnen
    public var endsWithPeriod = 0.0
    public var greeting = ""            // häufigste Begrüßung ("Hey", "Hi Anna", "Hallo")
    public var signOff = ""             // häufigster Schluss ("LG", "Beste Grüße")
    public var topEmojis: [String] = []
    public var examples: [String] = []
    /// Anteil eigener Nachrichten mit Begrüßung bzw. Grußformel am Ende.
    public var greetingRate = 0.0
    public var signOffRate = 0.0
    /// Namen aus den eigenen Begrüßungen ("Hi Jana," -> "jana"): zeigt, an wen der Verlauf ging.
    public var greetedNames: [String] = []
    /// Von der Quelle bekannt: eigene Mails an andere (true) oder an genau diese Person (false).
    public var general: Bool?

    public init() {}

    public static func build(for c: Conversation) -> ToneProfile {
        var p = build(from: c.ownHistory)
        p.general = c.historyIsGeneral
        return p
    }

    static let greetings = ["hey", "hi", "hallo", "hello", "moin", "servus", "liebe", "lieber", "sehr geehrte", "sehr geehrter",
                            "guten morgen", "guten tag", "dear", "yo", "na"]
    static let signOffs = ["lg", "liebe grüße", "viele grüße", "beste grüße", "best", "best regards", "cheers", "vg", "mfg",
                           "mit freundlichen grüßen", "danke dir", "bis dann", "bis später", "xx", "grüße"]

    public static func build(from own: [String]) -> ToneProfile {
        var p = ToneProfile()
        let msgs = own.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 }.suffix(200)
        p.sampleCount = msgs.count
        guard !msgs.isEmpty else { return p }
        let n = Double(msgs.count)
        let words = msgs.map { $0.split(whereSeparator: \.isWhitespace).count }.sorted()
        p.medianWords = words[words.count / 2]

        func hasEmoji(_ s: String) -> Bool { s.unicodeScalars.contains { $0.properties.isEmojiPresentation } }
        p.emojiRate = Double(msgs.filter(hasEmoji).count) / n
        p.lowercaseStart = Double(msgs.filter { $0.first?.isLowercase == true }.count) / n
        p.endsWithPeriod = Double(msgs.filter { $0.hasSuffix(".") }.count) / n
        var emojiCount: [String: Int] = [:]
        for m in msgs {
            for s in m.unicodeScalars where ToneSignals.isEmoji(s) && !(0x1F3FB...0x1F3FF).contains(s.value) {
                // ❤ & co. brauchen das Emoji-Zeichen dahinter, sonst erscheinen sie als Text
                emojiCount[String(s) + (s.properties.isEmojiPresentation ? "" : "\u{FE0F}"), default: 0] += 1
            }
        }
        p.topEmojis = emojiCount.sorted { $0.value > $1.value }.prefix(3).map(\.key)

        // Du oder Sie (Großgeschriebenes "Sie/Ihnen/Ihr" mitten im Satz zählt als Sie)
        var du = 0, sie = 0
        for m in msgs {
            let tokens = m.split(whereSeparator: { !$0.isLetter }).map(String.init)
            for (i, t) in tokens.enumerated() {
                let l = t.lowercased()
                if ["du", "dich", "dir", "dein", "deine", "deinen", "deinem", "deiner", "euch", "ihr"].contains(l), t.first?.isLowercase == true { du += 1 }
                if i > 0, ["Sie", "Ihnen", "Ihr", "Ihre", "Ihren", "Ihrem", "Ihrer"].contains(t) { sie += 1 }
            }
        }
        p.address = du > sie * 2 && du > 0 ? .du : sie > du && sie > 0 ? .sie : .unknown

        // Sprache je Nachricht und Mehrheit: zusammengeklebte Texte (Deutsch, Englisch, Signaturen) erkennt die
        // Spracherkennung sonst gern falsch, etwa als Französisch
        var votes: [String: Int] = [:]
        for m in msgs.suffix(40) { if let l = InboxPrompt.language(of: InboxPrompt.ownPart(m)) { votes[l, default: 0] += 1 } }
        if let top = votes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) {
            p.language = top.key
        } else {
            let r = NLLanguageRecognizer()
            r.languageConstraints = [.german, .english, .french, .spanish, .italian]
            r.processString(msgs.suffix(40).joined(separator: "\n"))
            p.language = r.dominantLanguage?.rawValue ?? "de"
        }

        func most(_ options: [String], at: (String) -> String) -> String {
            var count: [String: Int] = [:]
            for m in msgs {
                let part = at(m).lowercased()
                if let o = options.first(where: { part.hasPrefix($0) || part.hasSuffix($0) }) { count[o, default: 0] += 1 }
            }
            guard let best = count.max(by: { $0.value < $1.value }), Double(best.value) >= max(2, n * 0.15) else { return "" }
            return best.key
        }
        p.greeting = most(greetings) { String($0.prefix(20)) }
        var offCount: [String: Int] = [:]
        for m in msgs {
            let tail = m.split(separator: "\n").suffix(3).map { $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)).lowercased() }
            let whole = String(m.suffix(30)).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).lowercased()
            // Auch im selben Absatz hinter dem letzten Satz: "… Freu mich. Liebe Grüße, Alex"
            let segment = ToneSignals.lastSegment(m).lowercased()
            if let o = signOffs.first(where: { o in tail.contains { $0.hasPrefix(o) } || whole.hasSuffix(o) || segment.hasPrefix(o) }) {
                offCount[o, default: 0] += 1
            }
        }
        if let best = offCount.max(by: { $0.value < $1.value }), Double(best.value) >= max(2, n * 0.15) { p.signOff = best.key }
        p.greetingRate = Double(msgs.filter { ToneSignals.hasGreeting($0) }.count) / n
        p.signOffRate = Double(msgs.filter { ToneSignals.hasSignOff($0) }.count) / n
        var names: [String: Int] = [:]
        for m in msgs where ToneSignals.hasGreeting(m) {
            if let name = ToneSignals.greetedName(m) { names[name, default: 0] += 1 }
        }
        p.greetedNames = names.sorted { $0.value > $1.value }.map(\.key)
        // Beispiele: die letzten eigenen Nachrichten mit etwas Inhalt
        p.examples = Array(msgs.filter { $0.split(separator: " ").count >= 3 }.suffix(5).map { String($0.prefix(350)) })
        return p
    }

    /// Kurzbeschreibung für die Anzeige ("du · kurz · locker · 🙂").
    public var summary: String {
        guard sampleCount > 0 else { return "no history yet" }
        var parts: [String] = []
        switch address { case .du: parts.append("informal (du)"); case .sie: parts.append("formal (Sie)"); case .unknown: break }
        if language != "de" { parts.append(language.uppercased()) }
        parts.append(medianWords <= 6 ? "very short" : medianWords <= 15 ? "short" : medianWords <= 40 ? "medium" : "long")
        if lowercaseStart > 0.6 { parts.append("lowercase") }
        if emojiRate > 0.25 { parts.append(topEmojis.first ?? "Emojis") } else if emojiRate < 0.05 { parts.append("no emojis") }
        if !greeting.isEmpty { parts.append("\"\(greeting.capitalized)\"") }
        return parts.joined(separator: " · ")
    }

    /// Ging der Verlauf an genau diese Person? nil = nicht erkennbar (keine Namen in den Begrüßungen).
    /// Mails ohne eigenen Verlauf mit der Person bekommen allgemeine eigene Mails; deren "Hi Jana" sagt nichts
    /// darüber, wie man einen neuen, förmlichen Kontakt anschreibt.
    public func isWith(_ name: String) -> Bool? {
        if let general { return !general }
        guard !greetedNames.isEmpty else { return nil }
        let parts = Set(ToneSignals.nameTokens(name))
        guard !parts.isEmpty else { return nil }
        return greetedNames.contains { parts.contains($0) }
    }

    /// Block für das Modell.
    /// `mails`: passende eigene Mails als Vorbild statt der letzten Nachrichten.
    public func promptText(name: String, mails: [String] = []) -> String {
        guard sampleCount > 0 else { return "Noch keine eigenen Nachrichten an \(name): Ton der anderen Person spiegeln (Anrede, Begrüßung, Schluss, Länge), eher kurz." }
        let general = isWith(name) == false
        var lines = [general
            ? "Noch kein eigener Verlauf mit \(name). So schreibt die Person allgemein (\(sampleCount) eigene Nachrichten an andere; nur für Länge und Wortwahl, Anrede und Förmlichkeit richten sich nach \(name)):"
            : "So schreibt die Person an \(name) (aus \(sampleCount) eigenen Nachrichten):"]
        if !general { lines.append("- Anrede: " + (address == .du ? "du" : address == .sie ? "Sie" : "unklar, Anrede vermeiden")) }
        lines.append("- Sprache: \(language)")
        lines.append("- Länge: meist etwa \(max(1, medianWords)) Wörter")
        lines.append("- Beginnt klein: \(Int(lowercaseStart * 100)) %, endet mit Punkt: \(Int(endsWithPeriod * 100)) %")
        lines.append("- Emojis: in \(Int(emojiRate * 100)) % der Nachrichten" + (topEmojis.isEmpty ? "" : " (meist \(topEmojis.joined(separator: " ")))"))
        if !general {
            lines.append("- Begrüßung am Anfang: in \(Int(greetingRate * 100)) % der Nachrichten" + (greeting.isEmpty ? "" : " (oft \"\(greeting)\")"))
            lines.append("- Grußformel am Ende: in \(Int(signOffRate * 100)) % der Nachrichten" + (signOff.isEmpty ? "" : " (oft \"\(signOff)\")"))
        }
        if !mails.isEmpty {
            lines.append(general ? "Echte eigene Mails an andere (nur der Stil zählt, keine Inhalte, Namen oder Termine daraus übernehmen):"
                : "Echte eigene Mails an \(name) (so klingt die Person: Anrede, Satzbau, Wortwahl, Länge und Gruß übernehmen, aber keine Inhalte oder Termine daraus):")
            for m in mails { lines.append("<<<\(m)>>>") }
        } else if !examples.isEmpty {
            lines.append(general ? "Beispiele (eigene Nachrichten an andere Personen):" : "Beispiele (echte eigene Nachrichten an \(name)):")
            for e in examples { lines.append("  » \(e)") }
        }
        return lines.joined(separator: "\n")
    }
}

/// Damit Antworten klingen wie selbst getippt und nicht wie von einer KI.
public enum Humanize {
    /// Gedankenstriche (lang und mit Leerzeichen kurz) durch Kommas ersetzen.
    public static func noDashes(_ s: String) -> String {
        s.replacingOccurrences(of: " — ", with: ", ").replacingOccurrences(of: "—", with: ", ")
            .replacingOccurrences(of: " – ", with: ", ")
    }

    public static let rules = """
    Klinge wie ein Mensch, der schnell selbst tippt, nicht wie eine KI: einfache, kurze Sätze in Alltagssprache, \
    so wie in den echten Beispielen der Person. Direkt sagen, was Sache ist. Nicht den Inhalt der anderen Nachricht \
    nacherzählen oder bewerten ("Ihr Vorschlag ist ideal und wird den Ablauf deutlich verbessern" -> \
    "Danke, so machen wir es."). Höchstens ein Dank. Keine Superlative und \
    Floskeln wie "ideal", "perfekt", "deutlich", "hervorragend", "ich freue mich sehr", "herzlichen Dank für Ihre \
    schnelle und hilfreiche Rückmeldung", "gerne stehe ich für Rückfragen zur Verfügung", "ich hoffe, es geht \
    Ihnen gut", und kein Amtsdeutsch: nicht "ich nehme das Angebot für das Interview an, ich wähle den Termin am \
    Freitag", sondern "danke dir, Freitag um 13 Uhr passt mir gut"; englisch nicht "I hope this email finds you well", "perfect", "definitely", "greatly appreciate", \
    "I wanted to reach out", "sounds great and will help me a lot". Keine Gedankenstriche. Lieber etwas knapp \
    als zu glatt.
    """
}

/// Drei Antwortvorschläge für eine Unterhaltung in der Nachrichten-Zentrale.
public enum InboxPrompt {
    public static let system = """
    Du bereitest für eine Person Antworten auf Nachrichten vor, die sie noch nicht beantwortet hat. Sie wählt einen \
    Vorschlag, kann ihn ändern und schickt ihn mit einem Klick ab. Schreibe also genau den Text, den sie senden würde.

    1. Ton exakt wie im Ton-Profil: Anrede (du/Sie), Länge, Groß-/Kleinschreibung, Emojis, Begrüßung und \
    Schluss so, wie die Person mit genau diesem Menschen schreibt. Die Beispiele zeigen ihren echten Stil.
    Sprache: steht unten eine "Antwortsprache", gilt sie für alle drei Vorschläge, auch wenn Profil oder Beispiele \
    eine andere Sprache zeigen. Begrüßung und Schluss dann in diese Sprache übertragen ("Dear Dr. X" wird \
    "Liebe Frau Dr. X", "Best" wird "Beste Grüße").
    2. Drei verschiedene Vorschläge, die echte Alternativen sind (zum Beispiel zusagen / absagen oder verschieben / \
    nachfragen; bei einer Neuigkeit: kurz reagieren / ausführlicher / mit Rückfrage). Jeder ist für sich vollständig. \
    Nicht dreimal dasselbe mit anderen Worten. Das Label sagt in zwei, drei Wörtern, was die Antwort tut \
    ("Zusagen", "Später melden", "Nachfragen").
    3. Fakten nur aus Verlauf, Kalender, Verfügbarkeit und Gedächtnis. Fragt jemand nach Zeit: entscheide nach dem \
    Kalender (belegt -> absagen und freie Zeit anbieten; frei -> zusagen). Nichts erfinden: keine Orte, Zahlen, \
    Links oder Zusagen, die nirgends stehen. Ist etwas offen, das nur die Person weiß: in Mails ein Platzhalter in \
    eckigen Klammern ([Uhrzeit]); in Chats keine Platzhalter, dann offen formulieren ("ich frag mal und sag dir \
    bescheid"). Bietet jemand eine Auswahl an ("Dienstag oder Donnerstag?"), wählen die Vorschläge aus genau diesen \
    Optionen, nach Kalender; keine Absage erfinden, wenn der Kalender frei ist.
    4. Geh konkret auf den Verlauf ein, nicht allgemein. Beziehe dich auf die Sache selbst (die Klausur, das Deck, \
    die Party am Samstag), nicht nur "klingt gut" oder "danke dir". Baut die letzte Nachricht auf Früherem auf \
    ("so, überstanden!", "kam noch nicht an", "und?"), lies weiter oben nach, worum es geht, und nimm darauf Bezug. \
    Mehrere unbeantwortete Nachrichten oder Fragen: jede beantworten, in einer Antwort. Hat die Person selbst früher \
    etwas versprochen ("ich schick dir heute abend…"), greif das auf. Mindestens zwei der drei Vorschläge nennen \
    die Sache beim Namen ("wie lief die klausur?" statt nur "und?"). Lies genau, wem was gehört und wer was \
    will: "unsere boxen sind kaputt" sind die Boxen der anderen Person, nicht deine.
    5. Mails: vollständig mit Anrede und Gruß wie in den echten eigenen Mails, Zeilenumbrüche mit \\n. Antworte auf die \
    neueste Mail der anderen Person, nicht auf ältere im Verlauf. Nutze den Verlauf: was schon gesagt, geschickt oder \
    zugesagt wurde, weder noch einmal fragen noch noch einmal ankündigen, und achte darauf, wer was zugesagt hat. \
    "Früherer Austausch" ist nur Hintergrund: höchstens erwähnen, wenn die neueste Mail sich darauf bezieht. Chats: kein Gruß am Ende, außer \
    das Profil zeigt einen.
    6. Kein Markdown, keine Anführungszeichen um den Text.
    7. Gruppen: antworte nur auf die Nachrichten, die unten als "An dich" stehen. Was andere untereinander besprechen \
    oder jemand anderen fragen, beantwortest du nicht.
    8. Bilder: "[Bild: …]" im Verlauf beschreibt ein geschicktes Foto, einen Screenshot oder Sticker (lokal \
    erkannt, kann ungenau sein). Liegen Bilder bei, gehören sie in derselben Reihenfolge zu diesen Nachrichten: \
    schau sie dir genau an. Fragt jemand etwas zum Bild ("was meinst du?", "welches nehmen?", "kannst du das \
    lesen?"), beantworte genau das, konkret mit dem, was zu sehen ist. Erfinde nichts, was weder im Bild noch \
    in der Beschreibung steht.
    \(Humanize.rules)
    Antworte nur mit JSON: {"replies":[{"label":"zwei, drei Wörter","text":"…"}, …]}
    """

    public static func user(_ c: Conversation, tone: ToneProfile, myName: String, agenda: String, availability: String,
                            memory: String, now: Date = Date(), small: Bool = false, notes: String = "", draft: String = "") -> String {
        if small { return SmallPrompt.replies(c, tone: tone, myName: myName, agenda: agenda, availability: availability, memory: memory, now: now, notes: notes) }
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        let short = DateFormatter()
        short.locale = Locale(identifier: "de_DE")
        short.dateFormat = "d.M. HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))",
                     "Kanal: \(c.channel.label)" + (c.isGroup ? " (Gruppe)" : ""),
                     "Unterhaltung mit: \(c.name)" + (c.channel == .mail && !c.subject.isEmpty ? " · Betreff: \(c.subject)" : ""),
                     "Die Person heißt: \(myName)",
                     "Verlauf (älteste zuerst; \"Ich\" ist die Person):"]
        var total = 0
        var block: [String] = []
        for m in c.messages.reversed() {
            let who = m.isFromMe ? "Ich" : (m.sender.isEmpty ? c.name : m.sender)
            let line = "[\(short.string(from: m.date))] \(who): \(String(m.promptText.prefix(c.channel == .mail ? 3000 : 900)))"
            if total + line.count > (c.channel == .mail ? 9000 : 6000), !block.isEmpty { break }
            block.insert(line, at: 0)
            total += line.count
        }
        lines.append("<<<\n" + block.joined(separator: "\n") + "\n>>>")
        if c.channel == .mail, let related = c.related, !related.isEmpty {
            lines.append("Früherer Austausch mit \(c.name) zu anderen Themen (nur Hintergrund):")
            for m in related.suffix(4) {
                lines.append("[\(short.string(from: m.date))] \(m.isFromMe ? "Ich" : c.name): \(String(m.text.replacingOccurrences(of: "\n", with: " ").prefix(450)))")
            }
        }
        let question = c.unanswered.map(\.text).joined(separator: "\n")
        lines.append(tone.promptText(name: c.name, mails: c.channel != .mail ? [] : MailStyle.examples(
            c.ownHistory, question: question, language: replyLanguage(c), address: address(c, tone: tone))))
        lines += toneRules(c, tone: tone)
        if let lang = replyLanguage(c) {
            lines.append("Antwortsprache: \(languageName(lang)) (die letzte Nachricht von \(c.name) ist auf \(languageName(lang))). "
                + "Alle Vorschläge auf \(languageName(lang)).")
        }
        if !availability.isEmpty { lines.append(availability) }
        if !agenda.isEmpty { lines.append("Kalender (nächste Tage):\n" + agenda) }
        if !memory.isEmpty { lines.append("Gedächtnis (frühere Links, Nachrichten, Fakten; nur wenn passend):\n" + memory) }
        if c.isGroup {
            let mine = Addressing.forMe(c, myNames: myName.split(separator: " ").map(String.init), now: now)
            for m in mine { lines.append("An dich\(m.sender.isEmpty ? "" : " von \(m.sender)"): \(String(m.promptText.prefix(500)))") }
            lines.append("Schlage drei Antworten " + (mine.isEmpty ? "auf die letzte Nachricht vor." : "genau darauf vor."))
        } else if !notes.isEmpty {
            lines.append(MailNotes.task(notes, c, draft: draft))
        } else if c.isFollowUp {
            lines.append(FollowUp.task(c))
        } else if c.channel == .mail {
            lines.append("Schlage drei Antworten auf die neueste Mail von \(c.name) vor.")
        } else {
            lines.append("Schlage drei Antworten auf die unbeantworteten Nachrichten von \(c.name) vor.")
        }
        return lines.joined(separator: "\n")
    }

    /// Du oder Sie für diese Antwort: wie die Person selbst mit diesem Menschen schreibt; ohne eigenen Verlauf mit ihm
    /// (oder nur allgemeine Mails an andere) so, wie er sie anredet. nil = offen oder nicht Deutsch.
    public static func address(_ c: Conversation, tone: ToneProfile) -> ToneProfile.Address? {
        if let lang = replyLanguage(c), lang != "de" { return nil }
        if tone.isWith(c.name) != false, tone.sampleCount >= 2, tone.address != .unknown { return tone.address }
        if c.isGroup { return nil }
        switch ToneSignals.address(c.unanswered.map(\.text).joined(separator: "\n")) {
        case .du: return .du
        case .sie: return .sie
        case .none:
            // "Guten Tag … Mit freundlichen Grüßen" ohne ein einziges "Sie": trotzdem förmlich
            guard c.channel == .mail, let t = c.unanswered.last?.text.lowercased() else { return nil }
            return ["mit freundlichen grüßen", "mit freundlichen grüssen", "sehr geehrte", "freundliche grüße"].contains { t.contains($0) } ? .sie : nil
        }
    }

    /// Feste Vorgaben aus dem Verlauf, die das Modell sonst gern übergeht (Anrede, Begrüßung und Schluss im Chat,
    /// Förmlichkeit eines neuen Kontakts).
    static func toneRules(_ c: Conversation, tone: ToneProfile) -> [String] {
        var out: [String] = []
        if let a = address(c, tone: tone) {
            out.append(a == .sie ? "Anrede in allen Vorschlägen: Sie (Ihnen, Ihr), nie du." : "Anrede in allen Vorschlägen: du (dir, dich, dein), nie Sie.")
        }
        let own = tone.isWith(c.name) != false && tone.sampleCount >= 3
        if c.channel != .mail, own {
            if tone.greetingRate < 0.15 { out.append("Keine Begrüßung am Anfang (die Person begrüßt in diesem Chat nie).") }
            if tone.signOffRate < 0.15 { out.append("Kein Gruß und kein Name am Ende (so schreibt die Person in diesem Chat nie).") }
            if tone.signOffRate >= 0.5, !tone.signOff.isEmpty { out.append("Am Ende wie immer \"\(tone.signOff)\" mit Namen, im selben Absatz.") }
            if tone.lowercaseStart >= 0.7 { out.append("Alles klein schreiben, wie die Person es hier tut.") }
            if tone.emojiRate == 0, tone.sampleCount >= 6 { out.append("Keine Emojis.") }
        }
        // Mail ohne eigenen Verlauf mit der Person: deren Förmlichkeit spiegeln
        if c.channel == .mail, !own, let theirs = c.unanswered.last?.text {
            let lines = theirs.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let g = lines.first, ToneSignals.hasGreeting(g) {
                var line = "\(c.name) beginnt mit \"\(String(g.prefix(60)))\""
                if let off = lines.dropFirst().last(where: { ToneSignals.hasSignOff($0) || ToneSignals.signOffStarts.contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) }) {
                    line += " und endet mit \"\(String(off.prefix(40)))\""
                }
                out.append(line + ". Antworte genauso förmlich (gleiche Art von Anrede und Gruß, mit deinem Namen).")
            }
        }
        return out
    }

    /// Sprache der unbeantworteten Nachrichten ("de", "en", …), nur wenn sie eindeutig ist. Darauf wird geantwortet,
    /// nicht in der Sprache früherer eigener Nachrichten.
    public static func replyLanguage(_ c: Conversation) -> String? {
        // Die neueste Nachricht entscheidet (ohne zitierten Verlauf darunter): schreibt jemand erst englisch und
        // dann auf Deutsch nach, wird auf Deutsch geantwortet. Nur wenn sie zu kurz ist, zählen alle offenen.
        if let newest = c.unanswered.last, let lang = language(of: ownPart(newest.text)) { return lang }
        let text = c.unanswered.map { ownPart($0.text) }.joined(separator: "\n")
        return language(of: text)
    }

    /// Text einer Nachricht ohne das, was darunter zitiert ist ("Am … schrieb …", "On … wrote:", "From:", "> …").
    public static func ownPart(_ text: String) -> String {
        var kept: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = line.trimmingCharacters(in: .whitespaces).lowercased()
            if l.hasPrefix(">") || l.hasPrefix("-----original") || l.hasPrefix("________")
                || l.hasPrefix("from:") || l.hasPrefix("von:") || l.hasPrefix("de :") || l.hasPrefix("de:")
                || (l.hasPrefix("on ") && l.hasSuffix("wrote:")) || (l.hasPrefix("am ") && l.hasSuffix("schrieb:"))
                || (l.hasPrefix("am ") && l.contains(" schrieb ")) {
                break
            }
            kept.append(line)
        }
        let own = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return own.isEmpty ? text : own
    }

    /// Erkannte Sprache eines Textes, nil bei zu wenig Text oder unsicherer Erkennung.
    public static func language(of text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.split(whereSeparator: \.isWhitespace).count >= 4 else { return nil }
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.german, .english, .french, .spanish, .italian]
        r.processString(String(t.prefix(2000)))
        guard let best = r.languageHypotheses(withMaximum: 1).first, best.value >= 0.7 else { return nil }
        return best.key.rawValue
    }

    static func languageName(_ code: String) -> String {
        ["de": "Deutsch", "en": "Englisch", "fr": "Französisch", "es": "Spanisch", "it": "Italienisch"][code] ?? code
    }

    /// Vorschläge in der erwarteten Sprache (unsichere Erkennung zählt als passend).
    public static func inLanguage(_ s: [Suggestion], _ lang: String) -> [Suggestion] {
        s.filter { language(of: $0.text).map { $0 == lang } ?? true }
    }

    public static func languageRetry(_ lang: String) -> String {
        "Wichtig: Die letzten Vorschläge waren in der falschen Sprache. Schreibe alle drei auf \(languageName(lang))."
    }

    public struct Suggestion: Equatable, Sendable, Codable {
        public let label: String
        public let text: String
        public init(label: String, text: String) { self.label = label; self.text = text }
    }

    public static func parse(_ raw: String) -> [Suggestion] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") { s = s.components(separatedBy: "\n").dropFirst().joined(separator: "\n") }
        if s.hasSuffix("```") { s = String(s.dropLast(3)) }
        guard let start = s.firstIndex(of: "{"), let end = s.lastIndex(of: "}"),
              let data = String(s[start...end]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["replies"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return arr.compactMap { d in
            guard let text = (d["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  seen.insert(text.lowercased()).inserted else { return nil }
            let label = (d["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Suggestion(label: String(label.prefix(30)), text: text)
        }.prefix(3).map { $0 }
    }

    /// Vorschläge lesen und nachbearbeiten (Ton der Person mit genau diesem Menschen).
    /// Feste Merkmale werden hier durchgesetzt, statt sie nur zu erbitten: falsche Anrede fliegt raus, Groß- und
    /// Kleinschreibung am Anfang und Emojis wie im Chatverlauf, keine Gedankenstriche.
    public static func finish(_ raw: String, conversation c: Conversation, tone: ToneProfile, myName: String) -> [Suggestion] {
        var list = parse(raw).map { Suggestion(label: $0.label, text: tidy($0.text, c, tone: tone)) }
        if let a = address(c, tone: tone) {
            let ok = list.filter { s in
                let got = ToneSignals.address(s.text)
                return got == .none || (got == .du) == (a == .du)
            }
            if !ok.isEmpty { list = ok }
        }
        if c.channel != .mail {
            if isSad(c.unanswered.map(\.text).joined(separator: " ")) {
                list = list.map { Suggestion(label: $0.label, text: calm($0.text)) }.filter { !$0.text.isEmpty }
            }
            // Platzhalter ("[Name]") passen nicht in einen Chat, der gleich abgeschickt wird: nach hinten
            let plain = list.filter { $0.text.range(of: #"\[[^\]]+\]"#, options: .regularExpression) == nil }
            list = plain + list.filter { !plain.contains($0) }
        }
        return withEmojis(list, c, tone: tone)
    }

    /// Wer im Chat oft Emojis schickt, bekommt sie auch in den Vorschlägen: fehlen sie, kommt das eigene
    /// Lieblings-Emoji ans Ende (nicht an traurige Antworten und nicht in Mails).
    static func withEmojis(_ list: [Suggestion], _ c: Conversation, tone: ToneProfile) -> [Suggestion] {
        guard c.channel != .mail, tone.isWith(c.name) != false, tone.sampleCount >= 4, tone.emojiRate >= 0.3 else { return list }
        let want = tone.emojiRate >= 0.6 ? 2 : 1
        var have = list.filter { ToneSignals.hasEmoji($0.text) }.count
        guard have < want else { return list }
        // Schlechte Nachricht (Knie kaputt, krank, abgesagt): keine Emojis anhängen
        if isSad(c.unanswered.map(\.text).joined(separator: " ")) { return list }
        let nonLaugh = tone.topEmojis.first { !laughing.contains($0) && !awkward.contains($0) }
        return list.map { s in
            guard have < want, !ToneSignals.hasEmoji(s.text) else { return s }
            let lower = s.text.lowercased()
            if sadWords.contains(where: { lower.contains($0) }) { return s }
            let funny = ["haha", "hehe", "lol", "xd", "😄"].contains { lower.contains($0) }
            guard let e = funny ? (tone.topEmojis.first { laughing.contains($0) } ?? nonLaugh) : nonLaugh else { return s }
            have += 1
            return Suggestion(label: s.label, text: s.text.trimmingCharacters(in: .whitespacesAndNewlines) + " " + e)
        }
    }

    static let laughing: Set<String> = ["😂", "🤣", "😅", "😆", "😹"]
    /// Verlegen oder ausgelassen: passt nie zu einer schlechten Nachricht.
    static let awkward: Set<String> = ["🙈", "🥳", "🎉", "😜", "🤪", "😎"]
    static let sadIncoming = ["leider", "krank", "verletzt", "schmerzen", "probleme", "abgesagt", "gestorben", "beerdigung",
                              "unfall", "traurig", "getrennt", "gekündigt", "durchgefallen", "bin raus", "unfortunately",
                              "sick", "hurt", "injured", "passed away", "broke up", "laid off", "failed",
                              "😕", "😢", "😭", "😞", "😔", "🤕", "💔", "☹️", "🙁"]

    static func isSad(_ text: String) -> Bool {
        let lower = text.lowercased()
        return sadIncoming.contains { lower.contains($0) }
    }

    /// Lachende und verlegene Emojis aus Antworten auf schlechte Nachrichten entfernen.
    static func calm(_ text: String) -> String {
        var t = text
        for e in laughing.union(awkward) { t = t.replacingOccurrences(of: e, with: "") }
        return t.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
    }
    static let sadWords = ["leider", "sorry", "schade", "tut mir leid", "unfortunately", "sadly", "can't", "cannot",
                           "won't", "krank", "sick", "traurig", "beileid", "condolences", "absagen", "cancel"]

    static func tidy(_ text: String, _ c: Conversation, tone: ToneProfile) -> String {
        var t = text.replacingOccurrences(of: " — ", with: ", ").replacingOccurrences(of: "—", with: "-")
        // "Hallo Lena,\n\nIch …" -> klein weiter, außer die Person macht es in ihren eigenen Mails selbst groß
        if c.channel == .mail, language(of: t) == "de", let r = t.range(of: #"^[^\n]{2,60},\n+"#, options: .regularExpression) {
            let ownBig = c.ownHistory.filter { m in
                guard let o = m.range(of: #"^[^\n]{2,60},\n+"#, options: .regularExpression) else { return false }
                let rest = String(m[o.upperBound...])
                return SmallPrompt.lowercasedStart(rest) != rest
            }.count
            if ownBig * 2 <= c.ownHistory.count { t = String(t[..<r.upperBound]) + SmallPrompt.lowercasedStart(String(t[r.upperBound...])) }
        }
        guard c.channel != .mail, tone.isWith(c.name) != false, tone.sampleCount >= 4 else { return t }
        if tone.emojiRate == 0, tone.sampleCount >= 6, !c.unanswered.contains(where: { ToneSignals.hasEmoji($0.text) }) {
            t = String(String.UnicodeScalarView(t.unicodeScalars.filter { !ToneSignals.isEmoji($0) && $0.value != 0xFE0F && $0.value != 0x200D }))
            t = t.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
        }
        guard let i = t.firstIndex(where: \.isLetter) else { return t }
        let firstWord = String(t[i...].prefix(while: { $0.isLetter }))
        if tone.lowercaseStart <= 0.15, t[i].isLowercase {
            t.replaceSubrange(i...i, with: String(t[i]).uppercased())
        } else if tone.lowercaseStart >= 0.85, t[i].isUppercase, firstWord != "I",
                  commonLower.contains(firstWord.lowercased())
                    || tone.examples.contains(where: { $0.lowercased().contains(firstWord.lowercased()) && !$0.contains(firstWord) }) {
            t.replaceSubrange(i...i, with: String(t[i]).lowercased())
        }
        return t
    }

    /// Wörter, die klein geschrieben am Nachrichtenanfang sicher kein Name sind.
    static let commonLower: Set<String> = [
        "ja", "nein", "klar", "ok", "okay", "hey", "hi", "bin", "ich", "kann", "hab", "habe", "sorry", "danke", "haha",
        "lol", "na", "gerne", "gern", "super", "cool", "passt", "leider", "oh", "ah", "achso", "mega", "sure", "yes", "no",
        "yeah", "nah", "thanks", "omg", "wow", "sounds", "see", "can", "will", "maybe", "vielleicht", "morgen", "heute",
    ]

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": ["replies": ["type": "array", "items": [
            "type": "object",
            "properties": ["label": ["type": "string"], "text": ["type": "string"]],
            "required": ["label", "text"],
        ]]],
        "required": ["replies"],
    ]
}

public enum MailBody {
    /// Nur der neue Teil einer Mail (ohne zitierten Verlauf, ohne überlange Leerzeilen).
    public static func stripQuoted(_ body: String) -> String {
        let markers = ["from:", "von:", "-----original", "-----ursprüngliche", "________________", "gesendet:", "sent:"]
        var out: [String] = []
        for line in body.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            let l = t.lowercased()
            if markers.contains(where: { l.hasPrefix($0) }) && !out.isEmpty { break }
            if (l.hasPrefix("am ") && l.contains("schrieb")) || (l.hasPrefix("on ") && l.hasSuffix("wrote:")) { break }
            if (t == "--" || t == "-- ") && !out.isEmpty { break }
            if t.hasPrefix(">") { continue }
            out.append(t)
        }
        var text = out.joined(separator: "\n")
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Absender, die nie eine Antwort brauchen.
    public static func isAutomated(sender: String, subject: String) -> Bool {
        let s = sender.lowercased(), sub = subject.lowercased()
        let senders = ["noreply", "no-reply", "donotreply", "do-not-reply", "notification", "notifications", "newsletter",
                       "mailer-daemon", "postmaster", "news@", "updates@", "digest", "calendar-notification", "bounce"]
        let subjects = ["automatic reply", "automatische antwort", "out of office", "abwesenheit", "accepted:", "angenommen:",
                        "declined:", "abgelehnt:", "tentative:", "tentatively accepted:", "mit vorbehalt", "undeliverable", "unzustellbar",
                        "new time proposed:", "neue uhrzeit vorgeschlagen:", "registration confirmed", "anmeldung bestätigt",
                        "anmeldebestätigung", "order confirmation", "bestellbestätigung", "update for "]
        return senders.contains { s.contains($0) } || subjects.contains { sub.hasPrefix($0) }
    }
}

/// Neue Nachricht ("Schreib eine Mail an … wegen …"): ein fertiger Entwurf im Ton, den die Person mit diesem
/// Menschen nutzt.
public enum ComposePrompt {
    public static let system = """
    Du schreibst für eine Person eine neue Nachricht (keine Antwort) an einen bestimmten Menschen. Sie gibt nur \
    Empfänger und Anliegen an; du schreibst den fertigen Text, den sie so abschicken würde.

    1. Ton wie im Ton-Profil: Anrede (du/Sie), Sprache, Länge, Begrüßung und Schluss so, wie die Person mit genau \
    diesem Menschen schreibt. Gibt es keinen Verlauf: an Professorinnen, Betreuer, Behörden und Unbekannte förmlich \
    mit "Sie" und vollem Namen ("Sehr geehrte Frau Prof. …" nur, wenn der Titel bekannt ist, sonst "Liebe Frau …" \
    bzw. "Hallo Frau …"); an Freunde locker.
    2. Inhalt nur aus dem Anliegen, dem Kalender und dem Gedächtnis. Bittet die Person um einen Termin, schlage 2 bis \
    3 konkrete freie Zeiten aus dem Kalender vor. Nichts erfinden (keine Ergebnisse, Zahlen, Fristen, die nirgends \
    stehen); fehlt etwas Wichtiges, setze einen Platzhalter in eckigen Klammern ([Kapitel]).
    3. Mail: kurzer, klarer Betreff; Text mit Anrede, 2 bis 6 kurzen Sätzen, Gruß und dem Vornamen der Person \
    (Zeilenumbrüche mit \\n). Chat: ohne Betreff, kurz wie im Chat.
    4. Kein Markdown.
    \(Humanize.rules)
    Antworte nur mit JSON: {"subject":"…","text":"…"}
    """

    public static func user(to name: String, address: String, channel: Channel, topic: String, tone: ToneProfile,
                            myName: String, agenda: String, memory: String, adjust: String = "", previous: String = "",
                            now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d. MMM yyyy HH:mm"
        var lines = ["Jetzt: \(df.string(from: now))",
                     "Kanal: \(channel.label)",
                     "An: \(name)" + (address.isEmpty ? "" : " <\(address)>"),
                     "Absender: \(myName)",
                     "Anliegen: \(topic)",
                     tone.promptText(name: name)]
        if !agenda.isEmpty { lines.append("Kalender (nächste Tage):\n" + agenda) }
        if !memory.isEmpty { lines.append("Gedächtnis (frühere Mails, Links, Fakten; nur wenn passend):\n" + memory) }
        if !previous.isEmpty, !adjust.isEmpty {
            lines.append("Bisheriger Entwurf:\n<<<\(previous)>>>")
            lines.append("Überarbeite ihn so: \(adjust)")
        }
        return lines.joined(separator: "\n")
    }

    public static func parse(_ raw: String) -> (subject: String, text: String)? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") { s = s.components(separatedBy: "\n").dropFirst().joined(separator: "\n") }
        if s.hasSuffix("```") { s = String(s.dropLast(3)) }
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"),
              let obj = try? JSONSerialization.jsonObject(with: Data(String(s[a...b]).utf8)) as? [String: Any],
              let text = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return ((obj["subject"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), text)
    }

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": ["subject": ["type": "string"], "text": ["type": "string"]],
        "required": ["subject", "text"],
    ]
}

/// Empfänger finden, auch über eine Beschreibung ("meine Bachelorarbeitsbetreuerin"): Name, Adresse, und ob die
/// Person in passenden Mails oder im Gedächtnis zusammen mit den gesuchten Begriffen vorkommt.
public enum RecipientMatch {
    public struct Candidate: Equatable, Sendable, Identifiable {
        public var id: String { channel.rawValue + ":" + address }
        public let name: String
        public let address: String      // Mail-Adresse, Telefonnummer oder Chat-Kennung
        public let channel: Channel
        public let account: String      // Mail: von welchem eigenen Konto
        public let context: String      // Betreffe, Nachrichten, Fakten, in denen die Person vorkommt
        public init(name: String, address: String, channel: Channel, account: String = "", context: String = "") {
            self.name = name; self.address = address; self.channel = channel; self.account = account; self.context = context
        }
    }

    static let roleWords: [Set<String>] = [
        ["bachelorarbeit", "bachelorarbeitsbetreuerin", "bachelorarbeitsbetreuer", "thesis", "abschlussarbeit", "betreuerin",
         "betreuer", "supervisor", "seminararbeit", "masterarbeit", "interview"],
        ["professor", "professorin", "prof", "dozent", "dozentin", "lecturer", "uni", "universität", "university", "hochschule"],
        ["chef", "chefin", "boss", "manager", "partner", "vorgesetzter", "vorgesetzte", "supervisor"],
    ]
    /// Rollen, die auf jemanden aus der eigenen Organisation zeigen (gleiche Mail-Domain wie das eigene Konto).
    static let sameOrgWords: Set<String> = ["chef", "chefin", "boss", "manager", "partner", "vorgesetzter", "vorgesetzte",
                                            "kollege", "kollegin", "kollegen", "colleague", "team", "teamlead"]
    static let academicWords: Set<String> = ["professor", "professorin", "prof", "dozent", "dozentin", "lecturer", "uni",
                                             "universitat", "university", "hochschule", "betreuer", "betreuerin", "supervisor"]

    static func domain(_ address: String) -> String { address.split(separator: "@").last.map { String($0).lowercased() } ?? "" }
    /// Organisation einer Domain ohne Unter-Domains für Studierende/Mitarbeitende ("s.uni-example.ac.at" -> "uni-example.ac.at").
    static func org(_ domain: String) -> String {
        var parts = domain.split(separator: ".").map(String.init)
        while parts.count > 2, ["s", "stud", "student", "students", "mail", "email", "e"].contains(parts[0]) { parts.removeFirst() }
        return parts.joined(separator: ".")
    }
    static func isAcademic(_ domain: String) -> Bool {
        domain.contains(".ac.") || domain.hasSuffix(".edu") || domain.hasPrefix("uni-") || domain.contains(".uni-")
            || domain.contains("hochschule") || domain.hasPrefix("tu-") || domain.hasPrefix("fh-")
    }

    /// Wörter der Beschreibung samt verwandter Begriffe ("Bachelorarbeitsbetreuerin" -> thesis, betreuerin, …).
    public static func terms(_ query: String) -> Set<String> {
        let words = Set(query.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 3 })
        var out = words.subtracting(["meine", "meinen", "meiner", "mein", "die", "den", "der", "an", "von", "mit", "eine", "einen"])
        for group in roleWords {
            let g = Set(group.map { $0.folding(options: .diacriticInsensitive, locale: nil) })
            if out.contains(where: { w in g.contains(w) || g.contains { w.contains($0) && $0.count >= 6 } }) { out.formUnion(g) }
        }
        return out
    }

    public static func rank(_ query: String, _ candidates: [Candidate], limit: Int = 8) -> [Candidate] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return Array(candidates.prefix(limit)) }
        let t = terms(q)
        let scored = candidates.map { c -> (Candidate, Double) in
            let name = c.name.lowercased(), addr = c.address.lowercased()
            var s = 0.0
            if name.hasPrefix(q) || addr.hasPrefix(q) { s += 10 }
            else if name.contains(q) || addr.contains(q) { s += 6 }
            else if q.split(separator: " ").allSatisfy({ name.contains($0) }) { s += 5 }
            let ctx = c.context.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            s += Double(t.filter { ctx.contains($0) }.count) * 1.5
            // Rollen ohne Namen: "mein Chef" -> gleiche Organisation wie das Konto, "Professorin" -> Uni-Adresse
            let d = domain(c.address)
            if !c.account.isEmpty, !t.isDisjoint(with: sameOrgWords), !d.isEmpty, org(d) == org(domain(c.account)) { s += 2 }
            if !t.isDisjoint(with: academicWords), isAcademic(d) { s += 1.5 }
            if s > 0, c.channel == .mail { s += 0.2 }
            return (c, s)
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
}

/// Minimaler MIME-Leser für gespeicherte Mails (.emlx): Text der Mail, bevorzugt text/plain, sonst HTML ohne Tags.
public enum MIMEText {
    public static func text(fromEMLX data: Data) -> String? {
        // .emlx: erste Zeile = Länge der Nachricht, danach die Nachricht, danach ein Plist
        guard let nl = data.firstIndex(of: 0x0A), let len = Int(String(decoding: data[..<nl], as: UTF8.self).trimmingCharacters(in: .whitespaces)) else {
            return text(fromMessage: data)
        }
        let start = data.index(after: nl)
        let end = min(data.endIndex, start + len)
        return text(fromMessage: data[start..<end])
    }

    public static func text(fromMessage data: Data) -> String? {
        let raw = String(decoding: data, as: UTF8.self)
        guard let split = raw.range(of: "\r\n\r\n") ?? raw.range(of: "\n\n") else { return nil }
        let headers = unfold(String(raw[..<split.lowerBound]))
        let body = String(raw[split.upperBound...])
        return part(headers: headers, body: body)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func unfold(_ h: String) -> [String: String] {
        var out: [String: String] = [:]
        var key = ""
        for line in h.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if line.first == " " || line.first == "\t" { out[key, default: ""] += " " + line.trimmingCharacters(in: .whitespaces); continue }
            guard let c = line.firstIndex(of: ":") else { continue }
            key = line[..<c].lowercased()
            out[key] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    static func param(_ header: String, _ name: String) -> String? {
        guard let r = header.range(of: name + "=", options: .caseInsensitive) else { return nil }
        var v = header[r.upperBound...]
        if v.hasPrefix("\"") { v = v.dropFirst(); return String(v.prefix { $0 != "\"" }) }
        return String(v.prefix { $0 != ";" && $0 != " " })
    }

    static func part(headers: [String: String], body: String) -> String? {
        let type = (headers["content-type"] ?? "text/plain").lowercased()
        if type.hasPrefix("multipart/"), let boundary = param(headers["content-type"] ?? "", "boundary") {
            let parts = body.components(separatedBy: "--" + boundary).dropFirst().filter { !$0.hasPrefix("--") }
            var html: String?
            for p in parts {
                let p = p.hasPrefix("\r\n") ? String(p.dropFirst(2)) : p.hasPrefix("\n") ? String(p.dropFirst()) : p
                guard let split = p.range(of: "\r\n\r\n") ?? p.range(of: "\n\n") else { continue }
                let h = unfold(String(p[..<split.lowerBound]))
                let b = String(p[split.upperBound...])
                let t = (h["content-type"] ?? "text/plain").lowercased()
                if (h["content-disposition"] ?? "").lowercased().hasPrefix("attachment") { continue }
                if t.hasPrefix("text/plain") || t.hasPrefix("multipart/"), let s = part(headers: h, body: b), !s.isEmpty { return s }
                if t.hasPrefix("text/html"), html == nil { html = part(headers: h, body: b) }
            }
            return html
        }
        guard type.hasPrefix("text/") else { return nil }
        let enc = (headers["content-transfer-encoding"] ?? "").lowercased()
        let charset = (param(headers["content-type"] ?? "", "charset") ?? "utf-8").lowercased()
        var bytes: Data
        if enc == "base64" {
            bytes = Data(base64Encoded: body.filter { !$0.isWhitespace }) ?? Data()
        } else if enc == "quoted-printable" {
            bytes = quotedPrintable(body)
        } else {
            bytes = Data(body.utf8)
        }
        let encoding: String.Encoding = charset.contains("8859") || charset.contains("1252") ? .windowsCP1252 : .utf8
        var text = String(data: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
        if type.hasPrefix("text/html") { text = stripHTML(text) }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    static func quotedPrintable(_ s: String) -> Data {
        var out = Data()
        let bytes = Array(s.replacingOccurrences(of: "=\r\n", with: "").replacingOccurrences(of: "=\n", with: "").utf8)
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "="), i + 2 < bytes.count,
               let v = UInt8(String(decoding: bytes[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(v); i += 3
            } else {
                out.append(bytes[i]); i += 1
            }
        }
        return out
    }

    public static func stripHTML(_ html: String) -> String {
        var t = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</tr>", with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (a, b) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
    }
}
