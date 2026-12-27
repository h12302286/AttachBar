import Foundation
import Testing
@testable import AttachBarCore

struct SmallMailTests {
    let cal = Calendar.current
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 14))! }
    let two = """
    Hallo Alex,

    vielen Dank für deine Nachricht und dein Interesse an unserer Geschichte. Wir unterstützen dich gern.

    Für ein Online-Interview von maximal 30 Minuten hätten wir zwei Termine:

    - Donnerstag, 07.01., 16:30 Uhr
    - Freitag, 08.01., 13:00 Uhr

    Sag einfach kurz Bescheid, was dir besser passt.

    Viele Grüße
    Lena
    """

    func day(_ d: Int, _ m: Int, _ y: Int = 2027) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }
    func event(_ d: Int, _ from: Int, _ to: Int) -> AgendaEvent {
        AgendaEvent(title: "Workshop", start: day(d, 1).addingTimeInterval(Double(from) * 3600), end: day(d, 1).addingTimeInterval(Double(to) * 3600), allDay: false, calendar: "Arbeit", location: "")
    }
    func calendarText(_ e: [AgendaEvent]) -> String { Agenda.availability(e, days: [day(7, 1), day(8, 1)], now: now) }

    @Test func readsOfferedSlots() {
        let s = SmallMail.slots(in: two, now: now)
        #expect(s.map(\.day) == [day(7, 1), day(8, 1)])
        #expect(s.map(\.minutes) == [990, 780])
        #expect(s.map(\.dayText) == ["Donnerstag, 07.01.", "Freitag, 08.01."])
        #expect(SmallMail.slots(in: "Passt dir Montag um 10 Uhr oder Dienstag um 14 Uhr?", now: now).map(\.minutes) == [600, 840])
        #expect(SmallMail.slots(in: "Would Thursday, January 7 at 4:30 pm work?", now: now).map(\.minutes) == [990])
        // Unklar: Zeitraum oder zwei Zeiten an einem Tag
        #expect(SmallMail.slots(in: "Passt dir Montag zwischen 10 und 12 Uhr?", now: now).isEmpty)
        #expect(SmallMail.slots(in: "Passt dir Montag um 10 Uhr oder 14 Uhr?", now: now).isEmpty)
    }

    @Test func bothSlotsFree() {
        let r = SmallMail.slotReplies(two, lang: "de", formal: false, availability: calendarText([]), now: now)
        #expect(r?.map(\.label) == ["Do 16:30 Uhr", "Fr 13:00 Uhr", "Beides passt"])
        #expect(r?[1].text == "Danke dir! Freitag, 08.01., um 13:00 Uhr passt mir gut. Schickst du mir noch den Link?")
    }

    @Test func busySlotIsNotOffered() {
        let r = SmallMail.slotReplies(two, lang: "de", formal: false, availability: calendarText([event(7, 16, 18)]), now: now)
        #expect(r?.map(\.label) == ["Fr 13:00 Uhr", "Anderer Termin"])
        let none = SmallMail.slotReplies(two, lang: "de", formal: false, availability: calendarText([event(7, 16, 18), event(8, 12, 15)]), now: now)
        #expect(none?.map(\.text) == ["Danke dir! Leider schaffe ich keinen der Termine. Hast du noch einen anderen Vorschlag?"])
    }

    @Test func formalAndEnglish() {
        let f = SmallMail.slotReplies("Sehr geehrter Herr Winter,\n\npasst Ihnen Freitag, 08.01., um 13 Uhr?\n\nMit freundlichen Grüßen\nPetra Kessler", lang: "de", formal: true, availability: "", now: now)
        #expect(f?.first?.text == "Vielen Dank! Freitag, 08.01., um 13 Uhr passt mir gut.")
        #expect(f?.last?.text.contains("Hätten Sie") == true)
        let e = SmallMail.slotReplies("Hi Alex,\n\nwould Thursday, January 7 at 4:30 pm work for you?\n\nBest,\nSam", lang: "en", formal: false, availability: "", now: now)
        #expect(e?.first?.text == "Thanks! Thursday, January 7 at 4:30 pm works for me.")
    }

    @Test func otherQuestionsAreNotForgotten() {
        let more = two.replacingOccurrences(of: "Sag einfach", with: "Welche Themen möchtest du besprechen?\n\nSag einfach")
        #expect(SmallMail.slotReplies(more, lang: "de", formal: false, availability: "", now: now)?.first?.text.hasSuffix("Zu deiner anderen Frage melde ich mich noch.") == true)
        let task = two.replacingOccurrences(of: "Sag einfach", with: "Kannst du mir vorher die Fragen schicken?\n\nSag einfach")
        #expect(SmallMail.slotReplies(task, lang: "de", formal: false, availability: "", now: now) == nil)
        // Fester Termin, keine Auswahl
        #expect(SmallMail.slotReplies("Das Treffen ist am Freitag, 08.01., um 13:00 Uhr in Raum 4.", lang: "de", formal: false, availability: "", now: now) == nil)
    }

    @Test func openTimeQuestionUsesFreeTimes() {
        let r = SmallMail.timeReplies("Hallo Alex,\n\nwann hast du Zeit für ein kurzes Telefonat?", lang: "de", formal: false, availability: calendarText([event(7, 9, 14)]), now: now)
        #expect(r?.first?.text == "Bei mir ginge es am Donnerstag, 7.1., zwischen 14 und 18 Uhr, oder am Freitag, 8.1., zwischen 10 und 16 Uhr. Passt dir davon etwas?")
        #expect(SmallMail.timeReplies("Kannst du mir die Liste schicken?", lang: "de", formal: false, availability: calendarText([]), now: now) == nil)
    }

    @Test func kinds() {
        #expect(SmallMail.kind("Hallo Alex,\nkannst du mir die Liste schicken?") == .request)
        #expect(SmallMail.kind("Wir möchten Sie herzlich zum Sommerfest einladen.") == .invitation)
        #expect(SmallMail.kind("Ist der Raum schon gebucht?") == .question)
        #expect(SmallMail.kind("Hallo Alex,\nanbei das Protokoll.\nBei Fragen melde dich gern.") == .info)
    }

    @Test func modelTextIsCheckedAndLabelledHere() {
        let f = SmallMail.Form(kind: .request, formal: false)
        let raw = #"{"yes":"ich nehme das Angebot für das Interview an.","later":"egal","ask":"gern! Brauchst du alle Fotos?"}"#
        let r = SmallMail.replies(raw, f, "de", mail: "Kannst du mir die Liste schicken?")
        #expect(r == [.init(label: "Dauert etwas", text: "Mach ich! Ich brauche dafür aber noch ein bisschen, ist das okay für dich?")])
    }

    @Test func informationIsAnsweredWithoutTheModel() {
        func first(_ s: String, formal: Bool = false) -> String? { SmallMail.infoReplies(s, lang: "de", formal: formal)?.first?.text }
        #expect(first("Hi Alex,\n\nanbei das Protokoll.") == "Danke dir, ist angekommen!")
        #expect(first("Hallo Herr Winter,\n\nIhre Anmeldung ist eingegangen.", formal: true) == "Vielen Dank für die Information.")
        #expect(first("Hi Alex,\n\nich bin leider krank und komme heute nicht.")?.contains("gute Besserung") == true)
        #expect(first("Hi Alex,\n\nwir müssen das Treffen leider absagen.") == "Kein Problem, danke dir fürs Bescheidgeben!")
        #expect(first("Hi Alex,\n\nmein Onkel ist gestern verstorben.")?.contains("Beileid") == true)
        #expect(SmallMail.infoReplies("Kannst du mir die Liste schicken?", lang: "de", formal: false) == nil)
    }

    @Test func titleReplacesFirstName() {
        #expect(SmallPrompt.formalName("Dr. Jonas Reuter") == "Dr. Reuter")
        #expect(SmallPrompt.formalName("Petra Kessler") == "Petra Kessler")
    }

    @Test func openQuestionsAreNeverMadeUp() {
        let r = SmallMail.openReplies("Hi Alex,\n\nwelche Farbe sollen die Shirts haben?", lang: "de", formal: false)
        #expect(r?.map(\.label) == ["Kläre ich", "Du wählst"])
        #expect(SmallMail.openReplies("Hi Alex,\n\nwie viele Leute kommen?", lang: "de", formal: false)?.count == 1)
        #expect(SmallMail.openReplies("Hi Alex,\n\nist der Raum gebucht?", lang: "de", formal: false) == nil)
    }
}
