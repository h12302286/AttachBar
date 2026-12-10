import Foundation
import Testing
@testable import AttachBarCore

struct ChatMatchTests {
    func chat(_ id: String, _ name: String, _ ch: Channel, _ last: String) -> Conversation {
        Conversation(channel: ch, chatID: id, name: name, isGroup: false, handle: id,
                     messages: [InboxMessage(id: id, sender: name, text: last, date: Date(), isFromMe: false)])
    }

    @Test func findsTheOpenChat() {
        let all = [chat("1", "Lena", .whatsapp, "so, überstanden!!"),
                   chat("2", "Jonas", .whatsapp, "kommst du samstag zur party?"),
                   chat("3", "Mama", .imessage, "ok")]
        let screen = "Lena\nonline\nmorgen um 9 ist die klausur\nIch: du packst das\nSo, überstanden!!\n"
        #expect(ChatMatch.best(in: all, screen: screen, window: "WhatsApp")?.chatID == "1")
        // Short message only: not enough on its own, but Messages titles the window with the name
        #expect(ChatMatch.best(in: all, screen: "ok", window: "WhatsApp") == nil)
        #expect(ChatMatch.best(in: all, screen: "ok", window: "Mama")?.chatID == "3")
        #expect(ChatMatch.best(in: all, screen: "nichts davon", window: "WhatsApp") == nil)
    }

    @Test func nearDuplicateOptionsAreFlagged() {
        #expect(ReplyEvalFile.hasNearDuplicates(["ja bin dabei am samstag", "ja bin am samstag dabei!"]))
        #expect(!ReplyEvalFile.hasNearDuplicates(["ja bin dabei", "sorry, samstag klappt nicht", "wann genau?"]))
    }
}
