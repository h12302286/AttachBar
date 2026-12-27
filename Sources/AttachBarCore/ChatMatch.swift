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
            // Newest incoming message; a photo or sticker without caption has no text on screen to compare,
            // so the newest incoming message with text before it counts instead
            guard let last = c.messages.last(where: { !$0.isFromMe && !ChatImages.isPlaceholder($0.text) }) else { return false }
            if let newest = c.messages.last(where: { !$0.isFromMe }), newest.id != last.id,
               !ChatImages.isPlaceholder(newest.text) { return false }
            // Mit Erwähnung: das längste Stück ohne den Namen suchen
            if let parts = last.screenParts {
                guard let longest = parts.map(squash).max(by: { $0.count < $1.count }), longest.count >= 6 else { return false }
                return visible.contains(String(longest.prefix(60)))
            }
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
        if exact.count == 1 { return exact[0] }
        // Only a photo or sticker was sent (nothing to compare): the chat whose newest message is that picture
        // and whose name is on screen ("Photo, 11:08, Received from Anna")
        let lower = screen.lowercased()
        let pictures = chats.filter { c in
            guard let newest = c.messages.last, !newest.isFromMe, newest.imagePath != nil || ChatImages.isPlaceholder(newest.text),
                  c.name.count >= 2 else { return false }
            return lower.contains(c.name.lowercased())
        }
        return pictures.count == 1 ? pictures[0] : nil
    }
}
