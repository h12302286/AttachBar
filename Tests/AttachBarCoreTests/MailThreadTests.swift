import Foundation
import Testing
@testable import AttachBarCore

struct MailThreadTests {
    let quote = """


    Von: Brandt, Lena <lena@example.com>
    Gesendet: Montag, 7. Dezember 2026 15:14
    An: Alex Winter <alex@example.com>
    Betreff: AW: Angebot Nordlicht

    Hallo Alex,

    danke für die Zahlen. Können wir das Angebot bis Freitag haben?

    Viele Grüße
    Lena

    Von: Alex Winter <alex@example.com>
    Gesendet: Freitag, 4. Dezember 2026 09:20
    An: Lena Brandt <lena@example.com>
    Betreff: Angebot Nordlicht

    Hallo Lena,

    anbei die Zahlen, das Angebot folgt nächste Woche.

    Viele Grüße
    Alex
    """

    @Test func outlookThread() {
        let p = MailThread.parse(quote)
        #expect(p.count == 2)
        #expect(p.first?.name == "Lena Brandt")
        #expect(p.first?.email == "lena@example.com")
        #expect(p.first?.subject == "AW: Angebot Nordlicht")
        #expect(p.first?.body.contains("bis Freitag") == true)
        #expect(p.first?.body.contains("anbei die Zahlen") == false)
        let c = MailThread.conversation(quote, myAddresses: ["alex@example.com"], myName: "Alex Winter")
        #expect(c?.messages.map(\.isFromMe) == [true, false])
        #expect(c?.handle == "lena@example.com")
        #expect(c?.unanswered.count == 1)
        #expect(c?.chatID == MailThread.conversation(quote, myAddresses: ["alex@example.com"], myName: "Alex Winter")?.chatID)
    }

    @Test func appleMailAndGmailQuotes() {
        let apple = """
        > Am 07.12.2026 um 15:14 schrieb Lena Brandt <lena@example.com>:
        > 
        > Passt dir Donnerstag für die Übergabe?
        > 
        >> Am 04.12.2026 um 09:20 schrieb Alex Winter <alex@example.com>:
        >> 
        >> Wann wollen wir die Übergabe machen?
        """
        let p = MailThread.parse(apple)
        #expect(p.map(\.email) == ["lena@example.com", "alex@example.com"])
        #expect(p.first?.body == "Passt dir Donnerstag für die Übergabe?")
        let gmail = "On Mon, Dec 7, 2026 at 3:14 PM Lena Brandt <lena@example.com>\nwrote:\n\nDoes Thursday work for the handover?"
        #expect(MailThread.parse(gmail).first?.name == "Lena Brandt")
        #expect(MailThread.parse(gmail).first?.body == "Does Thursday work for the handover?")
        // Satz, der nur so anfängt
        #expect(MailThread.parse("Am 3. Dezember war ich in Bonn.\nSchön war es.").isEmpty)
    }

    @Test func replyGoesToTheQuotedMailOnly() {
        func conv(_ last: String) -> Conversation {
            Conversation(channel: .mail, chatID: "1", name: "Lena Brandt", isGroup: false, handle: "lena@example.com",
                         messages: [InboxMessage(id: "1", sender: "Lena Brandt", text: last, date: Date(), isFromMe: false)])
        }
        let top = MailThread.parse(quote)[0].body
        #expect(MailMatch.isNewest(conv("Hallo Alex,\n\ndanke für die Zahlen. Können wir das Angebot bis Freitag haben?\n\nViele Grüße\nLena"), quoted: top))
        #expect(!MailMatch.isNewest(conv("Hallo Alex,\n\nnoch etwas anderes: der Raum für die Übergabe hat sich geändert."), quoted: top))
    }

    @Test func quotedHistoryFillsTheThread() {
        let now = Date()
        let known = [InboxMessage(id: "9", sender: "Lena Brandt", text: MailThread.parse(quote)[0].body, date: now, isFromMe: false)]
        let history = MailThread.messages(MailThread.parse(quote), myAddresses: ["alex@example.com"], myName: "Alex Winter", now: now)
        let m = MailMatch.merged(known, history: history)
        #expect(m.map(\.isFromMe) == [true, false])
        #expect(m.last?.id == "9")
    }

    @Test func bodyStartsLowercaseAfterGermanGreeting() {
        #expect(SmallPrompt.framed("Ich schicke es morgen.", greeting: "Hallo Lena,", signOff: "", lang: "de") == "Hallo Lena,\n\nich schicke es morgen.")
        #expect(SmallPrompt.framed("Sie bekommen es morgen.", greeting: "Hallo Frau Kessler,", signOff: "", lang: "de").contains("\nSie bekommen"))
        #expect(SmallPrompt.framed("I will send it.", greeting: "Hi Sam,", signOff: "", lang: "en").contains("\nI will"))
    }

    @Test func ownMailsWithoutSignature() {
        let mail = "Hallo Lena,\n\npasst, ich schicke es morgen.\n\nViele Grüße\nAlex\n\nAlex Winter\nNordlicht Robotics GmbH\nHafenstr. 1\nTel. 040 123456"
        #expect(MailBody.withoutSignature(mail, name: "Alex Winter") == "Hallo Lena,\n\npasst, ich schicke es morgen.\n\nViele Grüße\nAlex")
        let noName = "Hi Tom,\n\ndanke dir, bis morgen."
        #expect(MailBody.withoutSignature(noName, name: "Alex Winter") == noName)
    }

    @Test func styleUsesMailsInSameLanguageAndAddress() {
        let own = ["Hallo Frau Kessler,\n\nkönnten Sie mir die Unterlagen bitte noch einmal schicken?\n\nMit freundlichen Grüßen\nAlex Winter",
                   "Hi Tom,\n\ncould you send me the slides before the meeting tomorrow?\n\nBest,\nAlex",
                   "Hallo Lena,\n\nkannst du mir das Angebot bitte bis morgen schicken?\n\nViele Grüße\nAlex"]
        let du = MailStyle.examples(own, question: "Wann kommt das Angebot?", language: "de", address: .du)
        #expect(du.count == 1 && du[0].hasPrefix("Hallo Lena"))
        let sie = MailStyle.examples(own, question: "Wann kommen die Unterlagen?", language: "de", address: .sie)
        #expect(sie.count == 1 && sie[0].hasPrefix("Hallo Frau Kessler"))
    }

    @Test func promptUsesOwnMailsAndThread() {
        var c = MailThread.conversation(quote, myAddresses: ["alex@example.com"], myName: "Alex Winter")!
        c.ownHistory = ["Hallo Lena,\n\nkannst du mir das Angebot bitte noch einmal schicken?\n\nViele Grüße\nAlex"]
        c.historyIsGeneral = false
        c.related = [InboxMessage(id: "r", sender: "Lena Brandt", text: "Der Raum ist gebucht.", date: Date(), isFromMe: false)]
        let p = InboxPrompt.user(c, tone: ToneProfile.build(for: c), myName: "Alex Winter", agenda: "", availability: "", memory: "")
        #expect(p.contains("Betreff: AW: Angebot Nordlicht"))
        #expect(p.contains("Ich: Hallo Lena,"))
        #expect(p.contains("Echte eigene Mails an Lena Brandt"))
        #expect(p.contains("Der Raum ist gebucht."))
        // Ohne eigene Mails an die Person gelten ihre Anrede und Förmlichkeit
        c.historyIsGeneral = true
        #expect(ToneProfile.build(for: c).isWith("Lena Brandt") == false)
    }
}
