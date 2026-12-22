import Foundation
import Testing
@testable import AttachBarCore

struct InboxTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func msg(_ text: String, me: Bool, hoursAgo: Double, sender: String = "") -> InboxMessage {
        InboxMessage(id: UUID().uuidString, sender: sender, text: text, date: now.addingTimeInterval(-hoursAgo * 3600), isFromMe: me)
    }

    func chat(_ messages: [InboxMessage], group: Bool = false) -> Conversation {
        Conversation(channel: .whatsapp, chatID: "x", name: "Jan", isGroup: group, handle: "+49123", messages: messages)
    }

    @Test func openQuestionNeedsReplyButClosersDoNot() {
        let open = chat([msg("Hi, bist du Donnerstag in Paris?", me: false, hoursAgo: 2)])
        #expect(Inbox.needsReply(open, myNames: ["Alex"], now: now))
        let answered = chat([msg("Bist du da?", me: false, hoursAgo: 3), msg("Ja, ab 10", me: true, hoursAgo: 2)])
        #expect(!Inbox.needsReply(answered, myNames: ["Alex"], now: now))
        let closer = chat([msg("Ja, ab 10", me: true, hoursAgo: 3), msg("Super, danke! 👍", me: false, hoursAgo: 2)])
        #expect(!Inbox.needsReply(closer, myNames: ["Alex"], now: now))
        let emoji = chat([msg("Bis morgen", me: true, hoursAgo: 3), msg("👍🏼", me: false, hoursAgo: 2)])
        #expect(!Inbox.needsReply(emoji, myNames: ["Alex"], now: now))
        let stale = chat([msg("bin dran", me: true, hoursAgo: 30), msg("Ja in 1min", me: false, hoursAgo: 20)])
        #expect(!Inbox.needsReply(stale, myNames: ["Alex"], now: now))
        let fresh = chat([msg("bin dran", me: true, hoursAgo: 3), msg("Ja in 1min", me: false, hoursAgo: 2)])
        #expect(Inbox.needsReply(fresh, myNames: ["Alex"], now: now))
        let done = chat([msg("Link?", me: true, hoursAgo: 3), msg("Kommt", me: false, hoursAgo: 2), msg("done", me: false, hoursAgo: 2)])
        #expect(!Inbox.needsReply(done, myNames: ["Alex"], now: now))
        let old = chat([msg("Hast du Zeit?", me: false, hoursAgo: 24 * 10)])
        #expect(!Inbox.needsReply(old, myNames: ["Alex"], now: now))
    }

    @Test func channelsWithoutOwnMessagesAreSkipped() {
        var c = chat((0..<8).map { msg("News \($0)", me: false, hoursAgo: Double(10 - $0)) })
        #expect(!Inbox.needsReply(c, myNames: ["Alex"], now: now))
        c.ownHistory = ["hey"]
        #expect(Inbox.needsReply(c, myNames: ["Alex"], now: now))
        let firstContact = chat([msg("Hallo, ich bin Lea von Acme. Hast du kurz Zeit?", me: false, hoursAgo: 1)])
        #expect(Inbox.needsReply(firstContact, myNames: ["Alex"], now: now))
    }

    @Test func groupsOnlyWhenNamed() {
        let general = chat([msg("Wer kommt heute mit?", me: false, hoursAgo: 1, sender: "Anna")], group: true)
        #expect(!Inbox.needsReply(general, myNames: ["Alex"], now: now))
        let named = chat([msg("Alex, kannst du die Liste schicken?", me: false, hoursAgo: 1, sender: "Anna")], group: true)
        #expect(Inbox.needsReply(named, myNames: ["Alex"], now: now))
        let substring = chat([msg("Der Alexander kommt auch", me: false, hoursAgo: 1, sender: "Anna")], group: true)
        #expect(!Inbox.needsReply(substring, myNames: ["Alex"], now: now))
    }

    @Test func unansweredCollectsSinceLastOwn() {
        let c = chat([msg("A", me: false, hoursAgo: 5), msg("B", me: true, hoursAgo: 4),
                      msg("C", me: false, hoursAgo: 3), msg("D?", me: false, hoursAgo: 2)])
        #expect(c.unanswered.map(\.text) == ["C", "D?"])
        #expect(Inbox.priority(c, now: now) > Inbox.priority(chat([msg("C", me: false, hoursAgo: 0.1)]), now: now))
    }

    @Test func toneProfileDuShortLowercaseEmoji() {
        let own = ["hey, bin gleich da 😅", "klar, passt dir 14 uhr?", "hab dir den link geschickt", "haha ja", "ok cool 😅",
                   "kannst du mir die nummer schicken?"]
        let t = ToneProfile.build(from: own)
        #expect(t.address == .du)
        #expect(t.lowercaseStart > 0.6)
        #expect(t.medianWords <= 6)
        #expect(t.topEmojis.first == "😅")
        #expect(t.summary.contains("informal (du)") && t.summary.contains("lowercase"))
    }

    @Test func toneProfileSieFormal() {
        let own = ["Sehr geehrte Frau Weber, vielen Dank für Ihre Nachricht. Gerne komme ich am Donnerstag vorbei. Beste Grüße",
                   "Sehr geehrte Frau Weber, anbei sende ich Ihnen die Unterlagen. Beste Grüße",
                   "Sehr geehrte Frau Weber, passt Ihnen der Termin um 14 Uhr? Beste Grüße"]
        let t = ToneProfile.build(from: own)
        #expect(t.address == .sie)
        #expect(t.greeting == "sehr geehrte")
        #expect(t.signOff == "beste grüße")
        #expect(t.emojiRate == 0)
    }

    @Test func parsesThreeDistinctSuggestions() {
        let raw = """
        {"replies":[{"label":"Zusagen","text":"Ja, Do passt!"},{"label":"Absagen","text":"Do bin ich leider in Paris"},
        {"label":"Doppelt","text":"ja, do passt!"},{"label":"Nachfragen","text":"Wann genau?"}]}
        """
        let s = InboxPrompt.parse(raw)
        #expect(s.map(\.label) == ["Zusagen", "Absagen", "Nachfragen"])
    }
}

struct MailTextTests {
    @Test func stripsQuotedHistory() {
        let body = """
        Hallo Alex,

        passt Donnerstag um 10?


        Beste Grüße
        Anna

        Von: Alex Berger <alex@nordwerk.example>
        Gesendet: Montag
        Alter Text
        """
        let t = MailBody.stripQuoted(body)
        #expect(t.hasPrefix("Hallo Alex") && t.hasSuffix("Anna"))
        #expect(!t.contains("Alter Text") && !t.contains("\n\n\n"))
        #expect(MailBody.stripQuoted("Danke!\n\nOn Mon, Dec 1, 2026 Anna wrote:\n> alt") == "Danke!")
    }

    @Test func automatedSenders() {
        #expect(MailBody.isAutomated(sender: "no-reply@luma.com", subject: "You're in"))
        #expect(MailBody.isAutomated(sender: "anna@firma.de", subject: "Automatische Antwort: Urlaub"))
        #expect(!MailBody.isAutomated(sender: "anna@nordlicht.example", subject: "Interview Thesis"))
    }

    @Test func mailSignOffFromLastLines() {
        let own = ["Hallo Anna,\n\ndanke dir.\n\nBeste Grüße\nAlex", "Hi Tom,\n\npasst.\n\nBeste Grüße\nAlex",
                   "Hallo Lisa,\n\nanbei.\n\nBeste Grüße\nAlex"]
        #expect(ToneProfile.build(from: own).signOff == "beste grüße")
    }
}

struct ComposeTests {
    @Test func findsSupervisorByDescription() {
        let cands = [
            RecipientMatch.Candidate(name: "Jan Müller", address: "jan@nordwerk.example", channel: .mail, context: "Pipeline Sync, Pitch Deck"),
            RecipientMatch.Candidate(name: "Anna Weber", address: "anna@nordlicht.example", channel: .mail,
                                     context: "Interview für die Thesis · Bachelorarbeit Termin 16.12."),
            RecipientMatch.Candidate(name: "Lucas Rehm", address: "+49176", channel: .whatsapp, context: "3. stock"),
        ]
        #expect(RecipientMatch.rank("meine Bachelorarbeitsbetreuerin", cands).first?.name == "Anna Weber")
        #expect(RecipientMatch.rank("luc", cands).first?.name == "Lucas Rehm")
        #expect(RecipientMatch.rank("zzz", cands).isEmpty)
    }

    @Test func parsesDraft() {
        let d = ComposePrompt.parse(#"{"subject":"Feedback Bachelorarbeit","text":"Liebe Frau Weber,\n\nwäre ein Termin möglich?\n\nBeste Grüße\nAlex"}"#)
        #expect(d?.subject == "Feedback Bachelorarbeit" && d?.text.hasSuffix("Alex") == true)
    }
}

struct MIMETextTests {
    @Test func readsQuotedPrintableMultipart() {
        let msg = """
        From: Alex <alex@nordwerk.example>\r
        Content-Type: multipart/alternative; boundary="XYZ"\r
        \r
        --XYZ\r
        Content-Type: text/plain; charset=utf-8\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        Hallo Anna,=0A=0Ad=C3=A4nke dir f=C3=BCr den Termin.=0A=0ABeste Gr=C3=BC=C3=9Fe=0AAlex\r
        --XYZ\r
        Content-Type: text/html\r
        \r
        <p>ignored</p>\r
        --XYZ--\r
        """
        let emlx = Data("\(msg.utf8.count)\n".utf8) + Data(msg.utf8)
        let t = MIMEText.text(fromEMLX: emlx)
        #expect(t?.hasPrefix("Hallo Anna,") == true)
        #expect(t?.contains("dänke dir für den Termin") == true)
        #expect(t?.hasSuffix("Beste Grüße\nAlex") == true)
    }

    @Test func htmlOnlyAndBase64() {
        let html = "Content-Type: text/html; charset=utf-8\nContent-Transfer-Encoding: base64\n\n" + Data("<div>Hi Tom,<br>passt!</div>".utf8).base64EncodedString()
        #expect(MIMEText.text(fromMessage: Data(html.utf8)) == "Hi Tom,\npasst!")
    }

    @Test func replyLanguageFollowsLastMessageNotHistory() {
        func m(_ t: String, _ me: Bool) -> InboxMessage { InboxMessage(id: UUID().uuidString, sender: "", text: t, date: Date(), isFromMe: me) }
        var c = Conversation(channel: .mail, chatID: "x", name: "Petra", isGroup: false, handle: "s@uni.example",
                             messages: [m("Dear Dr. Sommer, please find attached my current progress on the thesis.", true),
                                        m("Lieber Herr Berger, vielen Dank für das Update. Die Eingrenzung im Titel können wir gerne marginal abändern.", false)])
        #expect(InboxPrompt.replyLanguage(c) == "de")
        let p = InboxPrompt.user(c, tone: ToneProfile.build(from: ["Dear Dr. Sommer, thank you very much for your feedback."]),
                                 myName: "Alex Berger", agenda: "", availability: "", memory: "")
        #expect(p.contains("Antwortsprache: Deutsch"))
        c.messages = [m("ok", false)]
        #expect(InboxPrompt.replyLanguage(c) == nil)
        let s = [InboxPrompt.Suggestion(label: "a", text: "Dear Dr. Sommer, thank you very much for your quick reply and the adjustment."),
                 InboxPrompt.Suggestion(label: "b", text: "Liebe Frau Dr. Sommer, vielen Dank für Ihre schnelle Rückmeldung und die Anpassung.")]
        #expect(InboxPrompt.inLanguage(s, "de").map(\.label) == ["b"])
    }
}

@Suite struct ChatImagesTests {
    private func msg(_ id: String, _ text: String, me: Bool = false, image: String? = nil, note: String? = nil) -> InboxMessage {
        InboxMessage(id: id, sender: "", text: text, date: Date(), isFromMe: me, imagePath: image, imageNote: note)
    }

    @Test func placeholderIsReplacedByTheDescription() {
        #expect(msg("1", "[Image]", image: "/a.jpg", note: "Foto, erkannt: dog").promptText == "[Bild: Foto, erkannt: dog]")
        #expect(msg("1", "welches?", image: "/a.jpg", note: "Foto").promptText == "welches? [Bild: Foto]")
        #expect(msg("1", "[Image]").promptText == "[Image]")
    }

    @Test func picksTheUnansweredImagesFirst() {
        let c = Conversation(channel: .whatsapp, chatID: "x", name: "Anna", isGroup: false, handle: "", messages: [
            msg("1", "[Image]", image: "/old.jpg"),
            msg("2", "schick ich dir", me: true),
            msg("3", "[Image]", image: "/a.jpg"),
            msg("4", "[Image]", image: "/b.jpg"),
            msg("5", "welches findest du besser?"),
        ])
        #expect(ChatImages.relevant(c).map(\.id) == ["3", "4"])
    }

    @Test func fallsBackToRecentImagesOfTheOtherPerson() {
        let c = Conversation(channel: .imessage, chatID: "x", name: "Ben", isGroup: false, handle: "", messages: [
            msg("1", "[Image]", image: "/a.jpg"),
            msg("2", "[Image]", me: true, image: "/mine.jpg"),
            msg("3", "haha", me: true),
        ])
        #expect(ChatImages.relevant(c).map(\.id) == ["1"])
    }

    @Test func noteNamesKindLabelsAndText() {
        let n = ChatImages.note(labels: ["dog", "structure", "beach"], text: "Happy  Birthday", isSticker: false)
        #expect(n == "Foto, erkannt: dog, beach · Text im Bild: \"Happy Birthday\"")
        #expect(ChatImages.note(labels: [], text: "", isSticker: true) == "Sticker")
        let long = Array(repeating: "Wort", count: 30).joined(separator: " ")
        #expect(ChatImages.note(labels: [], text: long, isSticker: false).hasPrefix("Screenshot oder Dokument"))
    }

    @Test func oldCachedMessagesStillDecode() throws {
        let json = #"{"id":"1","sender":"","text":"hi","date":0,"isFromMe":false}"#
        let m = try JSONDecoder().decode(InboxMessage.self, from: Data(json.utf8))
        #expect(m.imagePath == nil && m.imageNote == nil)
    }
}

@Suite struct ReplyLanguageTests {
    private func mail(_ id: String, _ text: String) -> InboxMessage {
        InboxMessage(id: id, sender: "Tom", text: text, date: Date(), isFromMe: false)
    }

    @Test func newestMessageDecidesTheLanguage() {
        let c = Conversation(channel: .mail, chatID: "m", name: "Tom Vogel", isGroup: false, handle: "m@x.com", messages: [
            mail("1", "Hi Alex, we are raising a pre-seed round for Ledgerly, an AI-native accounting platform for European SMEs. Would you be open to a short call next week? Best, Tom"),
            mail("2", "Hi Alex,\n\nKurzer Nachtrag zu meiner letzten Mail.\n\nIhr investiert laut Website auch in kleinere Runden. Unsere liegt genau in diesem Bereich.\n\nPasst das in euer Portfolio?\n\nBeste Grüße,\nMark\n\nOn Mon, 7 Dec 2026, Tom Vogel wrote:\n> Hi Alex, we are raising a pre-seed round for Ledgerly, an AI-native accounting platform for European SMEs."),
        ])
        #expect(InboxPrompt.replyLanguage(c) == "de")
    }

    @Test func shortNewestMessageFallsBackToAllOpenOnes() {
        let c = Conversation(channel: .mail, chatID: "m", name: "Tom", isGroup: false, handle: "m@x.com", messages: [
            mail("1", "Hi Alex, we are raising a pre-seed round and would love to tell you more about it next week."),
            mail("2", "Any thoughts?"),
        ])
        #expect(InboxPrompt.replyLanguage(c) == "en")
    }
}
