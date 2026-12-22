import Foundation
import Testing
@testable import AttachBarCore

@Suite struct QuestionCheckTests {
    @Test func realInformationQuestionsAreChecked() {
        for q in ["Kannst du mir den Link zum Pitchdeck schicken?",
                  "Hey Lisa, hast du die Präsentation von gestern?",
                  "wann ist die Abgabe für den Bericht?",
                  "Weißt du die Adresse vom Büro in Hamburg?",
                  "Can you send me the link to the recording?",
                  "What's the room for the board meeting?",
                  "Super danke! Wie hoch war das Budget nochmal?"] {
            #expect(QuestionCheck.question(in: q) != nil, "\(q)")
        }
    }

    @Test func smallTalkAndPlansAreNot() {
        for q in ["Wie gehts dir?", "Kommst du morgen mit ins Büro?", "hast du heute zeit für einen call?",
                  "Wie war dein Wochenende?", "Lust auf Mittagessen?", "how are you doing today?",
                  "Kannst du mir helfen?", "welche meinst du?", "Hast du den Link geschickt",
                  "Wollen wir den Termin verschieben?"] {
            #expect(QuestionCheck.question(in: q) == nil, "\(q)")
        }
    }

    @Test func onlyTheLastSentenceCounts() {
        #expect(QuestionCheck.question(in: "Danke für gestern. Kannst du mir die Rechnung schicken?") == "Kannst du mir die Rechnung schicken?")
    }

    @Test func parsesOnlyAnswerableResults() {
        let yes = #"{"answerable":true,"answer":"https://docsend.com/view/abc","source":"m1","note":"In der Mail von Anna vom 3.12."}"#
        let no = #"{"answerable":false,"answer":"","source":"","note":""}"#
        #expect(QuestionPrompt.parse(yes)?.answer == "https://docsend.com/view/abc")
        #expect(QuestionPrompt.parse(no) == nil)
        #expect(QuestionPrompt.link(in: "hier: https://docsend.com/view/abc danke")?.host == "docsend.com")
        #expect(QuestionPrompt.isGrounded("https://docsend.com/view/abc", evidence: "Deck: https://docsend.com/view/abc"))
        #expect(!QuestionPrompt.isGrounded("https://docsend.com/view/xyz", evidence: "Deck: https://docsend.com/view/abc"))
        #expect(QuestionPrompt.isGrounded("Am 12. Januar", evidence: ""))
    }
}

@Suite struct QuestionSearchTests {
    func conv(_ name: String, _ channel: Channel, _ texts: [(String, Bool)], subject: String = "") -> Conversation {
        Conversation(channel: channel, chatID: name, name: name, isGroup: false, handle: "",
                     messages: texts.enumerated().map { i, t in
                         InboxMessage(id: "\(name)\(i)", sender: t.1 ? "" : name, text: t.0,
                                      date: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 60), isFromMe: t.1)
                     }, subject: subject)
    }

    @Test func findsTheLinkInAnotherChatOrMail() {
        let rules = RulesConfig.defaults
        let t = QuestionSearch.terms("Kannst du mir den Link zum Pitchdeck schicken?", rules: rules)
        #expect(t.wantsLink)
        #expect(t.specific.contains("pitchdeck"))
        #expect(!t.specific.contains("link"))
        let convs = [
            conv("Team", .whatsapp, [("Hier das Pitchdeck: https://docsend.com/view/abc", false), ("Danke!", true)]),
            conv("Anna", .mail, [("Das Pitchdeck schicke ich dir morgen.", false)], subject: "Pitchdeck"),
            conv("Lisa", .whatsapp, [("Lust auf Kaffee?", false)]),
        ]
        let hits = QuestionSearch.messages(convs, terms: t.specific, wantsLink: t.wantsLink)
        #expect(hits.first?.text.contains("docsend.com") == true)
        #expect(hits.count == 2)
        #expect(!hits.contains { $0.title.contains("Lisa") })
    }

    @Test func findsRememberedLinksByTitleOrAddress() {
        let links = [LinkSuggest.Candidate(url: "https://nordwerk.sharepoint.com/Projekt/Deck.pptx", title: ""),
                     LinkSuggest.Candidate(url: "https://luma.com/abc", title: "Autumn Dinner")]
        #expect(QuestionSearch.links(links, terms: ["deck"]).first?.text.contains("sharepoint") == true)
        #expect(QuestionSearch.links(links, terms: ["dinner"]).first?.text == "https://luma.com/abc")
        #expect(QuestionSearch.links(links, terms: ["rechnung"]).isEmpty)
    }
}


@Suite struct EchoTests {
    @Test func dropsARepeatedSentence() {
        let text = "Hey Lena, wollen wir morgen nach der Vorlesung "
        #expect(CompletionPrompt.clean("hey lena wollen wir morgen nach der vorlesung noch einen Kaffee trinken?", after: text)
                == "noch einen Kaffee trinken?")
        #expect(CompletionPrompt.clean("hey lena wollen wir morgen nach der vorlesung", after: text) == nil)
        #expect(CompletionPrompt.clean("noch was essen?", after: text) == "noch was essen?")
        #expect(CompletionPrompt.clean("morgen nach der Vorlesung?", after: text) == nil)
        #expect(CompletionPrompt.clean("der Vorlesung Kaffee trinken?", after: text) == "Kaffee trinken?")
    }
}

@Suite struct QuestionCalendarTests {
    @Test func questionWithoutQuestionMark() {
        #expect(QuestionCheck.question(in: "Wann haben wir denn unsere nächstes Roadmap meeting") != nil)
        #expect(QuestionCheck.question(in: "Wann ist das nächste Roadmap Meeting?") == "Wann ist das nächste Roadmap Meeting?")
        #expect(QuestionCheck.question(in: "Ich schick dir das Deck morgen") == nil)
        #expect(QuestionCheck.question(in: "wollen wir morgen essen gehen") == nil)
    }

    @Test func findsTheNextMatchingEvent() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        func m(_ title: String, _ dayOffset: Double) -> MeetingInfo {
            let s = now.addingTimeInterval(dayOffset * 86400)
            return MeetingInfo(id: title + "\(dayOffset)", title: title, start: s, end: s.addingTimeInterval(4500))
        }
        let list = [m("Roadmap Sync (Mo/We)", -2), m("Roadmap Sync (Mo/We)", 1), m("Roadmap Sync (Mo/We)", 6), m("Lunch", 1)]
        let (terms, _) = QuestionSearch.terms("Wann haben wir denn unsere nächstes Roadmap meeting", rules: .defaults)
        let hits = QuestionSearch.events(list, terms: terms, now: now)
        #expect(hits.count == 3)
        #expect(hits.first?.date == now.addingTimeInterval(86400))
        #expect(!hits.contains { $0.title == "Lunch" })
        #expect(QuestionSearch.asksWhen("Wann haben wir denn unsere nächstes Roadmap meeting"))
    }
}
