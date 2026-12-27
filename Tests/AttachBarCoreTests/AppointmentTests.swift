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
        let c = conv([(false, "Hast du Donnerstag Zeit für einen Kaffee?"), (true, "Ja, 14 Uhr im Café Prückel?"), (false, "Perfekt, bis dann!")])
        let raw = #"{"appointments":[{"title":"Kaffee mit Lena","date":"2026-12-17","start":"14:00","end":"","location":"Café Prückel","quote":"Perfekt, bis dann!"},{"title":"Alt","date":"2026-01-01","start":"10:00","end":"","location":"","quote":""}]}"#
        let list = AppointmentPrompt.parse(raw, conversation: c, now: now)
        #expect(list.count == 1)
        #expect(list[0].title == "Kaffee mit Lena")
        #expect(list[0].end.timeIntervalSince(list[0].start) == 3600)
    }

    @Test func duplicatesInCalendarAreSkipped() {
        let c = conv([(true, "Kaffee am 17.12. um 14 Uhr?"), (false, "Gerne!")])
        let raw = #"{"appointments":[{"title":"Kaffee mit Lena","date":"2026-12-17","start":"14:00","end":"15:00","location":"","quote":""}]}"#
        let a = AppointmentPrompt.parse(raw, conversation: c, now: now)[0]
        let same = MeetingInfo(id: "e", title: "Coffee", start: a.start.addingTimeInterval(600), end: a.end)
        #expect(AppointmentDetect.alreadyInCalendar(a, events: [same]))
        let other = MeetingInfo(id: "e2", title: "Zahnarzt", start: a.start.addingTimeInterval(-4 * 3600), end: a.start.addingTimeInterval(-3 * 3600))
        #expect(!AppointmentDetect.alreadyInCalendar(a, events: [other]))
    }
}

/// Vorschläge müssen im Chat belegt sein: Das kleine Modell hatte Beispiele aus seiner Anweisung abgeschrieben.
@Suite struct AppointmentEvidenceTests {
    /// Mi 16.12.2026, 11 Uhr
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 11))!

    func conv(_ msgs: [String], name: String = "Lena", group: Bool = false, channel: Channel = .whatsapp) -> Conversation {
        Conversation(channel: channel, chatID: "c", name: name, isGroup: group, handle: "", messages: msgs.enumerated().map { i, t in
            InboxMessage(id: "\(i)", sender: name, text: t, date: now.addingTimeInterval(Double(i - msgs.count) * 60), isFromMe: false) })
    }
    func check(_ c: Conversation, _ day: Int, _ h: Int, _ m: Int = 0, month: Int = 12, title: String = "Kaffee", location: String = "", quote: String = "") -> AppointmentSuggestion? {
        let s = Calendar.current.date(from: DateComponents(year: month == 12 ? 2026 : 2027, month: month, day: day, hour: h, minute: m))!
        return AppointmentEvidence.checked(.init(conversationID: c.id, channel: c.channel, who: c.name, title: title, start: s, end: s.addingTimeInterval(3600), location: location, quote: quote), in: c)
    }

    @Test func inventedOnesAreDropped() {
        let study = conv(["same", "The pause costs 1.5 million, see pp. 73-74 (2024).", "ja", "Kann einer alles in einem Chat machen"], name: "Seminar Ethik", group: true)
        #expect(check(study, 16, 15, title: "Interview mit Tom Weber", quote: "gerne am 4.1., 15 Uhr") == nil)
        #expect(check(study, 16, 13, title: "Interview mit Tom Weber", quote: "Same") == nil)
        let bikes = conv(["Morgen 11 30 an der Kirche?", "11", "So früh", "Ja ok", "Bin gegen 2e da"], name: "Radgruppe", group: true)
        #expect(check(bikes, 17, 15, title: "Interview mit Tom Weber", location: "Kirche") == nil)
        #expect(check(bikes, 17, 11, 30, location: "Kirche")?.location == "Kirche")
    }

    @Test func titleQuoteAndPlaceMustBeInTheChat() {
        let c = conv(["Morgen 11 30 an der Kirche?", "Ja passt"], name: "Radgruppe", group: true)
        let a = check(c, 17, 11, 30, title: "Interview mit Tom Weber", location: "Büro Berlin", quote: "gerne am 4.1., 15 Uhr")
        #expect(a?.title == "Termin (Radgruppe)")
        #expect(a?.quote == "Morgen 11 30 an der Kirche?")
        #expect(a?.location == "")
        #expect(check(c, 17, 11, 30, title: "Radtour", quote: "Ja, passt")?.quote == "Ja, passt")
        let d = conv(["Lunch mit Tom am Freitag um 12?", "gern"])
        #expect(check(d, 18, 12, title: "Lunch mit Tom")?.title == "Lunch mit Tom")
    }

    @Test func realOnesStay() {
        #expect(check(conv(["Donnerstag?", "Ja, 14 Uhr", "Perfekt"]), 17, 14) != nil)
        #expect(check(conv(["gerne am 4.1., 15 Uhr, 11 Uhr kann ich nicht"], channel: .mail), 4, 15, month: 1) != nil)
        #expect(check(conv(["passt es am Montag, den 4. Januar, um 11:00 Uhr oder um 15:00 Uhr?", "15 Uhr passt"]), 4, 15, month: 1) != nil)
        #expect(check(conv(["See you tomorrow at 3 pm", "great"]), 17, 15) != nil)
        #expect(check(conv(["Fr halb 4 bei mir?", "ja"]), 18, 15, 30) != nil)
        #expect(check(conv(["morgen um acht?", "klar"]), 17, 20) != nil)
        #expect(check(conv(["Heute noch telefonieren?", "ja, 16?", "ok"]), 16, 16) != nil)
        #expect(check(conv(["Kommst du 18 Uhr?", "ja"]), 16, 18) != nil)
        #expect(check(conv(["Dienstag 14-15 Uhr", "ok"]), 22, 14) != nil)
        #expect(check(conv(["Thu Jan 7, 2027 10:30am - 11am, meet.google.com/abc-defg-hij"], channel: .mail), 7, 10, 30, month: 1) != nil)
        #expect(check(conv(["Invitation: Sync, January 7, 9am EST, zoom.us/j/123"], channel: .mail), 7, 15, month: 1) != nil)
    }

    /// Das kleine Modell rechnet Tage oft falsch: Steht im Text genau einer, gilt der.
    @Test func wrongDayIsCorrected() {
        func day(_ a: AppointmentSuggestion?) -> [Int?]? { a.map { let c = Calendar.current.dateComponents([.day, .month, .year, .hour], from: $0.start); return [c.day, c.month, c.year, c.hour] } }
        #expect(day(check(conv(["Donnerstag?", "Ja, 14 Uhr", "Perfekt"]), 18, 14)) == [17, 12, 2026, 14])
        #expect(day(check(conv(["Guten Morgen! 15 Uhr heute?", "ja"]), 17, 15)) == [16, 12, 2026, 15])
        #expect(day(check(conv(["Morgen 11 Uhr an der Kirche?", "Ja passt"]), 16, 11)) == [17, 12, 2026, 11])
        #expect(day(check(conv(["Übermorgen 11 Uhr?", "Ja passt"]), 16, 11)) == [18, 12, 2026, 11])
        #expect(check(conv(["Montag oder Dienstag, 14 Uhr?", "ja"]), 18, 14) == nil)
        // Falsches Jahr vom Modell, Zukunft wird erst danach geprüft
        let c = conv(["Montag, den 4. Januar, um 11 oder um 15 Uhr?", "gerne am 4.1., 15 Uhr, 11 Uhr kann ich nicht"], channel: .mail)
        let raw = #"{"appointments":[{"title":"Interview","date":"2026-01-04","start":"15:00","end":"","location":"","quote":"gerne am 4.1., 15 Uhr"}]}"#
        #expect(day(AppointmentPrompt.parse(raw, conversation: c, now: now).first) == [4, 1, 2027, 15])
    }

    @Test func smallPromptsHaveNoNamesToCopy() {
        for p in SmallPrompt.compact.values { #expect(!["Petra", "Keller", "Lena", "Jonas", "4.1."].contains { p.contains($0) }) }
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
