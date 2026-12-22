import Foundation
import Testing
@testable import AttachBarCore

@Suite struct DateRangeTests {
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 18))!
    func days(_ t: String) -> [Int] { DateMentions.days(in: t, now: now).map { Calendar.current.component(.day, from: $0) } }

    @Test func rangeWithoutMonthMeansThisMonth() {
        // 16.–22.12.2026: Mi bis Di, ohne Wochenende
        #expect(days("Wie passt es dir denn zwischen dem 16. und dem 22.?") == [16, 17, 18, 21, 22])
    }

    @Test func rangesWithMonth() {
        #expect(days("vom 16. bis 22.12.") == [16, 17, 18, 21, 22])
        #expect(days("zwischen dem 16. und 22. Dezember") == [16, 17, 18, 21, 22])
        #expect(days("any time between Dec 16 and Dec 18?") == [16, 17, 18])
    }

    @Test func rangeIntoNextMonth() {
        let d = DateMentions.days(in: "zwischen dem 28. und dem 5.", now: now)
        #expect(d.first.map { Calendar.current.component(.day, from: $0) } == 28)
        #expect(d.last.map { Calendar.current.component(.month, from: $0) } == 1)
    }
}

@Suite struct MailOptionsTests {
    @Test func threeRepliesAfterTheGreeting() {
        let raw = #"{"replies":[{"label":"Termine anbieten","text":"Hallo Julia,\n\ngerne! Mittwoch, 16.12., 14–16 Uhr oder Freitag, 18.12., 10–12 Uhr?\n\nLiebe Grüße\nAlex"},{"label":"Nachfragen","text":"ja, sehr gerne. Welche Tage passen dir am besten?\n\nLiebe Grüße\nAlex"},{"label":"Nachfragen","text":"ja, sehr gerne. Welche Tage passen dir am besten?\n\nLiebe Grüße\nAlex"}]}"#
        let items = MailPrompt.parseOptions(raw, before: "Hallo Julia,\n")
        #expect(items.count == 2)                                   // doppelte fliegt raus
        #expect(items[0].text.hasPrefix("\ngerne!"))                // Anrede nicht doppelt, Leerzeile davor
        #expect(items[1].label == "Nachfragen")
    }
}
