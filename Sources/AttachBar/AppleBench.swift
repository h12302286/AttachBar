#if DIAGNOSTICS
import AttachBarCore
import Foundation

/// Diagnose: jede Funktion einmal mit Apple Intelligence und erfundenen Daten (Dauer, Fehler, Anfang der Antwort).
/// `--apple-bench [name]` nur Funktionen, deren Name den Text enthält.
enum AppleBench {
    static func run(only: String?) -> Never {
        guard let llm = AppleIntelligence.make() else { print("Apple Intelligence not available"); exit(1) }
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            for (name, job) in jobs(llm) where only == nil || name.contains(only!) {
                let t = Date()
                var out = ""
                do { out = try await job() } catch { out = "ERROR \(error)" }
                print("\(name.padding(toLength: 22, withPad: " ", startingAt: 0)) \(Int(Date().timeIntervalSince(t) * 1000)) ms  \(out.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(420))")
                fflush(stdout)
            }
            if only == nil || "text".contains(only!) { await text(llm) }
            if only == nil || "queue".contains(only!) { await queue(llm) }
            sem.signal()
        }
        // Hauptschleife laufen lassen: Wörterbuch und Übersetzer arbeiten auf dem Hauptthread
        while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        exit(0)
    }

    static let agenda = """
    Di 22.12.: 09:00-10:30 Statistik (HS 2.01) · 13:00-14:00 Mittag mit Jonas · 16:00-17:00 Call Quillwave
    Mi 23.12.: 10:00-11:00 Zahnarzt · 18:00-20:00 Klettern
    Do 24.12.: frei
    Mo 4.1.: 09:00-12:00 Seminar Marketing · 14:00-14:30 Sync Fluxion
    """
    static let screen = (1...28).map { "Lena: Nachricht \($0) zum Projekt Quillwave, das Deck braucht noch die Zahlen vom letzten Quartal." }.joined(separator: "\n")

    static func message(_ who: String, _ text: String, _ ago: Double) -> InboxMessage {
        InboxMessage(id: UUID().uuidString, sender: who == "Ich" ? "" : who, text: text, date: Date().addingTimeInterval(-ago * 60), isFromMe: who == "Ich")
    }
    static var chat: Conversation {
        var m = (0..<16).map { message($0 % 2 == 0 ? "Lena" : "Ich", "Das ist Nachricht \($0) über den Umzug, die Kartons und wer den Transporter fährt.", 600 - Double($0) * 20) }
        m.append(message("Lena", "Kannst du morgen um 15 Uhr mit dem Transporter kommen? Ich brauch Hilfe mit dem Sofa.", 4))
        return Conversation(channel: .whatsapp, chatID: "x", name: "Lena", isGroup: false, handle: "", messages: m, ownHistory: (0..<12).map { "ja klar, bin um \($0 + 8) da" })
    }
    static var mail: Conversation {
        Conversation(channel: .mail, chatID: "m", name: "Petra Keller", isGroup: false, handle: "petra@example.com", messages: [
            message("Ich", "Hallo Petra,\n\npasst es dir am Montag, den 4. Januar, um 11:00 Uhr oder um 15:00 Uhr für unser Online-Interview? Ansonsten nenn mir gerne eine andere Zeit.\n\nViele Grüße\nAlex", 70),
            message("Petra Keller", "Hallo Alex (sorry, da kam ich mit dem Namen durcheinander),\n\ngerne am 4.1., 15 Uhr, 11 Uhr kann ich nicht.\n\nSchöne Feiertage!\n\nGruss,\nPetra", 5),
        ], ownHistory: [], subject: "Interview Bachelorarbeit")
    }

    static func jobs(_ llm: AssistantLLM) -> [(String, () async throws -> String)] {
        func snip(_ id: String, _ kind: AssistantSnippet.Kind, _ title: String, _ text: String) -> AssistantSnippet {
            AssistantSnippet(id: id, kind: kind, title: title, text: text, score: 1)
        }
        let small = "Hey Lena, wollen wir morgen nach der Vorlesung "
        return [
            ("completion-short", {
                let raw = try await llm.complete(system: CompletionPrompt.system, user: CompletionPrompt.user(text: small, app: "WhatsApp", window: "Lena", context: [], small: true),
                                                 schema: LLMSchemas.completion, maxTokens: 80)
                return CompletionPrompt.parse(raw, after: small) ?? "no suggestion: \(raw)"
            }),
            ("completion-full", {
                let u = CompletionPrompt.user(text: small, app: "WhatsApp", window: "Lena", agenda: agenda, screen: screen, recent: String(screen.prefix(800)), context: [], small: true)
                let raw = try await llm.complete(system: CompletionPrompt.system, user: u, schema: LLMSchemas.completion, maxTokens: 80)
                return "(\(u.count) chars) " + (CompletionPrompt.parse(raw, after: small) ?? "no suggestion: \(raw)")
            }),
            ("chat-replies", {
                let u = InboxPrompt.user(chat, tone: ToneProfile.build(from: chat.ownHistory), myName: "Alex", agenda: agenda, availability: "", memory: "", small: true)
                let raw = try await llm.complete(system: InboxPrompt.system, user: u, schema: InboxPrompt.schema, maxTokens: 1500)
                return "(\(u.count) chars) " + InboxPrompt.parse(raw).map { "[\($0.label)] \($0.text)" }.joined(separator: " ")
            }),
            ("mail-replies", {
                let u = InboxPrompt.user(mail, tone: ToneProfile(), myName: "Alex", agenda: agenda, availability: "", memory: "", small: true)
                let raw = try await llm.complete(system: InboxPrompt.system, user: u, schema: InboxPrompt.schema, maxTokens: 1500)
                return "(\(u.count) chars) " + InboxPrompt.parse(raw).map { "[\($0.label)] \($0.text)" }.joined(separator: " ")
            }),
            ("mail-field-options", {
                let u = MailPrompt.user(app: "Outlook", window: "Re: Interview", before: "Hallo Petra,\n\n", original: mail.messages[1].text, availability: "", agenda: agenda, recent: "", name: "Alex Berger", small: true, options: true)
                let raw = try await llm.complete(system: MailPrompt.optionsSystem, user: u, schema: InboxPrompt.schema, maxTokens: 1800)
                return MailPrompt.parseOptions(raw, before: "Hallo Petra,\n\n").map { "[\($0.label)] \($0.text)" }.joined(separator: " ")
            }),
            ("mail-field", {
                let u = MailPrompt.user(app: "Outlook", window: "Re: Interview", before: "Hallo Petra,\n\n", original: mail.messages[1].text, availability: "", agenda: agenda, recent: "", name: "Alex Berger", small: true)
                let raw = try await llm.complete(system: MailPrompt.system, user: u, schema: LLMSchemas.completion, maxTokens: 600)
                return MailPrompt.parse(raw, before: "Hallo Petra,\n\n") ?? "no result: \(raw)"
            }),
            ("chat-field-reply", {
                let u = ReplyPrompt.user(app: "WhatsApp", window: "Lena", screen: screen, last: chat.messages.last!.text, agenda: agenda, recent: "", context: [], small: true)
                let raw = try await llm.complete(system: ReplyPrompt.system, user: u, schema: LLMSchemas.completion, maxTokens: 200)
                return ReplyPrompt.parse(raw) ?? "no result: \(raw)"
            }),
            ("question-check", {
                let u = QuestionPrompt.user(question: "Wann ist nochmal der Call mit Quillwave?", chat: "", snippets: [
                    snip("e1", .event, "Call Quillwave", "Di 22.12. 16:00-17:00, Google Meet"), snip("m1", .mail, "Quillwave Angebot", "Anbei das Angebot vom 3. Dezember.")], memory: "")
                let raw = try await llm.complete(system: QuestionPrompt.system, user: u, schema: QuestionPrompt.schema, maxTokens: 300)
                return QuestionPrompt.parse(raw)?.answer ?? "no result: \(raw)"
            }),
            ("appointment-mail", {
                let raw = try await llm.complete(system: AppointmentPrompt.system, user: AppointmentPrompt.user(mail), schema: AppointmentPrompt.schema, maxTokens: 600)
                let a = AppointmentPrompt.parse(raw, conversation: mail)
                return a.isEmpty ? "no result: \(raw)" : a.map { "\($0.title) · \($0.whenText) · \($0.location)" }.joined(separator: " | ")
            }),
            ("appointment-none", {
                let c = Conversation(channel: .whatsapp, chatID: "g", name: "Seminar Ethik", isGroup: true, handle: "", messages: [
                    message("Mia", "same", 40), message("Mia", "3a. Duties. A pause for 2,500 miners costs about 50 euros per month (2024, pp. 73-74). We argue that a pause is more responsible than an exit.", 30),
                    message("Tim", "Kann nicht einer alles in einem Chat machen", 20), message("Ich", "Ja versuchs mal", 10), message("Mia", "ja voll", 5)])
                let raw = try await llm.complete(system: AppointmentPrompt.system, user: AppointmentPrompt.user(c), schema: AppointmentPrompt.schema, maxTokens: 600)
                return "kept \(AppointmentPrompt.parse(raw, conversation: c).count) (expected 0), raw: \(raw)"
            }),
            ("appointment-group", {
                let c = Conversation(channel: .whatsapp, chatID: "g2", name: "Radgruppe", isGroup: true, handle: "", messages: [
                    message("Mia", "Wie siehts aus mit Werkzeug?", 40), message("Tim", "Morgen 11:30 an der Kirche?", 30), message("Mia", "Ja passt, bis dann", 20), message("Tim", "Muss leider noch arbeiten", 5)])
                let raw = try await llm.complete(system: AppointmentPrompt.system, user: AppointmentPrompt.user(c), schema: AppointmentPrompt.schema, maxTokens: 600)
                return AppointmentPrompt.parse(raw, conversation: c).map { "\($0.title) · \($0.whenText) · \($0.location) · \($0.quote)" }.joined(separator: " | ") + "  raw: \(raw)"
            }),
            ("assistant-todo", {
                let u = AssistantChat.user(message: "schreib auf die Liste: Milch kaufen und Paket abholen", history: [], todos: [], agenda: agenda, waiting: [], pendingAppointments: [], memory: "")
                let raw = try await llm.complete(system: AssistantChat.system, user: u, schema: AssistantChat.schema, maxTokens: 900)
                return AssistantChat.parse(raw).map { "\($0.reply) \($0.actions)" } ?? "no result: \(raw)"
            }),
            ("assistant-event", {
                let u = AssistantChat.user(message: "Trag Mittagessen mit Jonas am Donnerstag um 12:30 ein", history: [], todos: [], agenda: agenda, waiting: [], pendingAppointments: [], memory: "")
                let raw = try await llm.complete(system: AssistantChat.system, user: u, schema: AssistantChat.schema, maxTokens: 900)
                return AssistantChat.parse(raw).map { "\($0.reply) \($0.actions)" } ?? "no result: \(raw)"
            }),
            ("assistant-lookup", {
                let u = AssistantChat.user(message: "Wann war nochmal der Zahnarzt?", history: [], todos: [], agenda: agenda, waiting: [], pendingAppointments: [], memory: "")
                let raw = try await llm.complete(system: AssistantChat.system, user: u, schema: AssistantChat.schema, maxTokens: 900)
                return AssistantChat.parse(raw).map { "\($0.reply) \($0.actions)" } ?? "no result: \(raw)"
            }),
            ("compose", {
                let u = ComposePrompt.user(to: "Petra Keller", address: "petra@example.com", channel: .mail, topic: "Interview auf 16 Uhr verschieben", tone: ToneProfile(), myName: "Alex Berger", agenda: "", memory: "")
                let raw = try await llm.complete(system: ComposePrompt.system, user: u, schema: ComposePrompt.schema, maxTokens: 1500)
                return ComposePrompt.parse(raw).map { "\($0.subject) | \($0.text)" } ?? "no result: \(raw)"
            }),
            ("meeting-brief", {
                let m = MeetingInfo(id: "1", title: "Sync Fluxion", start: Date().addingTimeInterval(7200), end: Date().addingTimeInterval(9000), location: "Google Meet", notes: "",
                                    url: "", calendar: "Arbeit", attendees: [.init(name: "Mia Lang", email: "mia@example.com")], allDay: false)
                let s = [snip("m1", .mail, "Fluxion Zahlen", "Mia: Der Umsatz lag im Q3 bei 40.000 Euro. Können wir über den Vertrag sprechen?"), snip("c1", .chat, "Mia", "Bring bitte den Entwurf für den Pilotkunden mit.")]
                let raw = try await llm.complete(system: MeetingPrompt.system, user: MeetingPrompt.user(m, snippets: s, previous: [], memory: "", me: "Alex"), schema: MeetingPrompt.schema, maxTokens: 1800)
                return MeetingPrompt.parse(raw, snippets: s).map { "\($0)" } ?? "no result: \(raw)"
            }),
        ]
    }

    static let translations: [(String, String)] = [
        ("eventually", "We will eventually move to the new office."), ("supplier", "Please confirm the new date with the supplier."),
        ("comprehensive", "She wrote a comprehensive report."), ("Rahmenvertrag", "Wir müssen den Rahmenvertrag bis Freitag unterschreiben."),
        ("The delivery is delayed by two weeks. Please confirm the new date with the supplier.", ""),
        ("Können wir das Treffen am Dienstag auf 15 Uhr verschieben? Ich bringe die Unterlagen mit.", ""),
    ]
    static let rewrites = ["hey lena ich wolte fragen ob du morgen zeit hast wegen dem projekt weil wir müssen noch die zahlen durchgehn und das deck fertig machen",
                           "Sehr geehrte Frau Keller, ich wollte mal nachfragen ob sie die unterlagen schon bekommen haben und wann wir das besprechen könen.",
                           "hi sam, thanks for you're mail. i think we should definately move the demo to thursday because the numbers isnt ready yet"]

    /// Übersetzen (Apples Übersetzer und zum Vergleich das Sprachmodell) und Verbessern.
    static func text(_ llm: AssistantLLM) async {
        for (t, c) in translations {
            let a = Date()
            let from = TranslatePrompt.source(of: t, context: c, isWord: Translator.isWord), to = from == "de" ? "en" : "de"
            let r = await SystemTranslator.shared.translate(t, context: c, from: from, to: to)
            print("translate system \(Int(Date().timeIntervalSince(a) * 1000)) ms  \(t.prefix(30)) => \(r?.translation ?? "nil") | \(r?.meaning ?? "")")
            let short = TranslatePrompt.isShort(t), b = Date()
            let raw = try? await llm.complete(system: TranslatePrompt.small(from: from, to: to, short: short), user: TranslatePrompt.smallUser(text: t, context: c),
                                              schema: TranslatePrompt.smallSchema, maxTokens: 200)
            print("translate model  \(Int(Date().timeIntervalSince(b) * 1000)) ms  => \(raw.flatMap { TranslatePrompt.parse($0, selection: t) }?.translation ?? "nil")")
        }
        for t in rewrites {
            let a = Date()
            let r = try? await llm.rewrite(t, app: "") { r in print("rewrite first    \(Int(Date().timeIntervalSince(a) * 1000)) ms  \(r.improved)") }
            print("rewrite complete \(Int(Date().timeIntervalSince(a) * 1000)) ms  \(r?.variants.first?.text ?? "-")")
        }
        fflush(stdout)
    }

    /// Tippen, während im Hintergrund Antworten geschrieben werden.
    static func queue(_ llm: AssistantLLM) async {
        let u = InboxPrompt.user(chat, tone: ToneProfile.build(from: chat.ownHistory), myName: "Alex", agenda: agenda, availability: "", memory: "", small: true)
        let background = (0..<4).map { _ in Task.detached { await ModelPriority.$current.withValue(.background) { _ = try? await llm.complete(system: InboxPrompt.system, user: u, schema: InboxPrompt.schema, maxTokens: 1500) } } }
        try? await Task.sleep(for: .milliseconds(500))
        let t = Date()
        await ModelPriority.$current.withValue(.typing) {
            _ = try? await llm.complete(system: CompletionPrompt.system, user: CompletionPrompt.user(text: "Ich schick dir das Deck bis ", app: "WhatsApp", window: "Lena", context: [], small: true),
                                        schema: LLMSchemas.completion, maxTokens: 80)
        }
        print("typing while 4 background replies run: \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        for b in background { await b.value }
        print("background done after \(Int(Date().timeIntervalSince(t) * 1000)) ms")
    }
}
#endif
