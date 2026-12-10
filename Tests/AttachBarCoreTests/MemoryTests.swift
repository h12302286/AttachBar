import Foundation
import CryptoKit
import Testing
@testable import AttachBarCore

struct MemoryTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func encryptedRoundTripAndWrongKeyFails() throws {
        var m = MemoryStore()
        m.upsert(MemoryItem(kind: .link, text: "Max Muster | LinkedIn", source: "Safari", url: "https://linkedin.com/in/max"))
        let key = SymmetricKey(size: .bits256)
        let sealed = try m.sealed(key: key)
        #expect(!String(decoding: sealed, as: UTF8.self).contains("LinkedIn"))   // nichts im Klartext
        #expect(try MemoryStore.open(sealed, key: key).items.count == 1)
        #expect(throws: (any Error).self) { try MemoryStore.open(sealed, key: SymmetricKey(size: .bits256)) }
    }

    @Test func sameThingIsMergedAndCounted() {
        var m = MemoryStore()
        m.upsert(MemoryItem(kind: .link, text: "Luma", url: "https://luma.com/x/", at: t0))
        m.upsert(MemoryItem(kind: .link, text: "AI Founders Side Event · Luma", url: "https://luma.com/x", at: t0.addingTimeInterval(60)))
        #expect(m.items.count == 1)
        #expect(m.items[0].seenCount == 2 && m.items[0].text == "AI Founders Side Event · Luma")
    }

    @Test func oldItemsAreForgottenUsedOnesLive() {
        var m = MemoryStore(retentionDays: 30)
        m.upsert(MemoryItem(kind: .sent, text: "alte nachricht ohne nutzen", at: t0))
        let id = m.upsert(MemoryItem(kind: .link, text: "Calendly", url: "https://calendly.com/max", at: t0))
        m.markUsed([id])
        m.prune(now: t0.addingTimeInterval(40 * 86400))
        #expect(m.items.map(\.text) == ["Calendly"])
    }

    @Test func searchFindsBySynonymsAndRanksRelevantFirst() {
        var m = MemoryStore()
        m.upsert(MemoryItem(kind: .link, text: "Calendly - Max Muster - 30 Minuten", url: "https://calendly.com/max-muster/30min", at: t0))
        m.upsert(MemoryItem(kind: .link, text: "Rezept Apfelkuchen", url: "https://chefkoch.de/apfel", at: t0))
        m.upsert(MemoryItem(kind: .sent, text: "Unser Büro ist in der Musterstraße 12", at: t0))
        let hits = m.search("hier kannst du dir einen termin bei mir buchen:", now: t0)
        #expect(hits.first?.item.url == "https://calendly.com/max-muster/30min")
        #expect(!hits.contains { $0.item.text.contains("Apfelkuchen") })
        #expect(m.search("wie war nochmal die adresse vom büro", now: t0).first?.item.kind == .sent)
        let text = MemoryStore.promptText(hits, now: t0.addingTimeInterval(2 * 86400))
        #expect(text.contains("Link, vor 2 Tagen") && text.contains("URL: https://calendly.com/max-muster/30min"))
    }

    @Test func builderKeepsLinksAndSentSkipsPrivateAndSearch() {
        let seen = RecentActivity.Entry(kind: .seen, app: "Safari", title: "AI Founders Side Event · Luma",
                                        text: "Jan: schau mal https://luma.com/k3x9\nmehr", at: t0, url: "https://luma.com/k3x9")
        let items = MemoryBuilder.items(from: seen)
        #expect(items.count == 1 && items[0].kind == .link)
        let chat = RecentActivity.Entry(kind: .seen, app: "WhatsApp", title: "Jan", text: "Message from Jan, schau mal https://lu.ma/abc, 11:02", at: t0)
        #expect(MemoryBuilder.items(from: chat).first?.url == "https://lu.ma/abc")
        let priv = RecentActivity.Entry(kind: .seen, app: "Safari", title: "Private Browsing", text: "", at: t0, url: "https://x.com")
        #expect(MemoryBuilder.items(from: priv).isEmpty)
        let search = RecentActivity.Entry(kind: .seen, app: "Chrome", title: "q - Google Search", text: "", at: t0, url: "https://www.google.com/search?q=x")
        #expect(MemoryBuilder.items(from: search).isEmpty)
        let sent = RecentActivity.Entry(kind: .wrote, app: "WhatsApp", title: "Lea", text: "bin morgen ab 14 uhr im büro", at: t0)
        #expect(MemoryBuilder.items(from: sent).first?.kind == .sent)
    }

    @Test func acceptedExamplesMatchSimilarContext() {
        var m = MemoryStore()
        m.upsert(MemoryItem(kind: .accepted, text: "liebe grüße ⟨ und bis bald⟩", source: "WhatsApp"))
        m.upsert(MemoryItem(kind: .rejected, text: "Mit freundlichen ⟨ Grüßen, Ihr Team⟩", source: "Mail"))
        #expect(m.examples(for: "danke dir, liebe grüße", app: "WhatsApp").contains("angenommen: liebe grüße"))
    }
}

struct VerdictTests {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()
    func at(_ d: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h))! }

    @Test func lunchOnSeminarDayIsBusyFreeDayIsFree() {
        let events = [AgendaEvent(title: "Blockseminar Marketing", start: at(16, 9), end: at(16, 18))]
        let v = Agenda.verdict(events, days: [cal.startOfDay(for: at(16, 0)), cal.startOfDay(for: at(17, 0))],
                               question: "hast du am 16.12. mittags zeit für lunch?", calendar: cal)
        #expect(v.contains("mittags (12–14 Uhr): belegt durch Blockseminar Marketing"))
        #expect(v.contains("17.12. mittags (12–14 Uhr): frei"))
        #expect(Agenda.dayPart(in: "can we meet at 3 pm?")?.from == 15)
    }
}

struct MemoryQualityTests {
    @Test func secretsNeverStored() {
        #expect(MemoryQuality.isSecret("Passwort: abc123XY"))
        #expect(MemoryQuality.isSecret("Der Bestätigungscode lautet 482913"))
        #expect(MemoryQuality.isSecret("IBAN DE89 3704 0044 0532 0130 00"))
        #expect(MemoryQuality.isSecret("Karte 4111 1111 1111 1111"))
        #expect(!MemoryQuality.isSecret("Treffen mit Anna Weber am 22.12. um 14:30"))
        var m = MemoryStore()
        do { let added = m.addFact(MemoryItem(kind: .fact, text: "Zugang zum Portal mit Passwort Sommer2026", source: "Mail")); #expect(!added) }
        #expect(m.items.isEmpty)
        #expect(MemoryBuilder.items(from: .init(kind: .wrote, app: "WhatsApp", title: "Jan", text: "das passwort ist hund123", at: Date())).isEmpty)
    }

    @Test func screenChatterIsDropped() {
        #expect(!MemoryQuality.keep("Die Datei wurde auf dem Mac gespeichert."))
        #expect(!MemoryQuality.keep("Keine weiteren Informationen vorhanden."))
        #expect(!MemoryQuality.keep("Sie haben einen freundlichen Umgang."))
        #expect(MemoryQuality.keep("Interview mit Anna am 16.12. um 12:30 Uhr im Büro"))
        #expect(MemoryQuality.keep("Event ist auf luma.com/x7demo42 angelegt"))
        #expect(MemoryQuality.keep("Forscher bekommen über Nordwerk VC Zugang zu Startups"))
    }

    @Test func nearDuplicatesMergeButOtherDatesStay() {
        var m = MemoryStore()
        do { let added = m.addFact(MemoryItem(kind: .fact, text: "Termin: Mittwoch, 16. Dezember, 12:30 Uhr", source: "Outlook")); #expect(added) }
        do { let added = m.addFact(MemoryItem(kind: .fact, text: "Termin am Mittwoch, 16. Dezember, 12:30 Uhr bestätigt", source: "Outlook")); #expect(!added) }
        #expect(m.items.count == 1 && m.items[0].seenCount == 2)
        do { let added = m.addFact(MemoryItem(kind: .fact, text: "Termin: Mittwoch, 17. Dezember, 12:30 Uhr", source: "Outlook")); #expect(added) }
        #expect(m.items.count == 2)
    }

    @Test func factsCannotCrowdOutLinks() {
        var m = MemoryStore()
        m.upsert(MemoryItem(kind: .link, text: "Calendly", url: "https://calendly.com/max"))
        for i in 0..<(MemoryStore.maxFacts + 50) {
            m.upsert(MemoryItem(kind: .fact, text: "Projekt \(i) bei Firma \(i)", source: "x"))
        }
        m.prune()
        #expect(m.items.filter { $0.kind == .fact }.count == MemoryStore.maxFacts)
        #expect(m.items.contains { $0.kind == .link })
    }
}
