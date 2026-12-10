import Foundation
import Testing
@testable import AttachBarCore

/// Deterministische Hilfen der Vervollständigung: Datumsrechnung, genannte Termine, Prüfungen.
@Suite struct CompletionContextTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Berlin")!; return c }
    func d(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    var now: Date { d("2026-12-08T11:20:00+01:00") }   // Dienstag
    func days(_ text: String) -> [String] {
        let f = DateFormatter(); f.dateFormat = "d.M."; f.timeZone = cal.timeZone
        return DateMath.resolve(text, now: now, calendar: cal).map { f.string(from: $0.day) }
    }

    @Test func relativeDatesAreComputed() {
        #expect(days("Morgen ist der") == ["9.12."])
        #expect(days("Wir sehen uns übermorgen, also am") == ["10.12."])
        #expect(days("Die Frist endet in zwei Wochen, also am") == ["22.12."])
        #expect(days("Heute in einer Woche, also am") == ["15.12."])
        #expect(days("Lass uns das diesen Freitag, den") == ["11.12."])
        #expect(days("Freitag nächste Woche ist der") == ["18.12."])
        #expect(days("nächste Woche Mittwoch passt") == ["16.12."])
        #expect(days("Let's meet next Monday, December") == ["14.12."])
        #expect(days("two weeks from today") == ["22.12."])
        #expect(days("in 3 Tagen") == ["11.12."])
        #expect(days("Guten Morgen zusammen").isEmpty)
        #expect(days("Das ist ein Satz ohne Datum").isEmpty)
        // "diesen Dienstag" am Dienstag ist heute
        #expect(days("diesen Dienstag") == ["8.12."])
        let line = DateMath.promptLine(DateMath.resolve("übermorgen", now: now, calendar: cal), calendar: cal)
        #expect(line.contains("Donnerstag, 10.12.2026") && line.contains("Thursday, December 10"))
        #expect(DateMath.promptLine([]).isEmpty)
    }

    var events: [AgendaEvent] {
        [AgendaEvent(title: "Projektreview Q4", start: d("2026-12-08T14:00:00+01:00"), end: d("2026-12-08T15:30:00+01:00"), location: "Raum Elbe 3.12"),
         AgendaEvent(title: "Kundenworkshop Nordlicht", start: d("2026-12-10T10:00:00+01:00"), end: d("2026-12-10T16:00:00+01:00"), location: "Hauptstraße 1, Graz"),
         AgendaEvent(title: "Klausur Makroökonomie", start: d("2027-01-18T10:00:00+01:00"), end: d("2027-01-18T12:00:00+01:00")),
         AgendaEvent(title: "Team Call", start: d("2026-12-09T09:00:00+01:00"), end: d("2026-12-09T09:30:00+01:00")),
         AgendaEvent(title: "Alter Workshop", start: d("2026-10-01T10:00:00+01:00"), end: d("2026-10-01T11:00:00+01:00"))]
    }

    @Test func namedEventsAreFound() {
        #expect(Agenda.mentioned(events, in: "Wo ist das Projektreview nachher? In", now: now).map(\.title) == ["Projektreview Q4"])
        // Teil eines zusammengesetzten Worts, auch weit in der Zukunft
        #expect(Agenda.mentioned(events, in: "Der Workshop am Donnerstag ist in", now: now).map(\.title) == ["Kundenworkshop Nordlicht"])
        #expect(Agenda.mentioned(events, in: "Meine Makro-Klausur ist am", now: now).map(\.title) == ["Klausur Makroökonomie"])
        #expect(Agenda.mentioned(events, in: "Bin am Donnerstag in Graz", now: now).map(\.title) == ["Kundenworkshop Nordlicht"])
        // Allgemeine Wörter ("Call", "Team") meinen keinen bestimmten Termin
        #expect(Agenda.mentioned(events, in: "Können wir den Call auf morgen", now: now).isEmpty)
        #expect(Agenda.mentioned(events, in: "Das Wetter ist heute", now: now).isEmpty)
        let text = Agenda.mentionedText(Agenda.mentioned(events, in: "das Projektreview", now: now), now: now, calendar: cal)
        #expect(text.contains("14:00–15:30 Projektreview Q4") && text.contains("Raum Elbe 3.12"))
    }

    @Test func prepositionsAreNotPersonal() {
        #expect(!AssistantText.isPersonal("Der Euro wurde als Bargeld im Jahr"))
        #expect(!AssistantText.isPersonal("Die Frist endet in zwei Wochen, also am"))
        #expect(AssistantText.isPersonal("I'm in class until"))
        #expect(AssistantText.isPersonal("Mein Akku ist bei"))
        // Allgemeinwissen mit Jahreszahl bleibt erlaubt, erfundene eigene Werte nicht
        #expect(CompletionPrompt.isGrounded(" 2002", text: "Der Euro wurde als Bargeld im Jahr", agenda: ""))
        #expect(!CompletionPrompt.isGrounded(" 15%", text: "Mein Akku ist bei", agenda: ""))
    }

    @Test func nameAtSentenceStart() {
        #expect(AssistantText.nameCandidates("Jonas arbeitet bei").contains("Jonas"))
        #expect(!AssistantText.nameCandidates("Kannst du mir das schicken").contains("Kannst"))
        #expect(!AssistantText.nameCandidates("Morgen habe ich Zeit").contains("Morgen"))
    }

    @Test func dictionaryCompletionIsNotAnAbstention() {
        // Modell gibt nichts, das Wörterbuch ergänzt das Wort: der Vorschlag bleibt
        #expect(CompletionPrompt.pick(raw: [""], checked: ["era"], evidence: "") == "era")
        // Modell und Prüfung leer: nichts
        #expect(CompletionPrompt.pick(raw: ["", "", " x"], checked: [nil, nil, " x"], evidence: "") == nil)
    }

    @Test func englishTimesAreNotDoubled() {
        let text = "Hi Priya, thanks for reaching out. I could do"
        #expect(CompletionPrompt.localizeTimes(" Wednesday between 10:30 am and 1 pm", text: text) == " Wednesday between 10:30 am and 1 pm")
        #expect(CompletionPrompt.localizeTimes(" Wednesday at 14:30", text: text) == " Wednesday at 2:30 pm")
        #expect(CompletionPrompt.localizeTimes(" Wednesday, 9.12., after lunch", text: text) == " Wednesday, 9.12., after lunch")
    }

    @Test func rangeWithMeridiemIsOneRange() {
        let ctx = "Hi Priya, happy to set up a call. I could do"
        let ev = [AgendaEvent(title: "Workshop", start: d("2026-12-09T13:00:00+01:00"), end: d("2026-12-09T17:00:00+01:00"))]
        // Ende 1 pm = Beginn des Workshops: kein Konflikt
        #expect(!Agenda.conflicts(" Wednesday, December 9, between 10:30 am and 1 pm", context: ctx, events: ev, now: now, calendar: cal))
        #expect(Agenda.conflicts(" Wednesday, December 9, between 11 am and 2 pm", context: ctx, events: ev, now: now, calendar: cal))
    }
}

@Suite struct CompletionContextMoreTests {
    @Test func bareHourInEnglish() {
        #expect(CompletionPrompt.localizeTimes(" 13", text: "I'm in class until") == " 1 pm")
        #expect(CompletionPrompt.localizeTimes(" 13 Uhr", text: "I'm in class until") == " 1 pm")
        #expect(CompletionPrompt.localizeTimes(" 2024", text: "The war ended in the year") == " 2024")
    }

    @Test func conceptWordsLinkRecentItems() {
        // "Lieferung" im Satz, "Zustellung" in der Versandmail
        #expect(RecentActivity.keywords("Die Lieferung kommt am").contains("#versand"))
        #expect(RecentActivity.keywords("Voraussichtliche Zustellung: Freitag").contains("#versand"))
        #expect(!RecentActivity.keywords("Ich finde den Film richtig gut").contains("#versand"))
    }
}

@Suite struct CompletionGuardTests {
    @Test func finishedSentences() {
        #expect(CompletionPrompt.isFinished("Danke, das passt so."))
        #expect(CompletionPrompt.isFinished("Alles klar, bis morgen!"))
        #expect(!CompletionPrompt.isFinished("Wir sehen uns am 17."))
        #expect(!CompletionPrompt.isFinished("Hallo Dr."))
        #expect(!CompletionPrompt.isFinished("Hmm..."))
        #expect(!CompletionPrompt.isFinished("Hier ist der Link:"))
    }

    @Test func secretsAndIdentifiersMustBeKnown() {
        #expect(!CompletionPrompt.isGrounded(" wlan-123456", text: "Das WLAN-Passwort ist", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" Sonne2026!", text: "Das WLAN-Passwort ist", agenda: "", extra: "WLAN: Gast, Passwort Sonne2026!"))
        #expect(!CompletionPrompt.isGrounded(" +49 170 1234567", text: "Die Nummer von Jonas ist", agenda: ""))
        #expect(CompletionPrompt.isGrounded(" +49 170 9988776", text: "Die Handynummer von Felix ist", agenda: "", extra: "Telefon: +49 170 9988776"))
        #expect(CompletionPrompt.isGrounded(" 1945", text: "Der Zweite Weltkrieg ging bis", agenda: ""))
    }

    @Test func mailCompletionIsOneSentence() {
        #expect(CompletionPrompt.firstSentence(" email. Could we schedule a call?") == " email.")
        #expect(CompletionPrompt.firstSentence(" Montag, 14. Dezember, ab 10 Uhr passen.") == " Montag, 14. Dezember, ab 10 Uhr passen.")
        #expect(CompletionPrompt.firstSentence(" Termin mit Dr. Weber am Montag.") == " Termin mit Dr. Weber am Montag.")
    }

    @Test func untilIsAnEnd() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let f = ISO8601DateFormatter()
        let now = f.date(from: "2026-11-19T10:15:00+01:00")!
        let ev = [AgendaEvent(title: "Sync", start: f.date(from: "2026-11-25T13:15:00+01:00")!, end: f.date(from: "2026-11-25T14:30:00+01:00")!)]
        #expect(!Agenda.conflicts(" bis 13:15 Zeit", context: "Nächsten Mittwoch habe ich", events: ev, now: now, calendar: cal))
        #expect(Agenda.conflicts(" bis 14:00 Zeit", context: "Nächsten Mittwoch habe ich", events: ev, now: now, calendar: cal))
    }
}

@Suite struct CompletionSpellingTests {
    @Test func sharpS() {
        #expect(CompletionPrompt.germanSpelling(" Grüssen", text: "Mit freundlichen", region: "DE") == " Grüßen")
        #expect(CompletionPrompt.germanSpelling(" Grüssen", text: "Mit freundlichen", region: "CH") == " Grüssen")
        #expect(CompletionPrompt.germanSpelling(" Grüsse", text: "Liebe Grüsse und", region: "DE") == " Grüsse")
    }

    @Test func formInChats() {
        #expect(CompletionPrompt.form(of: "Hallo Herr Wolff, vielen Dank. Ich wollte fragen, ob") == .sie)
        #expect(!CompletionPrompt.fitsForm(" du mir das schicken kannst", .sie))
    }
}
