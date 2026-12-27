import Testing
import Foundation
@testable import AttachBarCore

@Suite("Mails sortieren")
struct MailTriageTests {
    @Test func asksForSomething() {
        for t in ["Hallo Alex,\n\nkannst du mir die Folien schicken?\n\nViele Grüße\nTom",
                  "Hallo Alex,\n\nich habe den Entwurf angehängt. Gib mir bitte kurz Bescheid.\n\nLena",
                  "Hi Alex,\n\nthe draft is attached. Let me know what you think.\n\nBest,\nSam",
                  "Guten Tag Alex Winter,\n\nanbei das Angebot. Wir freuen uns auf Ihre Rückmeldung.\n\nPetra Kessler",
                  "Bonjour Alex, voici le document dont nous avons parlé hier soir au téléphone."] { #expect(MailTriage.asks(t), "\(t)") }
        for t in ["Hallo Alex,\n\nanbei das Protokoll von gestern.\n\nViele Grüße\nTom",
                  "Hi Alex,\n\nthanks, got it. Let me know if you have any questions.\n\nBest,\nSam",
                  "Hallo Alex,\n\nich habe alles überwiesen. Melde dich gern bei Fragen.\n\nLena", ""] { #expect(!MailTriage.asks(t), "\(t)") }
    }

    @Test func whichMailsAreShown() {
        func wanted(_ sender: String, _ text: String, raw: String = "", direct: Bool = true, focused: Bool = true, known: Bool = false) -> Bool {
            MailTriage.wanted(sender: sender, subject: "Hallo", text: text, raw: raw, direct: direct, focused: focused, known: known, myName: "Alex Winter")
        }
        let question = "Hallo Alex, kannst du mir die Folien schicken?"
        #expect(wanted("tom@example.com", question))
        // Ein kleines Büro schreibt oft von info@: mit einer Frage zählt die Mail
        #expect(wanted("info@kessler.example", question))
        #expect(!wanted("info@kessler.example", "Unser Weihnachtsangebot ist da."))
        #expect(!wanted("no-reply@example.com", question))
        #expect(!wanted("tom@example.com", "Neue Angebote! Hier unsubscribe."))
        #expect(!wanted("tom@example.com", question, raw: question + "\n--\nNewsletter abbestellen"))
        // Nur in CC: außer man ist mit Namen gefragt
        #expect(!wanted("tom@example.com", "Hallo Lena, kannst du das übernehmen?", direct: false))
        #expect(wanted("tom@example.com", "Hallo zusammen,\n\n@Alex kannst du das übernehmen?", direct: false))
        // Von Outlook unter "Sonstige" abgelegt
        #expect(wanted("tom@example.com", question, focused: false, known: true))
        #expect(!wanted("tom@example.com", question, focused: false))
    }

    @Test func infoMailsGoLast() {
        func c(_ t: String) -> Conversation {
            Conversation(channel: .mail, chatID: t, name: "Tom Weber", isGroup: false, handle: "tom@example.com",
                         messages: [InboxMessage(id: "1", sender: "Tom Weber", text: t, date: Date().addingTimeInterval(-3600), isFromMe: false)])
        }
        let info = c("Hallo Alex, anbei das Protokoll von gestern."), ask = c("Hallo Alex, wann passt es dir?")
        #expect(MailTriage.isJustInfo(info) && !MailTriage.isJustInfo(ask))
        #expect(Inbox.priority(ask) > Inbox.priority(info))
    }

    @Test func oldMailsStayChatsDoNot() {
        func c(_ ch: Channel) -> Conversation {
            Conversation(channel: ch, chatID: "x", name: "Tom", isGroup: false, handle: "",
                         messages: [InboxMessage(id: "1", sender: "Tom", text: "Kannst du mir bitte noch die Folien schicken?", date: Date().addingTimeInterval(-9 * 86400), isFromMe: false)])
        }
        #expect(Inbox.needsReply(c(.mail), myNames: ["Alex"]))
        #expect(!Inbox.needsReply(c(.whatsapp), myNames: ["Alex"]))
    }
}

@Suite("Nachfassen")
struct FollowUpTests {
    let now = Date(timeIntervalSince1970: 1_767_600_000)
    func sent(_ id: String, days: Double, _ text: String = "Hallo Tom,\n\nkannst du mir das Angebot schicken?", to: String = "tom@example.com", thread: String? = nil) -> FollowUp.Sent {
        .init(id: id, thread: thread ?? id, subject: "Angebot", text: text, account: "alex@example.com", to: [("Tom Weber", to)], date: now.addingTimeInterval(-days * 86400))
    }

    @Test func onlyOpenQuestions() {
        let list = [sent("neu", days: 1), sent("offen", days: 5), sent("alt", days: 30, to: "lena@example.com"),
                    sent("danke", days: 6, "Hallo Mia,\n\ndanke, passt so.", to: "mia@example.com"),
                    sent("maschine", days: 5, to: "no-reply@example.com")]
        #expect(FollowUp.open(list, received: [], mine: ["alex@example.com"], now: now).map(\.id) == ["offen"])
    }

    @Test func anyAnswerCounts() {
        let s = [sent("a", days: 5)]
        func open(_ r: FollowUp.Received) -> Bool { !FollowUp.open(s, received: [r], mine: [], now: now).isEmpty }
        #expect(!open(.init(thread: "a", from: "kollegin@example.com", date: now.addingTimeInterval(-86400))))
        #expect(!open(.init(thread: "anders", from: "tom@example.com", date: now.addingTimeInterval(-86400))))
        #expect(open(.init(thread: "a", from: "tom@example.com", date: now.addingTimeInterval(-8 * 86400))))
        // Selbst schon nachgefragt: Es zählt die neueste eigene Mail im Verlauf
        #expect(FollowUp.open(s + [sent("b", days: 1, thread: "a")], received: [], mine: [], now: now).isEmpty)
    }

    @Test func remindersNameTheMail() {
        let c = FollowUp.conversation(sent("a", days: 5), source: "test", own: [], general: true)
        #expect(c.isFollowUp && c.last?.isFromMe == true)
        let r = FollowUp.replies(c, tone: ToneProfile(), myName: "Alex Winter")
        #expect(r.count == 3)
        #expect(r.allSatisfy { $0.text.hasPrefix("Hallo Tom,") && $0.text.contains("„Angebot“") && $0.text.hasSuffix("Alex") && ToneSignals.address($0.text) != .sie })
        let formal = FollowUp.conversation(sent("f", days: 5, "Guten Tag Petra Kessler,\n\nkönnten Sie mir bitte die Unterlagen schicken?"), source: "test", own: [], general: true)
        #expect(FollowUp.replies(formal, tone: ToneProfile(), myName: "Alex Winter").allSatisfy { ToneSignals.address($0.text) != .du })
    }
}

@Suite("Mail aus Stichworten")
struct MailNotesTests {
    @Test func greetingStays() {
        #expect(MailNotes.split("Hallo Tom,\n\nja passt, ab 15 uhr") == ("Hallo Tom,", "ja passt, ab 15 uhr"))
        #expect(MailNotes.split("ja passt\nab 15 uhr") == ("", "ja passt\nab 15 uhr"))
        #expect(!MailNotes.usable(" ") && !MailNotes.usable("1") && MailNotes.usable("ja"))
    }

    @Test func nothingLostNothingInvented() {
        let mail = "Passt dir Dienstag um 14 Uhr?"
        #expect(MailNotes.isFaithful("Das passt mir, aber erst ab 15 Uhr.", notes: "ja ab 15 uhr", mail: mail))
        #expect(MailNotes.isFaithful("Dienstag 14 Uhr passt mir.", notes: "ja passt", mail: mail))
        #expect(!MailNotes.isFaithful("Das passt mir gut.", notes: "ja ab 15 uhr", mail: mail))
        #expect(!MailNotes.isFaithful("Das passt mir ab 15 Uhr, ich habe bis 17 Uhr Zeit.", notes: "ja ab 15 uhr", mail: mail))
        #expect(!MailNotes.isFaithful("Das passt mir gut.", notes: "nein passt nicht", mail: mail))
    }

    @Test func theyMeansTheReader() {
        #expect(MailNotes.parts("ja, frag ob er kommen kann") == ["ja", "frag ob du kommen kann"])
        #expect(MailNotes.parts("frag wann sie es abholen will", formal: true) == ["frag wann Sie es abholen will"])
        #expect(MailNotes.parts("frag ob sie schon fertig sind") == ["frag ob sie schon fertig sind"])
        #expect(!MailNotes.isFaithful("Der Schlüssel ist gestern überwiesen worden.", notes: "ist gestern überwiesen worden", mail: "Die Rechnung ist offen."))
        #expect(!MailNotes.isFaithful("Das passt mir. Wäre online auch okay?", notes: "ja passt", mail: "Passt dir Dienstag?"))
    }

    @Test func shortMailKeepsItsText() {
        #expect(SmallMail.body("Hallo Alex, passt dir morgen?") == "passt dir morgen?")
        #expect(SmallMail.body("Hallo Alex,\nanbei die Folien.") == "anbei die Folien.")
    }

    @Test func plainAndCleaned() {
        #expect(MailNotes.plain("ja passt ab 15 uhr\nbring kuchen mit") == "Ja passt ab 15 Uhr.\nBring kuchen mit.")
        #expect(MailNotes.cleaned("Text: Das passt mir.\n\nNotizen: noch eins\nText: Nein.") == "Das passt mir.")
    }

    @Test func requestForSmallModel() throws {
        let c = Conversation(channel: .mail, chatID: "x", name: "Tom Weber", isGroup: false, handle: "tom@example.com",
                             messages: [InboxMessage(id: "1", sender: "Tom Weber", text: "Hallo Alex, passt dir Dienstag um 14 Uhr?", date: Date(), isFromMe: false)])
        let user = InboxPrompt.user(c, tone: ToneProfile(), myName: "Alex Winter", agenda: "", availability: "", memory: "", small: true, notes: "ja passt")
        let r = try #require(SmallRequest.decode(user)).request
        #expect(r.kind == .mailNotes && r.text == "ja passt" && r.greeting == "Hallo Tom," && r.signOff.hasSuffix("Alex"))
        let big = InboxPrompt.user(c, tone: ToneProfile(), myName: "Alex Winter", agenda: "", availability: "", memory: "", notes: "ja passt")
        #expect(big.contains("<<<ja passt>>>") && !big.contains("Schlage drei"))
    }
}
