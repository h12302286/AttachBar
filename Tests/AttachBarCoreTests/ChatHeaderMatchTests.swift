import Testing
@testable import AttachBarCore

@Suite struct ChatHeaderMatchTests {
    let own = "+43 660 1234567"

    @Test func ownChatOnlyByItsTitle() {
        #expect(ChatHeaderMatch.matches(title: "\u{200E}My notes (You)", name: "You", number: own))
        #expect(ChatHeaderMatch.matches(title: "Alex Berger (Du)", name: "You", number: own))
        // Gruppen: der Titel ist der Gruppenname, die Mitgliederzeile enthält "You"
        #expect(!ChatHeaderMatch.matches(title: "Projekt Nord x Süd", name: "You", number: own))
        #expect(!ChatHeaderMatch.matches(title: "Samira , ~Nadia Hassan, You", name: "You", number: own))
        #expect(!ChatHeaderMatch.matches(title: "You", name: "You", number: own))
        #expect(!ChatHeaderMatch.matches(title: "Lena, Tom (You)", name: "You", number: own))
    }

    @Test func contactsNeedTheExactTitle() {
        #expect(ChatHeaderMatch.matches(title: "\u{200E}Jonas", name: "Jonas", number: ""))
        #expect(ChatHeaderMatch.matches(title: "~Nadia Hassan", name: "Nadia Hassan", number: ""))
        #expect(!ChatHeaderMatch.matches(title: "Samira , ~Nadia Hassan, You", name: "Samira", number: ""))
        #expect(!ChatHeaderMatch.matches(title: "Members: Alex, Arthur, Chris", name: "Chris", number: ""))
        #expect(!ChatHeaderMatch.matches(title: "Jonas Müller", name: "Jonas", number: ""))
        #expect(ChatHeaderMatch.matches(title: "+1 202 555 0143", name: "Nadia", number: "12025550143"))
        #expect(!ChatHeaderMatch.matches(title: "+1 202 555 0143", name: "Nadia", number: "4915112345678"))
    }
}
