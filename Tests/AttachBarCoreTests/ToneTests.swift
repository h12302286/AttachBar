import Foundation
import Testing
@testable import AttachBarCore

/// Ton der Antwortvorschläge: Merkmale messen, Verlauf richtig deuten, feste Merkmale durchsetzen.
@Suite struct ToneTests {
    func msg(_ t: String, me: Bool = false) -> InboxMessage { InboxMessage(id: UUID().uuidString, sender: me ? "" : "X", text: t, date: Date(), isFromMe: me) }

    @Test func signals() {
        #expect(ToneSignals.address("Könnten Sie mir das schicken? Danke Ihnen!") == .sie)
        #expect(ToneSignals.address("kannst du mir das schicken?") == .du)
        #expect(ToneSignals.address("Sie kommt morgen.") == .none)       // "sie" = 3. Person am Satzanfang
        #expect(ToneSignals.address("Thanks, see you then") == .none)
        #expect(ToneSignals.hasGreeting("Hallo Herr Krämer,\n\ndanke."))
        #expect(ToneSignals.hasGreeting("Hi Sam!"))
        #expect(!ToneSignals.hasGreeting("Hier ist der Link"))
        #expect(ToneSignals.hasSignOff("Hi Jana,\n\npasst.\n\nLG\nAlex", myName: "Alex Berger"))
        #expect(ToneSignals.hasSignOff("Hallo Oma, ich komme gern! Liebe Grüße, Alex"))
        #expect(ToneSignals.hasSignOff("Passt, danke!\nAlex", myName: "Alex Berger"))
        #expect(!ToneSignals.hasSignOff("Best day ever, thanks for organizing"))
        #expect(!ToneSignals.hasSignOff("klar, bin dabei 👍"))
        #expect(ToneSignals.hasEmoji("ok 👍") && !ToneSignals.hasEmoji("ok :)"))
        #expect(ToneSignals.greetedName("Sehr geehrte Frau Kessler,\n\nanbei") == "kessler")
        #expect(ToneSignals.greetedName("Hi Jana, kurze Frage") == "jana")
        #expect(ToneSignals.greetedName("Hallo zusammen,\n\nUpdate") == nil)
        #expect(ToneSignals.greetedName("hey, bin gleich da") == nil)
    }

    @Test func profileKnowsWhoTheHistoryWasFor() {
        let general = ToneProfile.build(from: ["Hi Jana,\n\nkurz zum Konzept.\n\nLG\nAlex", "Hey Tom,\n\npasst so.\n\nLG\nAlex",
                                               "Hi Jana,\n\ndanke dir!\n\nLG\nAlex"])
        #expect(general.isWith("Dr. Katrin Seidel") == false)
        #expect(general.isWith("Jana Lorenz") == true)
        #expect(general.signOffRate == 1 && general.greetingRate == 1)
        #expect(ToneProfile.build(from: ["klar", "bin dabei"]).isWith("Mo") == nil)
        let oma = ToneProfile.build(from: ["Hallo Oma, ich komme gern! Liebe Grüße, Alex", "Hallo Oma, danke! Liebe Grüße, Alex"])
        #expect(oma.signOff == "liebe grüße")
    }

    @Test func newFormalContactGetsSie() {
        // Allgemeine Mails an Kolleginnen (du), neue Anfrage einer Fremden auf Sie: Antwort auf Sie
        let tone = ToneProfile.build(from: ["Hi Jana,\n\nhast du kurz Zeit?\n\nLG\nAlex", "Hey Tom,\n\ndanke dir.\n\nLG\nAlex"])
        let c = Conversation(channel: .mail, chatID: "1", name: "Dr. Katrin Seidel", isGroup: false, handle: "",
                             messages: [msg("Sehr geehrter Herr Berger,\n\nhätten Sie Interesse an einem Vortrag bei uns im Februar?\n\nMit freundlichen Grüßen\nDr. Katrin Seidel")])
        #expect(InboxPrompt.address(c, tone: tone) == .sie)
        let user = InboxPrompt.user(c, tone: tone, myName: "Alex Berger", agenda: "", availability: "", memory: "")
        #expect(user.contains("Sie (Ihnen, Ihr)") && user.contains("Sehr geehrter Herr Berger") && user.contains("Mit freundlichen Grüßen"))
        let raw = #"{"replies":[{"label":"a","text":"Hi Katrin, klingt gut, wann habt ihr den Termin? LG Alex"},{"label":"b","text":"Sehr geehrte Frau Dr. Seidel,\n\nvielen Dank, ich habe Interesse.\n\nMit freundlichen Grüßen\nAlex Berger"}]}"#
        #expect(InboxPrompt.finish(raw, conversation: c, tone: tone, myName: "Alex Berger").map(\.label) == ["b"])
    }

    @Test func chatStyleIsEnforced() {
        let caps = ToneProfile.build(from: ["Klar, mach ich.", "Bin dabei.", "Danke dir!", "Passt, bis später.", "Kein Problem.", "Gute Idee."])
        let c = Conversation(channel: .whatsapp, chatID: "1", name: "Lukas", isGroup: false, handle: "",
                             messages: [msg("can you send me the slides from yesterday?")])
        let raw = #"{"replies":[{"label":"a","text":"sure, sending them now 👍"}]}"#
        #expect(InboxPrompt.finish(raw, conversation: c, tone: caps, myName: "Alex").first?.text == "Sure, sending them now")
        let lower = ToneProfile.build(from: ["haha ja 😂", "bin dabei", "ok cool", "klar 👍", "wann genau?", "ja safe"])
        let c2 = Conversation(channel: .whatsapp, chatID: "2", name: "Mo", isGroup: false, handle: "", messages: [msg("kommst du?")])
        let raw2 = #"{"replies":[{"label":"a","text":"Klar, bin dabei 👍"},{"label":"b","text":"Mo, das klappt"}]}"#
        #expect(InboxPrompt.finish(raw2, conversation: c2, tone: lower, myName: "Alex").map(\.text) == ["klar, bin dabei 👍", "Mo, das klappt"])
        #expect(InboxPrompt.user(c2, tone: lower, myName: "Alex", agenda: "", availability: "", memory: "").contains("Kein Gruß und kein Name am Ende"))
    }

    @Test func emojiFansKeepTheirEmojis() {
        let fan = ToneProfile.build(from: ["yes!! 😍", "omg haha 😂", "see you there 😍", "love it ❤️", "ok", "on my way 😍"])
        #expect(fan.topEmojis.first == "😍")
        let c = Conversation(channel: .whatsapp, chatID: "3", name: "Zoe", isGroup: false, handle: "", messages: [msg("party on friday?")])
        let raw = #"{"replies":[{"label":"a","text":"yes, count me in"},{"label":"b","text":"haha only if there is cake"},{"label":"c","text":"sorry, can't make it"}]}"#
        let out = InboxPrompt.finish(raw, conversation: c, tone: fan, myName: "Alex").map(\.text)
        #expect(out[0] == "yes, count me in 😍")
        #expect(out[1] == "haha only if there is cake 😂")
        #expect(out[2] == "sorry, can't make it")
        // Mails and people without emojis stay as they are
        let mail = Conversation(channel: .mail, chatID: "4", name: "Zoe", isGroup: false, handle: "", messages: [msg("party on friday?")])
        #expect(!InboxPrompt.finish(raw, conversation: mail, tone: fan, myName: "Alex").contains { ToneSignals.hasEmoji($0.text) })
    }
}

struct SadNewsTests {
    @Test func noLaughingAtBadNews() {
        #expect(InboxPrompt.isSad("bin raus aus dem halbmarathon, knie macht probleme 😕"))
        #expect(!InboxPrompt.isSad("kommst du samstag?"))
        #expect(InboxPrompt.calm("voll schade ey 😅") == "voll schade ey")
        #expect(InboxPrompt.calm("oh nein 🙈 gute besserung") == "oh nein gute besserung")
    }
}
