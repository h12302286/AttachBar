import Foundation
import Testing
@testable import AttachBarCore

struct AddressingTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let me = ["Alex", "Winter"]

    func msg(_ text: String, from: String = "", minutesAgo: Double, addressed: Addressing.Target? = nil) -> InboxMessage {
        var m = InboxMessage(id: UUID().uuidString, sender: from == "me" ? "" : from, text: text,
                             date: now.addingTimeInterval(-minutesAgo * 60), isFromMe: from == "me")
        m.addressed = addressed
        return m
    }

    func group(_ messages: [InboxMessage]) -> Conversation {
        Conversation(channel: .whatsapp, chatID: "g", name: "Radgruppe", isGroup: true, handle: "", messages: messages, ownHistory: ["hey", "bin dabei"])
    }

    @Test func mentions() {
        #expect(Addressing.mention("@Mia du hast ein zelt oder?", myNames: me) == .other)
        #expect(Addressing.mention("@~Mia Berg hast du ein zelt?", myNames: me) == .other)
        #expect(Addressing.mention("@\u{2068}Mia\u{2069} hast du ein zelt?", myNames: me) == .other)
        #expect(Addressing.mention("@Alex kommst du?", myNames: me) == .me)
        #expect(Addressing.mention("@Mia @Alex wer fährt?", myNames: me) == .me)
        #expect(Addressing.mention("@Winter, Alex bitte prüfen", myNames: me) == .me)
        #expect(Addressing.mention("@AlexWinter bitte prüfen", myNames: me) == .me)
        #expect(Addressing.mention("@alle morgen 10 uhr", myNames: me) == .everyone)
        #expect(Addressing.mention("schreib an mia@example.com", myNames: me) == nil)
        #expect(Addressing.mention("@jemand hast du zeit?", myNames: me) == nil)
        // Der eigene Nachname ist auch ein Vorname
        #expect(Addressing.mention("@Winter kommst du?", myNames: me) == .other)
    }

    @Test func directAddressWithoutAt() {
        let members = ["Mia Berg", "Tom Weber"]
        #expect(Addressing.target("Mia, hast du die Liste?", myNames: me, members: members) == .other)
        #expect(Addressing.target("kommst du auch, Tom?", myNames: me, members: members) == .other)
        #expect(Addressing.target("Alex kannst du fahren?", myNames: me, members: members) == .me)
        #expect(Addressing.target("Mia / Tom: wie kommt Alex an den Schlüssel?", myNames: me, members: members) == .other)
        #expect(Addressing.target("Mia und Alex, könnt ihr das machen?", myNames: me, members: members) == .me)
        #expect(Addressing.target("Brot, Käse und Wein, wer bringt was?", myNames: me, members: members) == nil)
        #expect(Addressing.target("Morgen, wer kommt?", myNames: me, members: members) == nil)
    }

    @Test func mentionOfSomeoneElseGetsNoReply() {
        let c = group([msg("war gut gestern", from: "Tom", minutesAgo: 90),
                       msg("@Mia du hast ein zelt oder? meine schwester gibt eins ab", from: "Tom", minutesAgo: 5)])
        #expect(Addressing.forMe(c, myNames: me, now: now).isEmpty)
        #expect(!Inbox.needsReply(c, myNames: me, now: now))
        // Auch wenn der eigene Name darin vorkommt
        let named = group([msg("@Mia hast du das zelt von Alex?", from: "Tom", minutesAgo: 5)])
        #expect(Addressing.forMe(named, myNames: me, now: now).isEmpty)
        #expect(!Inbox.needsReply(named, myNames: me, now: now))
        let known = group([msg("@jemand hast du ein zelt?", from: "Tom", minutesAgo: 5, addressed: .other)])
        #expect(Addressing.forMe(known, myNames: me, now: now).isEmpty)
    }

    @Test func messagesForMeStillGetReplies() {
        let c = group([msg("@Alex bringst du die pumpe mit?", from: "Tom", minutesAgo: 20),
                       msg("@Mia und du das flickzeug?", from: "Tom", minutesAgo: 5)])
        #expect(Addressing.forMe(c, myNames: me, now: now).map(\.text) == ["@Alex bringst du die pumpe mit?"])
        #expect(Inbox.needsReply(c, myNames: me, now: now))
        let answer = group([msg("ich bring die pumpe mit", from: "me", minutesAgo: 20), msg("hast du auch flickzeug?", from: "Tom", minutesAgo: 5)])
        #expect(Addressing.forMe(answer, myNames: me, now: now).count == 1)
        let talk = group([msg("ich fahr mit dem auto", from: "Mia", minutesAgo: 20), msg("nimmst du mich mit, hast du noch platz bei dir?", from: "Tom", minutesAgo: 5)])
        #expect(Addressing.forMe(talk, myNames: me, now: now).isEmpty)
        let open = group([msg("wer kommt samstag mit?", from: "Tom", minutesAgo: 20), msg("ich!", from: "Mia", minutesAgo: 5)])
        #expect(Addressing.forMe(open, myNames: me, now: now).map(\.text) == ["wer kommt samstag mit?"])
        let statement = group([msg("bin jetzt daheim angekommen", from: "Tom", minutesAgo: 5)])
        #expect(Addressing.forMe(statement, myNames: me, now: now).isEmpty)
    }

    @Test func numericMentionsAreResolved() {
        let names = ["111222333444": "Mia Berg"]
        let other = Addressing.resolve("@111222333444 du hast ein zelt oder?", myIDs: ["999888777666"], myName: "Alex Winter") { names[$0] }
        #expect(other?.text == "@Mia Berg du hast ein zelt oder?")
        #expect(other?.target == .other)
        #expect(other?.parts == [" du hast ein zelt oder?"])
        let mine = Addressing.resolve("hey @999888777666 kommst du?", myIDs: ["999888777666"], myName: "Alex Winter") { _ in nil }
        #expect(mine?.target == .me)
        #expect(mine?.text == "hey @Alex Winter kommst du?")
        // Weder eigene Kennung noch Name bekannt: offen lassen
        let open = Addressing.resolve("@555666777888 kommst du?", myIDs: [], myName: "Alex Winter") { _ in nil }
        #expect(open?.target == nil && open != nil)
        #expect(Addressing.resolve("ruf an: 0176 1234567", myIDs: [], myName: "Alex Winter") { _ in nil } == nil)
    }

    @Test func screenTextOfUnknownChats() {
        let screen = """
        message, war gut, 10:02, Received from Tom Weber
        message, fand ich auch, 10:04, Received from Mia Berg
        message, @Mia Berg du hast ein zelt oder?, 11:08, Received from Tom Weber
        """
        func other(_ s: String) -> Bool { ReplyPrompt.isForOther(s, screen: screen, myNames: me) }
        #expect(other("message, @Mia Berg du hast ein zelt oder?, 11:08, Received from Tom Weber"))
        #expect(other("message, Mia, hast du ein zelt?, 11:08, Received from Tom Weber"))
        #expect(!other("message, @Alex hast du ein zelt?, 11:08, Received from Tom Weber"))
        #expect(!other("message, wer kommt mit?, 11:08, Received from Tom Weber"))
    }

    @Test func chatIsFoundByTextBesideTheMention() {
        var m = msg("@Mia Berg du hast ein zelt oder? meine schwester gibt eins ab", from: "Tom", minutesAgo: 5)
        m.screenParts = [" du hast ein zelt oder? meine schwester gibt eins ab"]
        let c = group([m])
        #expect(ChatMatch.best(in: [c], screen: "Radgruppe\nmessage, @~mia.b du hast ein zelt oder? meine schwester gibt eins ab, 11:08", window: "WhatsApp")?.chatID == "g")
    }

    @Test func mailToSeveralThatAddressesSomeoneElse() {
        func mail(_ text: String, others: [String]) -> Conversation {
            Conversation(channel: .mail, chatID: "m", name: "Lena Brandt", isGroup: false, handle: "lena@example.com",
                         messages: [msg(text, from: "Lena Brandt", minutesAgo: 30)], others: others)
        }
        #expect(!Inbox.needsReply(mail("Hallo Tom,\nkannst du die Folien schicken?", others: ["tom@example.com"]), myNames: me, now: now))
        #expect(Inbox.needsReply(mail("Hallo Alex,\nkannst du die Folien schicken?", others: ["tom@example.com"]), myNames: me, now: now))
        #expect(Inbox.needsReply(mail("Hallo Tom,\nkannst du die Folien schicken? Alex bringt den Beamer mit, oder?", others: ["tom@example.com"]), myNames: me, now: now))
        #expect(Inbox.needsReply(mail("Hallo zusammen,\nwer kann am Freitag?", others: ["tom@example.com"]), myNames: me, now: now))
        #expect(Inbox.needsReply(mail("Hallo Herr Winter,\npasst Ihnen Freitag?", others: ["tom@example.com"]), myNames: me, now: now))
    }
}
