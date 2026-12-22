import Foundation
import Testing
@testable import AttachBarCore

struct AgendaTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()

    func at(_ h: Int, _ m: Int = 0, day: Int = 18) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    @Test func agendaShowsTimesStateAndDayEndPerCalendar() {
        let events = [
            AgendaEvent(title: "Vorlesung Mikroökonomie", start: at(10), end: at(11, 30), calendar: "Uni", location: "H1"),
            AgendaEvent(title: "Seminar Innovation", start: at(14), end: at(16, 15), calendar: "Uni"),
            AgendaEvent(title: "Call", start: at(17), end: at(17, 30), calendar: "Arbeit"),
            AgendaEvent(title: "Sport", start: at(9, day: 19), end: at(10, day: 19)),
        ]
        var c = cal
        c.locale = Locale(identifier: "de_DE")
        let text = Agenda.text(events, now: at(9, 50), calendar: c)
        #expect(text.contains("10:00–11:30 Vorlesung Mikroökonomie · Kalender: Uni · Ort: H1 [beginnt in 10 Min.]"))
        #expect(text.contains("Heute je Kalender: Arbeit 17:00 bis 17:30; Uni 10:00 bis 16:15"))
        #expect(text.contains("Nächster Termin: Vorlesung Mikroökonomie um 10:00"))
        #expect(text.contains("Letzter Termin heute endet um 17:30"))
        #expect(text.contains("Morgen"))
        #expect(text.contains("09:00–10:00 Sport"))
    }

    @Test func runningEventIsMarked() {
        let events = [AgendaEvent(title: "Vorlesung", start: at(10), end: at(11, 30))]
        let text = Agenda.text(events, now: at(10, 30), calendar: cal)
        #expect(text.contains("[läuft gerade, noch 1 Std.]"))
    }

    @Test func promptCarriesAgenda() {
        let p = CompletionPrompt.user(text: "Ich habe Uni bis", app: "WhatsApp", window: "", agenda: "Heute: X", context: [])
        #expect(p.contains("Kalender:\nHeute: X"))
        #expect(p.hasSuffix("<<<Ich habe Uni bis>>>"))
    }
}

struct ScheduleGateTests {
    @Test func calendarOnlyForOwnSchedule() {
        for t in ["Ich habe Uni bis", "ich habe vorlesung bis", "Ich habe gleich", "Ich bin gerade", "Morgen früh habe ich",
                  "Kann ich dich nach der Uni anrufen? So ab", "Wann hast du heute Zeit? Ich kann ab",
                  "Das Meeting ist um", "Bin um 3"] {
            #expect(AssistantText.isAboutSchedule(t), "\(t)")
        }
        for t in ["mein claude limit ist noch", "der zweite weltkrieg ging bis", "Kannst du mir die Unterlagen",
                  "Hey, wie", "Ich finde das Buch richtig", "Danke für die Info. Das klingt"] {
            #expect(!AssistantText.isAboutSchedule(t), "\(t)")
        }
    }

    @Test func sentenceSplitKeepsTimes() {
        #expect(AssistantText.currentSentence("Ok. Ich bin um 17.30 da und") == " Ich bin um 17.30 da und")
        #expect(AssistantText.sentences("A. B! C", count: 2) == [" B!", " C"])
    }
}

struct GroundingTests {
    @Test func inventedPersonalNumbersAreDropped() {
        let agenda = "- 14:30–17:30 E3 · Kalender: Uni"
        #expect(!CompletionPrompt.isGrounded(" 50 Nachrichten pro 24 Stunden.", text: "mein claude limit ist aktuell bei", agenda: ""))
        #expect(!CompletionPrompt.isGrounded(" 0%.", text: "mein claude limit ist aktuell bei", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" 17:30 Uhr.", text: "ich habe vorlesung bis", agenda: agenda))
        #expect(!CompletionPrompt.isGrounded(" 15 Uhr.", text: "ich habe vorlesung bis", agenda: agenda))
        #expect(CompletionPrompt.isGrounded(" 1945.", text: "der zweite weltkrieg ging bis", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" geht es dir?", text: "Hey, wie", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" 9 Uhr.", text: "Morgen habe ich um", agenda: "- 09:00–13:00 E2"))
    }
}

struct DanglingTests {
    @Test func unfinishedEndingsAreCut() {
        #expect(CompletionPrompt.trimDangling("ter, ich bin um ") == "ter")
        #expect(CompletionPrompt.trimDangling(" geht es dir?") == " geht es dir?")
        #expect(CompletionPrompt.trimDangling(" morgen mit dem") == " morgen")
        #expect(CompletionPrompt.trimDangling(" 17:30 Uhr.") == " 17:30 Uhr.")
        #expect(CompletionPrompt.clean("ter, ich bin um ", after: "Ich komme etwas spä") == "ter")
    }

    @Test func promptCarriesScreen() {
        let p = CompletionPrompt.user(text: "Ich bin", app: "WhatsApp", window: "Lisa", screen: "Lisa: Wann bist du fertig?", context: [])
        #expect(p.contains("<<<Lisa: Wann bist du fertig?>>>"))
    }
}

struct EnglishTimeTests {
    @Test func englishTextGetsTwelveHourTimes() {
        #expect(CompletionPrompt.localizeTimes(" 13:00", text: "I'm in class until") == " 1 pm")
        #expect(CompletionPrompt.localizeTimes(" 14:30 Uhr", text: "We can talk after my lecture at") == " 2:30 pm")
        #expect(CompletionPrompt.localizeTimes(" 13:00", text: "Ich habe Uni bis") == " 13:00")
    }

    @Test func reschedulingSkipsCalendar() {
        #expect(!AssistantText.isAboutSchedule("Können wir den Call auf"))
        #expect(!AssistantText.isAboutSchedule("Danke dir, bis"))
        #expect(AssistantText.isAboutSchedule("Der Call ist um"))
    }
}

struct SalvageTests {
    @Test func inventedTailIsCutKeepsWordEnding() {
        let agenda = "- 09:00–13:00 E2 · Kalender: Uni"
        #expect(CompletionPrompt.grounded("ung, bis 11:30", text: "Ich bin in der Vorles", agenda: agenda) == "ung")
        #expect(CompletionPrompt.grounded(" 13:00", text: "ich habe uni bis", agenda: agenda) == " 13:00")
        #expect(CompletionPrompt.grounded(" 50 Nachrichten", text: "mein limit ist bei", agenda: "") == nil)
    }
}

struct RequestGateTests {
    @Test func requestsToOthersSkipCalendar() {
        #expect(!AssistantText.isAboutSchedule("Kannst du mir das Deck bis"))
        #expect(!AssistantText.isAboutSchedule("Könnten Sie mir das bis"))
        #expect(AssistantText.isAboutSchedule("Kann ich dich nach der Uni anrufen? So ab"))
        #expect(AssistantText.isAboutSchedule("Ich habe Uni bis"))
    }
}

struct RecentActivityTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func sameWindowIsUpdatedAndOldEntriesExpire() {
        var m = RecentActivity(maxAge: 600)
        m.add(.init(kind: .seen, app: "Chrome", title: "Usage", text: "42% used", at: t0))
        m.add(.init(kind: .seen, app: "Chrome", title: "Usage", text: "63% used", at: t0.addingTimeInterval(60)))
        #expect(m.entries.count == 1 && m.entries[0].text == "63% used")
        m.add(.init(kind: .wrote, app: "Mail", title: "Re: X", text: "bis Mittwoch", at: t0.addingTimeInterval(700)))
        #expect(m.entries.count == 1 && m.entries[0].kind == .wrote)
    }

    @Test func relevantEntryComesWithExcerptCurrentWindowIsSkipped() {
        var m = RecentActivity()
        m.add(.init(kind: .seen, app: "Safari", title: "Hotel Lindenhof", text: "Check-in 4. Dez\nCheck-out 6. Dez", at: t0))
        m.add(.init(kind: .seen, app: "Chrome", title: "Claude Usage", text: "Plan usage limits\nWeekly limits\n63% used", at: t0.addingTimeInterval(60)))
        m.add(.init(kind: .seen, app: "WhatsApp", title: "Clara", text: "Hallo", at: t0.addingTimeInterval(90)))
        let out = m.promptText(for: "mein claude limit ist", app: "WhatsApp", window: "Clara", now: t0.addingTimeInterval(120))
        #expect(out.contains("63% used"))
        #expect(out.contains("vor 1 Min. · Chrome · Claude Usage"))
        #expect(!out.contains("Hallo"))
        #expect(out.firstRange(of: "Hotel")!.lowerBound < out.firstRange(of: "Claude Usage")!.lowerBound)  // chronologisch
    }

    @Test func clearForgetsEverything() {
        var m = RecentActivity()
        m.add(.init(kind: .wrote, app: "Mail", title: "", text: "Hallo Jonas", at: t0))
        m.clear()
        #expect(m.promptText(for: "x", app: "", window: "", now: t0).isEmpty)
    }
}

struct NumberGroundingTests {
    @Test func timesAreNotSplitIntoLooseNumbers() {
        let screen = "Message from Clara, wie viel?, 14:50\nYour message, ok, 13:54"
        #expect(!CompletionPrompt.isGrounded(" 50 von 54", text: "mein claude limit ist bei", agenda: "", extra: screen))
        #expect(CompletionPrompt.isGrounded(" 14 Uhr", text: "ich bin ab", agenda: "", extra: "14:00 Call"))
        #expect(CompletionPrompt.isGrounded(" 2 pm", text: "I'm free from", agenda: "- 13:00–14:00 Call"))
        #expect(CompletionPrompt.isGrounded(" 14:30", text: "ich bin ab", agenda: "", extra: "um 14.30 Uhr"))
        #expect(CompletionPrompt.isGrounded(" 4. bis 6. Dezember", text: "ich bin in köln vom", agenda: "", extra: "Check-in 4. Dez, Check-out 6. Dez"))
    }

    @Test func linksMatchByDomain() {
        var m = RecentActivity()
        let t = Date()
        m.add(.init(kind: .seen, app: "Safari", title: "AI Founders Side Event", text: "Paris", at: t, url: "https://luma.com/k3x9"))
        let out = m.promptText(for: "so sah unser Luma letztes Mal aus", app: "Claude", window: "Claude", now: t)
        #expect(out.contains("URL: https://luma.com/k3x9"))
        #expect(out.contains(": Paris"))   // passend, also mit Inhalt
    }
}

struct AvailabilityTests {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        c.locale = Locale(identifier: "de_DE")
        return c
    }()
    func at(_ d: Int, _ m: Int, _ h: Int, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))!
    }

    @Test func weekOfBecomesMondayToFriday() {
        let days = DateMentions.days(in: "we could arrange a coffee chat in the week of December 14th.", now: at(20, 11, 11), calendar: cal)
        #expect(days.count == 5)
        #expect(days.first == cal.startOfDay(for: at(14, 12, 0)))
        #expect(days.last == cal.startOfDay(for: at(18, 12, 0)))
    }

    @Test func germanDatesAndWeekdays() {
        let days = DateMentions.days(in: "Hättest du am 3. Dezember oder am 4.12. Zeit?", now: at(20, 11, 11), calendar: cal)
        #expect(days.contains(cal.startOfDay(for: at(3, 12, 0))))
        #expect(days.contains(cal.startOfDay(for: at(4, 12, 0))))
    }

    @Test func freeSlotsAroundEvents() {
        let events = [AgendaEvent(title: "E5", start: at(14, 12, 9), end: at(14, 12, 13), calendar: "Uni"),
                      AgendaEvent(title: "Call", start: at(14, 12, 15), end: at(14, 12, 16))]
        let text = Agenda.availability(events, days: [cal.startOfDay(for: at(14, 12, 0)), cal.startOfDay(for: at(15, 12, 0))],
                                       now: at(20, 11, 11), calendar: cal)
        #expect(text.contains("belegt: 09:00–13:00 E5, 15:00–16:00 Call · frei: 13:00–15:00, 16:00–18:00"))
        #expect(text.contains("Di. 15.12. · keine Termine · den ganzen Tag frei"))
    }

    @Test func mailReplyStartDetection() {
        let after = "\n\nSent from Outlook for Mac\nFrom: Anna\nDate: Friday\n\nHi Alex,\nThank you for reaching out. What's your timeframe?"
        #expect(MailPrompt.isReplyStart(before: "Dear Anna,\n", after: after))
        #expect(!MailPrompt.isReplyStart(before: "Dear Anna,\nThanks for", after: after))
        #expect(!MailPrompt.original(after).contains("From:"))
        // Neue Mail: der eigene Text unter dem Cursor ist keine Mail, auf die man antwortet
        let own = "mittlerweile konnte ich mein erstes Interview durchführen und habe vier weitere Termine vereinbart.\n\nVielen Dank und liebe Grüße\nAlex Berger"
        #expect(!MailPrompt.isReplyStart(before: "Liebe Frau Keller,\n", after: own))
        // Antwort mit Signatur zwischen Cursor und Zitat
        #expect(MailPrompt.isReplyStart(before: "Dear Anna,\n", after: "\n\nBest\nAlex\n\n" + after))
    }
}

struct MoreKnowledgeTests {
    @Test func freshCopyAndMatchingTabsShowUp() {
        var m = RecentActivity()
        let t = Date()
        m.add(.init(kind: .copied, app: "Chrome", title: "", text: "https://docs.google.com/x", at: t, url: "https://docs.google.com/x"))
        m.tabs = [.init(browser: "Safari", title: "Nexora Data Room", url: "https://drive.google.com/n"),
                  .init(browser: "Safari", title: "YouTube", url: "https://youtube.com")]
        m.files = [.init(name: "Nexora_Memo.docx", folder: "~/Deals", used: t.addingTimeInterval(-7200))]
        let out = m.promptText(for: "hier der link zum nexora data room", app: "WhatsApp", window: "Lea", now: t)
        #expect(out.contains("in die Zwischenablage kopiert"))
        #expect(out.contains("offener Tab in Safari · Nexora Data Room"))
        #expect(!out.contains("YouTube"))
        #expect(out.contains("Nexora_Memo.docx") && out.contains("vor 2 Std."))
    }
}

struct PickTests {
    @Test func concreteGroundedCandidateWins() {
        let raw: [String?] = [" fast erreicht", " fast erreicht", " bei 77%", " bald voll"]
        #expect(CompletionPrompt.pick(raw: raw, checked: raw, evidence: "You've used 77% of your weekly limit") == " bei 77%")
    }
    @Test func majorityAbstainingMeansNothing() {
        let raw: [String?] = ["", nil, " 50%", ""]
        #expect(CompletionPrompt.pick(raw: raw, checked: [nil, nil, nil, nil], evidence: "") == nil)
        #expect(CompletionPrompt.pick(raw: raw, checked: raw, evidence: "") == nil)
    }
    @Test func agreementBreaksTies() {
        let raw: [String?] = [" bald", " morgen", " morgen!", " später"]
        #expect(CompletionPrompt.pick(raw: raw, checked: raw, evidence: "") == " morgen")
    }
    @Test func agesAreNotEvidence() {
        #expect(!CompletionPrompt.withoutAges("- vor 4 Min. · Safari · x").contains("4"))
    }
}

struct PickMoreTests {
    @Test func concreteBeatsMajorityAbstain() {
        let raw: [String?] = ["", " bei 77%", ""]
        #expect(CompletionPrompt.pick(raw: raw, checked: raw, evidence: "77% of your weekly limit") == " bei 77%")
    }
    @Test func evidenceWordsCount() {
        let raw: [String?] = [" ganztäg", " ganztägig im Blockseminar Marketing", " den ganzen Tag in der Uni"]
        #expect(CompletionPrompt.pick(raw: raw, checked: raw, evidence: "09:00–18:00 Blockseminar Marketing") == " ganztägig im Blockseminar Marketing")
    }
    @Test func inventedAmountsAreRejectedEvenAboutOthers() {
        #expect(!CompletionPrompt.isGrounded(" Bewertung von 5 Mio erhalten", text: "Das Startup hat gerade eine", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" Seed-Runde abgeschlossen", text: "Das Startup hat gerade eine", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" 1945", text: "Der Krieg ging bis", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" $40M Series B", text: "Fluxion hat gerade", agenda: "", extra: "raises $40M Series B"))
    }
}

@Suite struct SignOffTests {
    @Test func germanMailGetsGermanSignOff() {
        let t = "vielen Dank für die schnelle Rückmeldung. Dann werde ich das genau so handhaben.\n\nBest,\nAlex Berger"
        #expect(MailPrompt.fixSignOff(t, before: "Liebe Frau Keller,\n").hasSuffix("Liebe Grüße,\nAlex Berger"))
        #expect(MailPrompt.fixSignOff(t, before: "Sehr geehrte Frau Keller,\n").hasSuffix("Beste Grüße,\nAlex Berger"))
    }
    @Test func englishMailKeepsBest() {
        let t = "thanks for the intro, happy to jump on a call this week.\n\nBest,\nAlex"
        #expect(MailPrompt.fixSignOff(t, before: "Hi Anna,\n") == t)
        #expect(MailPrompt.fixSignOff("thanks for the intro, I will send the deck.\n\nLiebe Grüße\nAlex", before: "Hi Anna,\n").hasSuffix("Best,\nAlex"))
    }
}
