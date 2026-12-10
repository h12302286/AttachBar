import Foundation

/// Which conversation is open in WhatsApp or Messages? The visible chat text (read from the screen) is matched
/// against the conversations AttachBar loaded from the local databases. With the match, replies get the full
/// history and the tone profile for this person instead of only what is on screen.
public enum ChatMatch {
    private static func squash(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The conversation whose newest incoming message is visible on screen. nil if none or not unique.
    public static func best(in conversations: [Conversation], screen: String, window: String) -> Conversation? {
        let chats = conversations.filter { $0.channel != .mail }
        let visible = squash(screen)
        let title = window.lowercased()
        let header = String(screen.prefix(400)).lowercased()
        func textHit(_ c: Conversation) -> Bool {
            guard let last = c.messages.last(where: { !$0.isFromMe }) else { return false }
            let t = squash(last.text)
            // Very short messages ("ok", "👍") are on many screens: need at least a few letters
            guard t.count >= 6 else { return false }
            return visible.contains(String(t.prefix(60)))
        }
        func nameHit(_ c: Conversation) -> Bool {
            let n = c.name.lowercased()
            guard n.count >= 2 else { return false }
            return title.contains(n) || header.contains(n)
        }
        let byText = chats.filter(textHit)
        if byText.count == 1 { return byText[0] }
        if byText.count > 1 {
            let named = byText.filter(nameHit)
            return named.count == 1 ? named[0] : nil
        }
        // Text not in the database yet: only a window titled exactly like the chat (Messages does that)
        let exact = chats.filter { !title.isEmpty && $0.name.lowercased() == title }
        return exact.count == 1 ? exact[0] : nil
    }
}
