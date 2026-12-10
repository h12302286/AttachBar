import Foundation

/// What the first-run setup shows after reading the person's own messages: how they write, in a few plain lines.
/// Everything is computed on the Mac from their own sent messages.
public struct StyleSummary: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var symbol: String
        public var text: String
        public init(_ symbol: String, _ text: String) { self.symbol = symbol; self.text = text }
    }

    public var messages: Int
    public var conversations: Int
    public var people: Int
    public var lines: [Line]

    public init(messages: Int, conversations: Int, people: Int, lines: [Line]) {
        self.messages = messages; self.conversations = conversations; self.people = people; self.lines = lines
    }

    static let languageNames = ["de": "German", "en": "English", "fr": "French", "es": "Spanish", "it": "Italian"]

    /// `own`: all own messages (newest last), `perConversation`: own message count per conversation.
    public static func make(own: [String], perConversation: [Int], profile: ToneProfile) -> StyleSummary {
        var lines: [Line] = []
        guard profile.sampleCount > 0 else {
            return StyleSummary(messages: 0, conversations: perConversation.count, people: 0, lines: [])
        }
        let lang = languageNames[profile.language] ?? profile.language.uppercased()
        lines.append(Line("globe", "You mostly write in \(lang)."))
        let length = profile.medianWords <= 6 ? "short, to-the-point messages"
            : profile.medianWords <= 15 ? "short messages" : profile.medianWords <= 40 ? "medium-length messages" : "long, detailed messages"
        lines.append(Line("text.alignleft", "You write \(length) (typically \(profile.medianWords) words)."))
        if profile.lowercaseStart > 0.6 {
            lines.append(Line("textformat.abc", "You often start in lowercase, chat style."))
        } else if profile.endsWithPeriod > 0.5 {
            lines.append(Line("textformat", "You write in full sentences with punctuation."))
        }
        if profile.emojiRate >= 0.05 {
            let pct = Int((profile.emojiRate * 100).rounded())
            let top = profile.topEmojis.isEmpty ? "" : ", most often \(profile.topEmojis.joined(separator: " "))"
            lines.append(Line("face.smiling", "\(pct)% of your messages have emojis\(top)."))
        } else {
            lines.append(Line("face.smiling", "You hardly use emojis."))
        }
        var greet: [String] = []
        if !profile.greeting.isEmpty { greet.append("you open with \"\(profile.greeting.capitalized)\"") }
        if !profile.signOff.isEmpty { greet.append("sign off with \"\(signOffDisplay(profile.signOff))\"") }
        if !greet.isEmpty { lines.append(Line("hand.wave", "Usually " + greet.joined(separator: " and ") + ".")) }
        let people = perConversation.filter { $0 >= 5 }.count
        if people > 0 {
            lines.append(Line("person.2", "AttachBar learned your tone with \(people) \(people == 1 ? "person" : "people") separately."))
        }
        return StyleSummary(messages: own.count, conversations: perConversation.count, people: people, lines: lines)
    }

    static func signOffDisplay(_ s: String) -> String {
        let upper: Set<String> = ["lg", "vg", "mfg", "xx"]
        return upper.contains(s) ? s.uppercased() : s.prefix(1).uppercased() + s.dropFirst()
    }
}
