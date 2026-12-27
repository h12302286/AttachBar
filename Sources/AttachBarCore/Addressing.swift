import Foundation

/// An wen eine Nachricht in einer Gruppe geht: an die Person selbst, an alle oder an jemand anderen.
public enum Addressing {
    public enum Target: String, Codable, Sendable { case me, everyone, other }

    static let toMe: Set<String> = ["you", "du", "dich", "dir", "me", "mich"]
    static let toAll: Set<String> = ["all", "alle", "allen", "everyone", "everybody", "channel", "here", "jeder", "jeden", "team", "gruppe", "group"]

    static let unknownName = "jemand"

    /// Vornamen: der Nachname allein zählt nicht ("Frank" ist auch der Vorname von jemand anderem).
    static func givenNames(_ names: [String]) -> Set<String> {
        Set((names.count > 1 ? Array(names.dropLast()) : names).map { $0.lowercased() }.filter { $0.count >= 3 })
    }

    /// Nur ausdrückliche Erwähnungen ("@Georg Reich", "@alle"). Mail-Adressen zählen nicht.
    public static func mention(_ text: String, myNames: [String]) -> Target? {
        let given = givenNames(myNames), all = Set(myNames.map { $0.lowercased() })
        // Unsichtbare Richtungszeichen (WhatsApp setzt sie um Namen) stören die Suche
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !(0x200E...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
        }))
        var found: Set<Target> = []
        for g in groups(#"(?<![\p{L}\p{N}._%+\-/])@\s?~?\s?(\p{L}[\p{L}\p{N}_\-]*|\+?\d{6,})(?:,?\s+(\p{L}+))?"#, clean) {
            let w = g[1].lowercased(), next = g[2].lowercased()
            // "@jemand": Kennung ohne bekannten Namen (siehe `resolve`), sagt nichts
            if w == unknownName { continue }
            // "@AlexWinter" zusammengeschrieben, "@Winter, Alex" (Teams) mit Nachnamen vorn
            let joined = given.contains { w.hasPrefix($0) && all.contains(String(w.dropFirst($0.count)).trimmingCharacters(in: CharacterSet(charactersIn: "_-"))) }
            let reversed = all.contains(w) && given.contains(next)
            found.insert(given.contains(w) || toMe.contains(w) || joined || reversed ? .me : toAll.contains(w) ? .everyone : .other)
        }
        return found.contains(.me) ? .me : found.contains(.everyone) ? .everyone : found.first
    }

    /// Erwähnung oder direkte Anrede ohne @ ("Georg, hast du …", "kommst du auch, Mia?").
    public static func target(_ text: String, myNames: [String], members: [String] = []) -> Target? {
        if let m = mention(text, myNames: myNames) { return m }
        let mine = givenNames(myNames)
        let others = Set(members.compactMap { $0.split(whereSeparator: { !$0.isLetter }).first.map { $0.lowercased() } }.filter { $0.count >= 3 }).subtracting(mine)
        let start = #"^\s*(?:(?:hey|hi|hallo|ey|yo|na|moin|sag mal)\s+)?(\p{L}+)\s*(?:[,:!?]|\s(?=(?:du|hast|kannst|bist|kommst|willst|weißt|magst|könntest|can|could|do|did|are|will|have)\b))"#
        // Mehrere Namen vorn: "Mia / Tom: wie kommt Alex an den Schlüssel?"
        for g in groups(#"^\s*(?:(?:hey|hi|hallo)\s+)?((?:\p{L}+\s*(?:/|&|\+|,|\bund\b|\band\b)\s*)+\p{L}+)\s*[:,!]"#, text) {
            let w = g[1].lowercased().split { !$0.isLetter }.map(String.init).filter { !["und", "and"].contains($0) }
            if w.contains(where: mine.contains) { return .me }
            if !w.isEmpty, w.allSatisfy(others.contains) { return .other }
        }
        for p in [start, #",\s*(\p{L}+)\s*[?!.]*\s*$"#] {
            for g in groups(p, text) {
                let w = g[1].lowercased()
                if mine.contains(w) { return .me }
                if others.contains(w) { return .other }
            }
        }
        return nil
    }

    /// Ziel einer Nachricht im Zusammenhang der Gruppe. Ein "du" ohne Namen gilt dem, der davor geschrieben hat.
    public static func of(_ m: InboxMessage, in c: Conversation, myNames: [String]) -> Target? {
        if let a = m.addressed { return a }
        if let t = target(m.text, myNames: myNames, members: c.messages.map(\.sender)) { return t }
        guard groups(#"\b(du|dir|dich|dein|deine|deinen|deiner)\b"#, m.text).isEmpty == false,
              groups(#"\b(ihr|euch|jemand|jemanden|wer|alle|leute|anyone|someone)\b"#, m.text).isEmpty,
              let i = c.messages.firstIndex(where: { $0.id == m.id }) else { return nil }
        guard let before = c.messages[..<i].last(where: { $0.isFromMe || m.sender.isEmpty || $0.sender != m.sender }),
              m.date.timeIntervalSince(before.date) < 12 * 3600 else { return nil }
        return before.isFromMe ? .me : .other
    }

    /// Gruppe: die offenen Nachrichten, auf die man selbst antworten könnte. Zuerst die an einen selbst, sonst eine
    /// Frage an alle; leer, wenn es um jemand anderen geht oder niemand etwas gefragt hat.
    public static func forMe(_ c: Conversation, myNames: [String], now: Date = Date()) -> [InboxMessage] {
        guard c.isGroup else { return c.unanswered }
        let recent = c.unanswered.suffix(8).filter { now.timeIntervalSince($0.date) <= 3 * 86400 && !Inbox.isCloser($0.text) }
        let targets = recent.map { of($0, in: c, myNames: myNames) }
        let mine = zip(recent, targets).filter { $0.1 == .me }.map(\.0)
        if !mine.isEmpty { return mine }
        if let last = targets.last, last == .other { return [] }
        for (message, target) in zip(recent, targets).reversed() {
            if target == .everyone { return [message] }
            if target == nil, message.text.contains("?") { return [message] }
        }
        return []
    }

    /// Namen der anderen auf dem Bildschirm ("…, Received from Anna"): ab zwei verschiedenen ist es eine Gruppe.
    public static func senders(onScreen screen: String) -> Set<String> {
        var out: Set<String> = []
        for line in screen.split(separator: "\n") {
            for g in groups(#", (?:received from|empfangen von) ([^,]+)"#, String(line)) { out.insert(g[1].trimmingCharacters(in: .whitespaces)) }
        }
        return out
    }

    /// WhatsApp speichert Erwähnungen als Nummer ("@2106…"): Namen einsetzen. `parts`: der Text dazwischen, denn auf
    /// dem Bildschirm steht vielleicht ein anderer Name.
    public static func resolve(_ text: String, myIDs: Set<String>, myName: String, names: (String) -> String?) -> (text: String, parts: [String], target: Target?)? {
        guard let r = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}._%+\-/])@(\d{6,})\b"#) else { return nil }
        let hits = r.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !hits.isEmpty else { return nil }
        var out = "", parts: [String] = [], from = text.startIndex, target: Target?
        for h in hits {
            guard let all = Range(h.range, in: text), let idr = Range(h.range(at: 1), in: text) else { continue }
            let id = String(text[idr]), name = names(id)
            // Der eigene Anzeigename ist oft nur der Vorname
            let mine = myName.lowercased(), first = mine.split(separator: " ").first.map(String.init) ?? mine
            let me = myIDs.contains(id) || (name.map { [mine, first].contains($0.lowercased()) } ?? false)
            let piece = String(text[from..<all.lowerBound])
            parts.append(piece)
            out += piece + "@" + (me ? myName : name ?? unknownName)
            from = all.upperBound
            // Eigene Kennung unbekannt und kein Name dazu: offen lassen, der Bildschirm zeigt den Namen
            if me { target = .me } else if target != .me, name != nil || !myIDs.isEmpty { target = .other }
        }
        parts.append(String(text[from...]))
        return (out + String(text[from...]), parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }, target)
    }

    /// Mail an mehrere, deren Anrede jemand anderen nennt ("Hallo Tom, …" und man selbst steht nur dabei).
    public static func mailIsForOther(_ c: Conversation, myNames: [String]) -> Bool {
        guard c.channel == .mail, !c.others.isEmpty, let text = c.unanswered.last?.text else { return false }
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
        guard first.count <= 80, let name = ToneSignals.greetedName(first) else { return false }
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        return !myNames.contains { $0.lowercased() == name } && givenNames(myNames).isDisjoint(with: words)
    }

    static func groups(_ p: String, _ s: String) -> [[String]] {
        guard let r = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return [] }
        return r.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
    }
}
