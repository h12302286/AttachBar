import Foundation
import Testing
@testable import AttachBarCore

@Suite struct SmallPromptTests {
    let words: Set<String> = ["entschuldigung", "entschuldigen", "unterlagen", "die", "noch", "bis", "ab", "und"]
    func isWord(_ w: String) -> Bool { words.contains(w.lowercased()) }

    @Test func headerSurvives() throws {
        let r = SmallRequest(kind: .mailReplies, lang: "de", text: "a\nb", greeting: "Hallo Petra,", signOff: "Viele Grüße\nAlex", ready: nil)
        let d = try #require(SmallRequest.decode(r.encoded("Zeile 1\nZeile 2")))
        #expect(d.request == r)
        #expect(d.body == "Zeile 1\nZeile 2")
        #expect(SmallRequest.decode("Jetzt: heute") == nil)
    }

    @Test func continuationFitsTheCursor() {
        func c(_ raw: String, _ text: String) -> String { SmallPrompt.continuation(raw, after: text, isWord: isWord) }
        #expect(c("mehr weiß.", "sobald ich noch") == " mehr weiß.")
        #expect(c("mehr weiß.", "sobald ich noch ") == "mehr weiß.")
        #expect(c("Entschuldigung", "Entschuld") == "igung")
        #expect(c("zuschicken?", "Kannst du mir die Unterl") == "")          // anderes Wort: das Wörterbuch ergänzt
        #expect(c("Bestätigung.", "Wir warten auf die Auftragsbest") == "ätigung.")
        #expect(c("?", "der call ist um") == "")
        #expect(c("Weiter: \"13:00\"", "uni bis") == " 13:00")
        #expect(c("wollen wir morgen essen", "Hey Lena, wollen wir morgen essen und") == "")   // nur wiederholt
    }

    static let agenda = """
    Heute (Do. 19.11., jetzt 10:15):
    - 08:00–09:00 Yoga · Kalender: Privat [vorbei]
    - 09:00–13:00 E2: Rechnungswesen · Kalender: Uni · Ort: HS 2.01 [läuft gerade, noch 2 Std. 45 Min.]
    - 13:45–15:00 Pipeline Sync · Kalender: Outlook [beginnt in 3 Std. 30 Min.]
    Heute je Kalender: Outlook 13:45 bis 15:00; Uni 09:00 bis 13:00
    """

    @Test func knowsWhenTodayEnds() {
        #expect(SmallPrompt.endOfDay("ich hab heute uni bis", agenda: Self.agenda) == "13:00")
        #expect(SmallPrompt.endOfDay("Bin noch in der Vorlesung, die geht bis", agenda: Self.agenda) == "13:00")
        #expect(SmallPrompt.endOfDay("morgen hab ich uni bis", agenda: Self.agenda) == nil)
        #expect(SmallPrompt.endOfDay("am Montag hab ich uni bis", agenda: Self.agenda) == nil)
        #expect(SmallPrompt.endOfDay("schick mir das bis", agenda: Self.agenda) == nil)
    }

    @Test func agendaWithoutNoise() {
        let a = SmallPrompt.compactAgenda(Self.agenda)
        #expect(!a.contains("Yoga"))
        #expect(!a.contains("HS 2.01"))
        #expect(a.contains("09:00 bis 13:00 E2: Rechnungswesen (Uni) (läuft gerade)"))
        #expect(a.contains("Donnerstag 19.11."))
        #expect(SmallPrompt.compactAgenda(Self.agenda, places: true).contains("Ort: HS 2.01"))
        #expect(SmallPrompt.asksPlace("Der Workshop morgen ist in") && !SmallPrompt.asksPlace("ich hab heute uni bis"))
    }

    @Test func linksComeFromWhatWasOpen() {
        let known = """
        - Link, vor 3 Tagen: Calendly 30 Minuten · URL: https://calendly.com/alex/30min
        - Link, gestern: Nexora Data Room · URL: https://drive.example.com/nexora
        """
        #expect(SmallPrompt.link(for: "hier ist der link zum nexora data room", known: known) == "https://drive.example.com/nexora")
        #expect(SmallPrompt.link(for: "Hier kannst du einen Termin buchen:", known: known) == "https://calendly.com/alex/30min")
        #expect(SmallPrompt.link(for: "hier ist der link zum apfelkuchen", known: known) == nil)
        #expect(SmallPrompt.link(for: "wir sprechen über nexora", known: known) == nil)
        #expect(SmallPrompt.link(for: "hast du den link zu nexora?", known: known) == nil)
    }

    @Test func fixedPhrases() {
        #expect(SmallPrompt.phrase("Hallo Petra,\n\ndanke dir!\n\nMit freundlichen") == "Grüßen")
        #expect(SmallPrompt.phrase("alles gute zum") == "geburtstag")
        #expect(SmallPrompt.phrase("Das ist das beste") == nil)
        #expect(SmallPrompt.phrase("Hallo Jana,\n\nanbei die Folien. Viele") == "Grüße")
        #expect(SmallPrompt.phrase("Das war toll. Gute") == nil)
    }

    @Test func mailFrameIsNotDoubled() {
        let t = SmallPrompt.framed("Hallo Petra,\n\n15 Uhr passt.\n\nViele Grüße\nAlex", greeting: "Hallo Petra,", signOff: "Viele Grüße\nAlex")
        #expect(t == "Hallo Petra,\n\n15 Uhr passt.\n\nViele Grüße\nAlex")
        #expect(SmallPrompt.framed("15 Uhr passt.", greeting: "", signOff: "Best,\nAlex") == "15 Uhr passt.\n\nBest,\nAlex")
    }

    @Test func questionsAndNewsGetTheirOwnPrompt() {
        for q in ["kommst du samstag?", "hey, kannst du mir das deck schicken", "did you book the tickets"] {
            #expect(SmallPrompt.asksSomething(q), "\(q)")
        }
        for n in ["hat geklappt 🎉", "lieg mit fieber im bett, schaff das kino heute nicht", "so, überstanden!!"] { #expect(!SmallPrompt.asksSomething(n), "\(n)") }
        var r = SmallRequest(kind: .chatReplies, lang: "de")
        #expect(r.instructions.contains("belongs to the sender"))
        r.asks = true
        #expect(r.instructions.contains("The person's locale is de_DE. You MUST respond in German."))
        #expect(!SmallPrompt.answers("en").contains("locale"))
    }

    @Test func inventedTimesAreDropped() {
        let mail = "Last message, from Sam:\nAre we still on for Wednesday?"
        #expect(SmallPrompt.grounded("Yes, we are still on. The time is 10 AM.", known: mail) == "Yes, we are still on.")
        #expect(SmallPrompt.grounded("Can we do 2 PM instead?", known: mail) == "")
        #expect(SmallPrompt.grounded("15 Uhr passt mir gut.", known: "gerne am 4.1., 15 Uhr") == "15 Uhr passt mir gut.")
    }

    @Test func composedMailSplitsTheSubject() {
        let d = SmallPrompt.composed("Betreff: Interview auf 16 Uhr\n\nHallo Petra,\n\npasst dir 16 Uhr?")
        #expect(d["subject"] == "Interview auf 16 Uhr")
        #expect(d["text"] == "Hallo Petra,\n\npasst dir 16 Uhr?")
        #expect(SmallPrompt.composed("bin gleich da")["text"] == "bin gleich da")
    }

    @Test func assistantPlanFromFlatAnswer() throws {
        let p = try #require(AssistantChat.parse(#"{"action":"add_todo","items":["Milch kaufen"],"title":"","reply":"Erledigt!"}"#))
        #expect(p.actions == [.addTodo(["Milch kaufen"])])
        #expect(p.reply.isEmpty)
        let a = try #require(AssistantChat.parse(#"{"action":"answer","items":[],"reply":"Bonjour heißt guten Tag."}"#))
        #expect(a.actions.isEmpty && !a.reply.isEmpty)
    }

    @Test func rewriteDropsBrokenAnswers() {
        #expect(RewritePrompt.small("Kannst du mir das schicken?", original: "kanst du mir das schiken", language: "de")?.improved == "Kannst du mir das schicken?")
        #expect(RewritePrompt.small("Können Sie mir das schicken?", original: "kanst du mir das schiken", language: "de") == nil)
        #expect(RewritePrompt.small("Ja.", original: "kannst du mir bitte noch die unterlagen von gestern schicken", language: "de") == nil)
    }

    @Test func dictionaryCasing() {
        #expect(TranslatePrompt.casing("Schließlich", like: "eventually", context: "We will eventually move.", from: "en", to: "de") == "schließlich")
        #expect(TranslatePrompt.casing("Lieferant", like: "supplier", context: "Please ask the supplier.", from: "en", to: "de") == "Lieferant")
        #expect(TranslatePrompt.casing("Lieferant", like: "supplier", context: "", from: "en", to: "de", isGerman: { $0 != "lieferant" }) == "Lieferant")
        #expect(TranslatePrompt.casing("Outline agreement", like: "rahmenvertrag", context: "", from: "de", to: "en") == "outline agreement")
    }
}

@Suite struct ModelQueueTests {
    actor Log { var items: [String] = []; func add(_ s: String) { items.append(s) } }

    @Test func typingGoesFirstAndBackgroundStartsAgain() async throws {
        let q = ModelQueue(idle: 0.05), log = Log()
        let background = Task {
            try await ModelPriority.$current.withValue(.background) {
                try await q.run { await log.add("bg start"); try await Task.sleep(for: .milliseconds(300)); await log.add("bg done"); return 1 }
            }
        }
        try await Task.sleep(for: .milliseconds(80))
        let t = Date()
        let typed = try await ModelPriority.$current.withValue(.typing) { try await q.run { await log.add("typed"); return 2 } }
        #expect(typed == 2)
        #expect(Date().timeIntervalSince(t) < 0.2)
        #expect(try await background.value == 1)
        #expect(await log.items == ["bg start", "typed", "bg start", "bg done"])
    }

    @Test func onlyOneAtATime() async throws {
        let q = ModelQueue(idle: 0), log = Log()
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<5 { g.addTask { try await q.run { await log.add("a\(i)"); try await Task.sleep(for: .milliseconds(10)); await log.add("b\(i)") } } }
            try await g.waitForAll()
        }
        let items = await log.items
        #expect(items.count == 10)
        for i in stride(from: 0, to: 10, by: 2) { #expect(items[i].dropFirst() == items[i + 1].dropFirst()) }
    }

    @Test func cancelledWhileWaiting() async throws {
        let q = ModelQueue(idle: 0)
        let first = Task { try await q.run { try await Task.sleep(for: .milliseconds(200)); return 1 } }
        try await Task.sleep(for: .milliseconds(30))
        let second = Task { try await q.run { 2 } }
        try await Task.sleep(for: .milliseconds(30))
        let t = Date()
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(Date().timeIntervalSince(t) < 0.1)
        #expect(try await first.value == 1)
        #expect(try await q.run { 3 } == 3)
    }

    @Test func raisedJobIsNotInterrupted() async throws {
        let q = ModelQueue(idle: 0), log = Log()
        let job = Task {
            try await ModelPriority.$current.withValue(.background) { try await ModelPriority.$tag.withValue("chat") {
                try await q.run { await log.add("start"); try await Task.sleep(for: .milliseconds(150)); return 1 }
            } }
        }
        try await Task.sleep(for: .milliseconds(40))
        await q.raise("chat")
        _ = try await ModelPriority.$current.withValue(.typing) { try await q.run { 2 } }
        #expect(try await job.value == 1)
        #expect(await log.items == ["start"])
    }
}
