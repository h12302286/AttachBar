import Foundation
import Testing
@testable import AttachBarCore

@Suite struct ScheduleTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Berlin")!; return c }
    func d(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    var now: Date { d("2026-11-19T10:15:00+01:00") }   // Donnerstag
    var events: [AgendaEvent] {
        [AgendaEvent(title: "Pipeline Sync", start: d("2026-11-23T13:15:00+01:00"), end: d("2026-11-23T14:30:00+01:00")),
         AgendaEvent(title: "Ethics Lecture", start: d("2026-11-25T14:30:00+01:00"), end: d("2026-11-25T17:30:00+01:00")),
         AgendaEvent(title: "Blockseminar", start: d("2026-12-16T09:00:00+01:00"), end: d("2026-12-16T18:00:00+01:00"))]
    }

    @Test func vagueDatesBecomeWorkdays() {
        let fmt = DateFormatter(); fmt.dateFormat = "d.M."; fmt.timeZone = cal.timeZone
        #expect(DateMentions.days(in: "Hättest du morgen Zeit?", now: now, calendar: cal).map(fmt.string) == ["20.11."])
        #expect(DateMentions.days(in: "Guten Morgen Lea", now: now, calendar: cal).isEmpty)
        let dec = DateMentions.days(in: "Lass uns Anfang Dezember sprechen", now: now, calendar: cal).map(fmt.string)
        #expect(dec.first == "1.12." && !dec.contains("5.12.") && !dec.contains("6.12."))
        #expect(DateMentions.days(in: "in den nächsten Tagen", now: now, calendar: cal).map(fmt.string) == ["20.11.", "23.11.", "24.11.", "25.11.", "26.11."])
        #expect(DateMentions.days(in: "Hast du diese Woche Zeit?", now: now, calendar: cal).map(fmt.string) == ["19.11.", "20.11."])
    }

    @Test func offerInsideBusyTimeIsRejected() {
        let ctx = "Hättest du nächste Woche Zeit für einen Call? Ich könnte"
        #expect(Agenda.conflicts(" am Montag um 13:30 Uhr", context: ctx, events: events, now: now, calendar: cal))
        #expect(!Agenda.conflicts(" am Montag ab 14:30 Uhr", context: ctx, events: events, now: now, calendar: cal))
        #expect(Agenda.conflicts(" Montag ab 15 Uhr oder Mittwoch 15–16 Uhr", context: ctx, events: events, now: now, calendar: cal))
        #expect(!Agenda.conflicts(" Montag ab 15 Uhr oder Dienstag 15–16 Uhr", context: ctx, events: events, now: now, calendar: cal))
        #expect(Agenda.conflicts(" Wednesday, December 16, 2–4 pm", context: "How about", events: events, now: now, calendar: cal))
        // Eigene Termine nennen ist kein Angebot
        #expect(!Agenda.conflicts(" 13:15 den Pipeline Sync", context: "Am Montag habe ich um", events: events, now: now, calendar: cal))
        #expect(!Agenda.conflicts(" Montag, 23.11., zwischen 9:00 und 13:15 oder Dienstag", context: ctx, events: events, now: now, calendar: cal))
        #expect(Agenda.conflicts(" Montag zwischen 13 und 14 Uhr", context: ctx, events: events, now: now, calendar: cal))
        // Ohne Tag keine Aussage
        #expect(!Agenda.conflicts(" um 14 Uhr", context: "Ich könnte", events: events, now: now, calendar: cal))
    }

    @Test func mailFormAndTidyEnding() {
        #expect(CompletionPrompt.form(of: "Hallo Max,\n\nich wollte kurz nachfragen, ob") == .du)
        #expect(CompletionPrompt.form(of: "Hallo Frau Hartmann,\n\nvielen Dank für die") == .sie)
        #expect(CompletionPrompt.form(of: "Sehr geehrter Herr Weber,\n\n") == .sie)
        #expect(CompletionPrompt.form(of: "Hallo Herr Keller,\n\nkannst du mir") == .du)
        #expect(CompletionPrompt.form(of: "Dear Anna,\n\nthanks") == nil)
        #expect(!CompletionPrompt.fitsForm(" Sie mir die Unterlagen schicken können?", .du))
        #expect(CompletionPrompt.fitsForm(" du mir die Unterlagen schicken kannst?", .du))
        #expect(!CompletionPrompt.fitsForm(" du Zeit hast?", .sie))
        #expect(CompletionPrompt.tidyMail(" Rückmeldung. Ich würde mich freuen, wenn wir dazu") == " Rückmeldung.")
        #expect(CompletionPrompt.tidyMail(" passt es Ihnen vormittags zwischen") == " passt es Ihnen vormittags")
        #expect(CompletionPrompt.tidyMail(" Dienstag, 24.11., ab 14 Uhr.") == " Dienstag, 24.11., ab 14 Uhr.")
    }
}
