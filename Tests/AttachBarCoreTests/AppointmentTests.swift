import Foundation
import Testing
@testable import AttachBarCore

@Suite struct AppointmentDetectTests {
    let now = Date(timeIntervalSince1970: 1_797_400_000)   // Mitte Dezember 2026

    func conv(_ msgs: [(Bool, String)], channel: Channel = .whatsapp) -> Conversation {
        Conversation(channel: channel, chatID: "c1", name: "Lena", isGroup: false, handle: "",
                     messages: msgs.enumerated().map { i, m in
                         InboxMessage(id: "\(i)", sender: m.0 ? "" : "Lena", text: m.1,
                                      date: now.addingTimeInterval(Double(i - msgs.count) * 600), isFromMe: m.0)
                     })
    }

    @Test func agreedTimeIsACandidate() {
        let c = conv([(false, "Hast du Donnerstag Zeit für einen Kaffee?"), (true, "Ja, 14 Uhr im Café Prückel?"), (false, "Perfekt, bis dann!")])
        #expect(AppointmentDetect.candidates([c], now: now).count == 1)
    }

    @Test func meetInviteIsACandidateWithoutAnswer() {
        let c = conv([(false, "Julia hat dich zu einem Termin eingeladen. Donnerstag, 17. Dezember 10:00 bis 10:30. Mit Google Meet teilnehmen: meet.google.com/abc-defg-hij")])
        #expect(AppointmentDetect.candidates([c], now: now).count == 1)
        let own = conv([(true, "Hier der Link für morgen 10 Uhr: meet.google.com/abc-defg-hij")])
        #expect(AppointmentDetect.candidates([own], now: now).isEmpty)
    }

    @Test func duplicateInvitesCountOnce() {
        let s = now.addingTimeInterval(86400)
        let a = AppointmentSuggestion(conversationID: "m1", channel: .mail, who: "Julia", title: "Alex // Julia", start: s,
                                      end: s.addingTimeInterval(1800), location: "https://meet.google.com/x", quote: "")
        let b = AppointmentSuggestion(conversationID: "m2", channel: .mail, who: "Julia", title: "Bachelorarbeit Call", start: s,
                                      end: s.addingTimeInterval(3600), location: "https://meet.google.com/x", quote: "")
        let other = AppointmentSuggestion(conversationID: "m3", channel: .mail, who: "Ben", title: "Pitch", start: s,
                                          end: s.addingTimeInterval(3600), location: "Büro", quote: "")
        #expect(AppointmentDetect.same(a, b))
        #expect(!AppointmentDetect.same(a, other))
    }

    @Test func proposalWithoutAnswerIsNot() {
        let c = conv([(false, "Hi!"), (true, "Wollen wir Donnerstag um 14 Uhr telefonieren?")])
        #expect(AppointmentDetect.candidates([c], now: now).isEmpty)
        let noTime = conv([(false, "Lass uns bald mal Kaffee trinken"), (true, "Gerne!")])
        #expect(AppointmentDetect.candidates([noTime], now: now).isEmpty)
    }

    @Test func parsesAndSkipsPastOnes() {
        let c = conv([(false, "x")])
        let raw = #"{"appointments":[{"title":"Kaffee mit Lena","date":"2026-12-17","start":"14:00","end":"","location":"Café Prückel","quote":"Perfekt, bis dann!"},{"title":"Alt","date":"2026-01-01","start":"10:00","end":"","location":"","quote":""}]}"#
        let list = AppointmentPrompt.parse(raw, conversation: c, now: now)
        #expect(list.count == 1)
        #expect(list[0].title == "Kaffee mit Lena")
        #expect(list[0].end.timeIntervalSince(list[0].start) == 3600)
    }

    @Test func duplicatesInCalendarAreSkipped() {
        let c = conv([(false, "x")])
        let raw = #"{"appointments":[{"title":"Kaffee mit Lena","date":"2026-12-17","start":"14:00","end":"15:00","location":"","quote":""}]}"#
        let a = AppointmentPrompt.parse(raw, conversation: c, now: now)[0]
        let same = MeetingInfo(id: "e", title: "Coffee", start: a.start.addingTimeInterval(600), end: a.end)
        #expect(AppointmentDetect.alreadyInCalendar(a, events: [same]))
        let other = MeetingInfo(id: "e2", title: "Zahnarzt", start: a.start.addingTimeInterval(-4 * 3600), end: a.start.addingTimeInterval(-3 * 3600))
        #expect(!AppointmentDetect.alreadyInCalendar(a, events: [other]))
    }
}

@Suite struct AssistantChatCommandTests {
    @Test func questionsAndCommands() {
        #expect(MeetingChat.command("Wann ist das nächste Roadmap Sync?") == .ask("Wann ist das nächste Roadmap Sync?"))
        #expect(MeetingChat.command("hat ben mir das deck geschickt") == .ask("hat ben mir das deck geschickt"))
        #expect(MeetingChat.command("übersetze: thank you for the intro") != nil)
        #expect(MeetingChat.command("offen") == .unanswered)
        #expect(MeetingChat.command("termine") == .appointments)
        #expect(MeetingChat.command("ja") == .confirm([]))
        #expect(MeetingChat.command("ja 1 2") == .confirm([1, 2]))
        #expect(MeetingChat.command("nein 2") == .reject([2]))
        #expect(MeetingChat.command("antworte Lena") == .drafts("lena"))
        #expect(MeetingChat.command("2") == .prepare([2]))
        // Alles andere geht an die Assistentin (Notizen werden To-dos)
        #expect(MeetingChat.command("Milch kaufen") == .ask("Milch kaufen"))
        #expect(MeetingChat.command("erledigt 2") == .done([2]))
        #expect(MeetingChat.command("todo") == .todos)
        #expect(MeetingChat.command("rückgängig") == .undo)
        #expect(MeetingChat.command("👍") == nil)
    }
}


@Suite struct AssistantChatTests {
    @Test func parsesCalendarAndTodoActions() {
        let raw = #"{"reply":"","actions":[{"type":"add_event","title":"Treffen mit Jonas","date":"2026-12-17","start":"12:00","end":"","location":""},{"type":"add_todo","items":["Milch kaufen"," "]}]}"#
        let plan = AssistantChat.parse(raw)
        #expect(plan?.actions.count == 2)
        if case .addEvent(let title, let start, let end, _) = plan?.actions.first {
            #expect(title == "Treffen mit Jonas")
            #expect(end.timeIntervalSince(start) == 3600)
            #expect(Calendar.current.component(.hour, from: start) == 12)
        } else { Issue.record("no event") }
        #expect(plan?.actions.last == .addTodo(["Milch kaufen"]))
    }

    @Test func todoListShowsOnlyOpenItems() {
        var a = TodoItem(text: "Milch kaufen"); a.done = Date()
        let list = AssistantChat.todoList([a, TodoItem(text: "Deck an Ben")])
        #expect(list.contains("1. Deck an Ben"))
        #expect(!list.contains("Milch"))
    }
}
