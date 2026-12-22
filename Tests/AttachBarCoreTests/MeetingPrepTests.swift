import Foundation
import Testing
@testable import AttachBarCore

@Suite struct MeetingPrepTests {
    let me: Set<String> = ["alex@nordwerk.example"]
    func m(_ title: String, attendees: [MeetingInfo.Person] = [], calendar: String = "", hours: Double = 1, allDay: Bool = false) -> MeetingInfo {
        let s = Date(timeIntervalSince1970: 1_800_000_000)
        return MeetingInfo(id: title, title: title, start: s, end: s.addingTimeInterval(hours * 3600), calendar: calendar,
                           attendees: attendees, allDay: allDay)
    }

    @Test func picksRealMeetingsOnly() {
        let nina = MeetingInfo.Person(name: "Nina Sommer", email: "nina@brightlabs.example")
        #expect(MeetingPrep.worthPreparing(m("brightlabs interview", attendees: [nina]), ownEmails: me))
        #expect(MeetingPrep.worthPreparing(m("Roadmap Sync"), ownEmails: me))
        #expect(!MeetingPrep.worthPreparing(m("VO Entwicklungspsychologie", calendar: "Uni"), ownEmails: me))
        #expect(!MeetingPrep.worthPreparing(m("Mittagessen"), ownEmails: me))
        #expect(!MeetingPrep.worthPreparing(m("Fokuszeit"), ownEmails: me))
        #expect(!MeetingPrep.worthPreparing(m("Feiertag", allDay: true), ownEmails: me))
        #expect(!MeetingPrep.worthPreparing(m("Lesen"), ownEmails: me))
    }

    @Test func termsComeFromTitleCompaniesAndNames() {
        let meeting = m("Bachelorarbeit Interview", attendees: [
            .init(name: "Nina Sommer", email: "nina@brightlabs.example"),
            .init(name: "Alex Berger", email: "alex@nordwerk.example"),
            .init(name: "Lisa", email: "lisa@gmail.com")])
        let t = MeetingPrep.terms(meeting, ownEmails: me)
        #expect(t.contains("bachelorarbeit"))
        #expect(t.contains("brightlabs"))
        #expect(t.contains("sommer"))
        #expect(!t.contains("interview"))
        #expect(!t.contains("nordwerk"))
        #expect(!t.contains("gmail"))
    }

    @Test func findsMailsWithAttendeesAndTopic() {
        let meeting = m("brightlabs interview", attendees: [.init(name: "Nina Sommer", email: "nina@brightlabs.example")])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let convs = [
            Conversation(channel: .mail, chatID: "1", name: "Nina Sommer", isGroup: false, handle: "nina@brightlabs.example",
                         messages: [InboxMessage(id: "a", sender: "Nina", text: "Works for me, see you on Tuesday.",
                                                 date: now.addingTimeInterval(-86400), isFromMe: false)], subject: "brightlabs interview"),
            Conversation(channel: .mail, chatID: "2", name: "Shop", isGroup: false, handle: "news@shop.com",
                         messages: [InboxMessage(id: "b", sender: "Shop", text: "Sale!", date: now, isFromMe: false)], subject: "Sale"),
        ]
        let hits = MeetingPrep.related(convs, meeting: meeting, terms: MeetingPrep.terms(meeting, ownEmails: me), ownEmails: me, now: now)
        #expect(hits.count == 1)
        #expect(hits.first?.title.contains("brightlabs") == true)
    }

    @Test func parsesTheBriefWithSources() {
        let snips = [AssistantSnippet(id: "c1", kind: .mail, title: "Mail brightlabs interview (von Nina)", text: "")]
        let raw = #"{"summary":"Interview für die Bachelorarbeit — mit Nina.","status":[{"text":"Termin bestätigt","source":"c1"}],"open":[],"topics":[{"text":"Aufnahme klären","source":""}],"questions":["Wie entsteht ein Spin-out bei euch?"]}"#
        let b = MeetingPrompt.parse(raw, snippets: snips)
        #expect(b?.summary == "Interview für die Bachelorarbeit, mit Nina.")
        #expect(b?.status.first?.source == "Mail brightlabs interview (von Nina)")
        #expect(b?.sources == ["Mail brightlabs interview (von Nina)"])
        #expect(b?.questions.count == 1)
    }
}

@Suite struct MeetingChatTests {
    @Test func readsCommandsFromThePhone() {
        #expect(MeetingChat.command("2") == .prepare([2]))
        #expect(MeetingChat.command("1 3") == .prepare([1, 3]))
        #expect(MeetingChat.command("1, 3 bitte") == .prepare([1, 3]))
        #expect(MeetingChat.command("Morgen") == .list(day: 1))
        #expect(MeetingChat.command("heute") == .list(day: 0))
        #expect(MeetingChat.command("vorbereiten Roadmap") == .prepareTitle("roadmap"))
        #expect(MeetingChat.command("attachbar") == .pair)
        #expect(MeetingChat.command("Einkaufen: Milch, 2 Eier") == .ask("Einkaufen: Milch, 2 Eier"))
        #expect(MeetingChat.command("🤖 Morgen: 1) 10:00 Sync") == nil)
        #expect(MeetingChat.command("Notiz an mich: Deck schicken") == .ask("Notiz an mich: Deck schicken"))
    }

    @Test func listsMeetingsWithNumbers() {
        let s = Date(timeIntervalSince1970: 1_800_000_000)
        let list = MeetingChat.list([MeetingInfo(id: "a", title: "Roadmap Sync", start: s, end: s.addingTimeInterval(3600)),
                                     MeetingInfo(id: "b", title: "brightlabs interview", start: s.addingTimeInterval(7200), end: s.addingTimeInterval(9000),
                                                 attendees: [.init(name: "Nina Sommer", email: "n@brightlabs.example")])],
                                    heading: "Morgen", prepared: ["a"])
        #expect(list.hasPrefix(MeetingChat.botPrefix))
        #expect(list.contains("1) "))
        #expect(list.contains("Roadmap Sync ✓"))
        #expect(list.contains("2) ") && list.contains("(mit Nina)"))
    }
}

@Suite struct MeetingMemoryTests {
    @Test func keepsOnlyMemoryAboutTheMeeting() {
        let mem = "- Nina Sommer schrieb einen Blogartikel bei brightlabs\n- Treffen mit Anna Weber am 16.12. um 11:00\n- Deck für Projekt B verschickt"
        let kept = MeetingPrompt.relevantMemory(mem, terms: ["brightlabs", "sommer"])
        #expect(kept.contains("Nina"))
        #expect(!kept.contains("Anna Weber"))
        #expect(!kept.contains("Projekt B"))
    }
}

@Suite struct MeetingPlaceTests {
    @Test func invitationToTheOfficeMeansInPerson() {
        let s = Date()
        let m = MeetingInfo(id: "x", title: "brightlabs interview", start: s, end: s.addingTimeInterval(3600),
                            location: "Microsoft Teams Meeting",
                            notes: "Hi Alex, please feel free to come by our office at this time for the interview for your thesis. Let me know in case it doesn't work.")
        #expect(MeetingPrep.inPerson(m))
        #expect(MeetingPrompt.user(m, snippets: [], previous: [], memory: "").contains("VOR ORT"))
        let online = MeetingInfo(id: "y", title: "Call", start: s, end: s.addingTimeInterval(1800), location: "Microsoft Teams Meeting")
        #expect(!MeetingPrep.inPerson(online))
    }
}

@Suite struct PrivateMeetingTests {
    @Test func meetLinkAndPairTitlesCountInTheUniCalendar() {
        let s = Date()
        let meet = MeetingInfo(id: "m", title: "Alex // Julia - Projekt Nordlicht", start: s, end: s.addingTimeInterval(1800),
                               location: "https://meet.google.com/abc-defg-hij", calendar: "Uni")
        #expect(MeetingPrep.worthPreparing(meet))
        let lunch = MeetingInfo(id: "l", title: "Lunch mit Lena", start: s, end: s.addingTimeInterval(3600), calendar: "Uni")
        #expect(MeetingPrep.worthPreparing(lunch))
        let lecture = MeetingInfo(id: "v", title: "Vorlesung Corporate Finance", start: s, end: s.addingTimeInterval(5400), calendar: "Uni")
        #expect(!MeetingPrep.worthPreparing(lecture))
        let course = MeetingInfo(id: "c", title: "E1: Business Ethics and Society", start: s, end: s.addingTimeInterval(5400), calendar: "Uni")
        #expect(!MeetingPrep.worthPreparing(course))
    }

    @Test func meetingWithAFriendInTheUniCalendarCounts() {
        let s = Date()
        let m = MeetingInfo(id: "l", title: "Treffen mit Jonas", start: s, end: s.addingTimeInterval(3600), calendar: "Uni")
        #expect(MeetingPrep.worthPreparing(m))
    }
}
