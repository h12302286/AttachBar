import Foundation
import Testing
@testable import AttachBarCore

struct MailMatchTests {
    let quoted = """


    Best,
    Alex Berger
    ________________________________
    From: Priya Nair <Priya@Northwind.example>
    Date: Wednesday, 9 December 2026 at 10:07
    To: Alex Berger <alex@example.com>
    Subject: Re: Follow-up: partner meeting

    Hi Alex,
    great talking last week! Our partners would love a 30 minute follow-up to go through the numbers.
    """

    func mail(_ id: String, _ email: String, _ subject: String, _ text: String) -> Conversation {
        Conversation(channel: .mail, chatID: id, name: email, isGroup: false, handle: email,
                     messages: [InboxMessage(id: id, sender: "x", text: text, date: Date(), isFromMe: false)], subject: subject)
    }

    @Test func readsTheQuotedHeader() {
        let h = MailMatch.header(quoted)
        #expect(h.email == "priya@northwind.example")
        #expect(h.subject == "Re: Follow-up: partner meeting")
        #expect(MailMatch.normalizeSubject("AW: WG: Re:  Vertrag v3") == "vertrag v3")
        let german = MailMatch.header("Von: Thomas Weber <t.weber@kanzlei.example>\nBetreff: AW: Vertragsentwurf v3\n")
        #expect(german.email == "t.weber@kanzlei.example")
        #expect(german.subject == "AW: Vertragsentwurf v3")
    }

    @Test func findsTheSameMail() {
        let all = [mail("1", "priya@northwind.example", "Intro", "Nice to meet you"),
                   mail("2", "priya@northwind.example", "Follow-up: partner meeting",
                        "Hi Alex, great talking last week! Our partners would love a 30 minute follow-up"),
                   mail("3", "sam@bright.example", "Follow-up: partner meeting", "Different thread")]
        let c = MailMatch.best(in: all, header: MailMatch.header(quoted), original: quoted)
        #expect(c?.chatID == "2")
        // Without a header (some clients hide it): the quoted text decides
        #expect(MailMatch.best(in: all, header: .init(), original: "great talking last week! Our partners would love a 30 minute follow-up")?.chatID == "2")
        // Unknown sender, ambiguous subject: no guess
        #expect(MailMatch.best(in: all, header: .init(email: "x@y.example", subject: "Re: Follow-up: partner meeting"), original: "") == nil)
    }

    @Test func greetingAlreadyTyped() {
        let reply = "Hi Priya,\n\nThursday works for me.\n\nBest,\nAlex"
        #expect(MailMatch.adapt(reply, before: "") == reply)
        #expect(MailMatch.adapt(reply, before: "Hi Priya,\n") == "\nThursday works for me.\n\nBest,\nAlex")
        #expect(MailMatch.adapt(reply, before: "Hi Priya,") == "\n\nThursday works for me.\n\nBest,\nAlex")
    }
}
