import Testing
@testable import AttachBarCore

/// Wer hat zuletzt geschrieben? Aus den Beschriftungen, die Chat-Apps den Bedienungshilfen geben.
struct LastMessageTests {
    @Test func newWhatsAppLabelsIncomingAfterOwn() {
        let screen = """
        Anna
        Ich: Your message, ja klar, 11:07, Sent to Anna, Delivered
        message, Danke, 11:08, Received from Anna
        message, Du bist die Beste, 11:08, Received from Anna
        """
        #expect(ReplyPrompt.lastMessage(in: screen) == .incoming("message, Du bist die Beste, 11:08, Received from Anna"))
    }

    @Test func newWhatsAppLabelsOwnLast() {
        let screen = """
        message, Kommst du morgen?, 10:02, Received from Ben
        Your message, ja bin dabei, 10:05, Sent to Ben, Read
        """
        #expect(ReplyPrompt.lastMessage(in: screen) == .own)
    }

    @Test func oldLabelsStillWork() {
        #expect(ReplyPrompt.lastMessage(in: "Your message, hi\nMessage from Clara, Hast du Zeit?, 14:45") ==
                .incoming("Message from Clara, Hast du Zeit?, 14:45"))
        #expect(ReplyPrompt.lastMessage(in: "Message from Clara, Hast du Zeit?\nYour message, ja") == .own)
    }

    @Test func germanLabels() {
        #expect(ReplyPrompt.lastMessage(in: "Nachricht, Danke dir, 09:12, Empfangen von Lea") ==
                .incoming("Nachricht, Danke dir, 09:12, Empfangen von Lea"))
        #expect(ReplyPrompt.lastMessage(in: "Deine Nachricht, gern, 09:13, Gesendet an Lea, Gelesen") == .own)
    }
}
