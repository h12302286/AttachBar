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

    @Test func photoWithoutCaptionStillFindsTheChat() {
        func m(_ id: String, _ text: String, me: Bool = false, image: String? = nil) -> InboxMessage {
            InboxMessage(id: id, sender: "", text: text, date: Date(), isFromMe: me, imagePath: image)
        }
        let anna = Conversation(channel: .whatsapp, chatID: "a", name: "Anna", isGroup: false, handle: "a", messages: [
            m("1", "welche jacke soll ich nehmen?"), m("2", "[Image]", image: "/a.jpg"), m("3", "[Image]", image: "/b.jpg")])
        let jonas = chat("j", "Jonas", .whatsapp, "kommst du samstag zur party?")
        // Earlier text of the same person is visible above the photos
        let screen = "welche jacke soll ich nehmen?\nPhoto, 11:08, Received from Anna\nPhoto, 11:08, Received from Anna"
        #expect(ChatMatch.best(in: [anna, jonas], screen: screen, window: "WhatsApp")?.chatID == "a")
        // Only the photo is visible: found by the name next to it
        #expect(ChatMatch.best(in: [anna, jonas], screen: "Photo, 11:08, Received from Anna", window: "WhatsApp")?.chatID == "a")
        // A newer text that is not on screen still means a different chat state: no guess
        let later = Conversation(channel: .whatsapp, chatID: "a", name: "Anna", isGroup: false, handle: "a", messages: anna.messages + [m("4", "hallo??")])
        #expect(ChatMatch.best(in: [later, jonas], screen: "welche jacke soll ich nehmen?", window: "WhatsApp") == nil)
    }

    @Test func nearDuplicateOptionsAreFlagged() {
        #expect(ReplyEvalFile.hasNearDuplicates(["ja bin dabei am samstag", "ja bin am samstag dabei!"]))
        #expect(!ReplyEvalFile.hasNearDuplicates(["ja bin dabei", "sorry, samstag klappt nicht", "wann genau?"]))
    }
}
