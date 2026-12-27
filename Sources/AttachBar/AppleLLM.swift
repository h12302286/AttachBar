import Foundation
import AttachBarCore
import os
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence auf dem Mac: kostenlos, ohne Schlüssel, nichts verlässt das Gerät. Die Basis für alle, die keinen
/// API-Key haben wollen. Schwächer als Gemini oder Claude und mit kleinem Kontext (4096 Tokens, ab macOS 27 8192): lange Anfragen werden
/// in der Mitte gekürzt (Anfang mit den Anweisungen und Ende mit dem Text am Cursor bleiben).
enum AppleIntelligence {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    /// Kurz bevor es gebraucht wird: Modell laden (kostet nichts, wenn es schon da ist).
    static func warm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable { AppleLLM.warm() }
        #endif
    }

    /// Eine Hintergrundanfrage vorziehen, weil jetzt jemand darauf wartet.
    static func raise(_ tag: String) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { Task { await AppleLLM.queue.raise(tag) } }
        #endif
    }

    static func make() -> AssistantLLM? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable { return AppleLLM() }
        #endif
        return nil
    }

    /// Mitte weglassen, wenn zu lang.
    static func shorten(_ s: String, to limit: Int) -> String {
        guard s.count > limit else { return s }
        let head = limit / 3, tail = limit - head
        return String(s.prefix(head)) + "\n[…]\n" + String(s.suffix(tail))
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
struct AppleLLM: AssistantLLM {
    let name = "Apple Intelligence"
    var maxText: Int? { Self.roomy ? 4000 : 2000 }

    /// Ab macOS 27 liest das Modell doppelt so viel auf einmal (8192 statt 4096 Tokens): mehr Fundstellen, längere Texte.
    static let roomy: Bool = {
        #if compiler(>=6.3)
        if #available(macOS 26.4, *) { return SystemLanguageModel.default.contextSize >= 8000 }
        #endif
        return false
    }()

    /// Es gibt nur ein Modell auf dem Mac: alle Anfragen der App gehen durch diese eine Schlange.
    static let queue = ModelQueue()
    private static let usedAt = OSAllocatedUnfairLock(initialState: Date.distantPast)

    /// Modell in den Speicher holen, bevor es gebraucht wird (die erste Anfrage dauert sonst 2 bis 3 s länger).
    static func warm() {
        let due = usedAt.withLock { last -> Bool in
            guard Date().timeIntervalSince(last) > 45 else { return false }
            last = Date()
            return true
        }
        if due { Task.detached(priority: .utility) { LanguageModelSession().prewarm() } }
    }

    func complete(system: String, user: String, schema: [String: Any], maxTokens: Int) async throws -> String {
        defer { Self.usedAt.withLock { $0 = Date() } }
        if let (request, body) = SmallRequest.decode(user) { return try await small(request, body, maxTokens: maxTokens) }
        // Das kleine Modell folgt kurzen Anweisungen besser als den langen für Gemini und Claude
        let compact = SmallPrompt.compact[system]
        let instructions = compact.map { system == AssistantChat.system ? $0 + "\n" + SmallPrompt.dates() : $0 } ?? AppleIntelligence.shorten(system, to: 4000)
        let limit = min(maxTokens, compact == nil ? 2400 : 700)
        let schema = SmallPrompt.schemas[system] ?? schema
        if system == ComposePrompt.system {
            let raw = try await generate(instructions, AppleIntelligence.shorten(user, to: Self.roomy ? 9000 : 4500), maxTokens: 320)
            return (try? JSONSerialization.data(withJSONObject: SmallPrompt.composed(raw))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        do {
            return try await generate(instructions, AppleIntelligence.shorten(user, to: Self.roomy ? 12000 : compact == nil ? 6000 : 4500), schema: schema, maxTokens: limit)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            return try await generate(AppleIntelligence.shorten(instructions, to: 2000), AppleIntelligence.shorten(user, to: 2500), schema: schema, maxTokens: limit)
        }
    }

    /// Kurze Aufgaben mit eigener Anweisung. Einzelne Texte ohne JSON-Schema: das spart ein Drittel der Zeit.
    private func small(_ r: SmallRequest, _ body: String, maxTokens: Int) async throws -> String {
        func json(_ text: String) -> String {
            (try? JSONSerialization.data(withJSONObject: ["text": text])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        func replies(_ list: [[String: String]]) -> String {
            (try? JSONSerialization.data(withJSONObject: ["replies": list])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        if let ready = r.ready {
            let gap = r.text.last?.isWhitespace == false && r.text.last != nil
            return json((gap ? " " : "") + ready)
        }
        switch r.kind {
        case .completion:
            let raw = try await generate(r.instructions, body, maxTokens: 28)
            return json(await MainActor.run {
                SmallPrompt.continuation(raw, after: r.text) { WordCompleter.isWord($0, lexicon: []) || WordCompleter.isCompound($0) }
            })
        case .chatReply:
            let raw = try await generate(r.instructions, body, maxTokens: 70).trimmingCharacters(in: .whitespacesAndNewlines)
            return json(raw.rangeOfCharacter(from: .alphanumerics) == nil ? "" : raw)
        case .mailBody:
            let text = SmallPrompt.grounded(try await generate(r.instructions, body, maxTokens: 260), known: body)
            return json(text.isEmpty ? "" : SmallPrompt.framed(text, greeting: r.greeting, signOff: r.signOff, lang: r.lang))
        case .mailNotes:
            // `body` ist die Mail, auf die geantwortet wird, `text` sind die Notizen
            let plain = MailNotes.plain(r.text)
            var list: [(String, String)] = []
            // Zuerst mit der Mail dazu; hat das Modell dabei etwas erfunden oder vergessen, nur mit den Notizen
            for mail in body.isEmpty ? [""] : [body, ""] where list.isEmpty {
                guard let raw = try? await generate(r.instructions, MailNotes.prompt(r.text, mail: mail, lang: r.lang, formal: r.mail?.formal ?? false), maxTokens: 400, ownText: true) else { continue }
                let text = MailNotes.cleaned(raw)
                if !text.isEmpty, MailNotes.isFaithful(text, notes: r.text, mail: body) { list.append((r.lang == "en" ? "Written out" : "Fertig", text)) }
            }
            // Die Notizen selbst nur, wenn das Modell etwas verfälscht hat: "Frag ob …" gehört nicht in eine Mail
            if list.isEmpty { list.append((r.lang == "en" ? "Your words" : "Deine Worte", plain)) }
            return replies(list.map { ["label": $0.0, "text": SmallPrompt.framed($0.1, greeting: r.greeting, signOff: r.signOff, lang: r.lang)] })
        case .mailReplies:
            let form = r.mail ?? .init(kind: .info, formal: false)
            var good = r.replies ?? []
            if good.isEmpty {
                let shape = SmallMail.schema(form, r.lang)
                good = SmallMail.replies(try await generate(r.instructions, body, schema: shape, maxTokens: 320), form, r.lang, mail: body)
                if good.isEmpty {
                    // Alles hatte erfundene Uhrzeiten oder Tage: einmal ohne
                    let plain = r.lang == "en" ? "\nDo not mention any dates, times or numbers." : "\nNenne keine Tage, Uhrzeiten oder Zahlen."
                    good = SmallMail.replies(try await generate(r.instructions, body + plain, schema: shape, maxTokens: 320), form, r.lang, mail: body)
                }
            }
            return replies(good.map { ["label": $0.label, "text": SmallPrompt.framed($0.text, greeting: r.greeting, signOff: r.signOff, lang: r.lang)] })
        case .chatReplies:
            let raw = try await generate(r.instructions, body, schema: r.asks ? SmallPrompt.askSchema : SmallPrompt.kindSchema, maxTokens: 340)
            let list = InboxPrompt.parse(raw).map { ($0.label, SmallPrompt.grounded($0.text, known: body)) }.filter { !$0.1.isEmpty }.map { s in
                ["label": s.0, "text": SmallPrompt.chatText(s.1, r)]
            }
            return replies(list)
        }
    }

    /// Eine Anfrage in der Schlange. Ohne Zufall: dieselbe Frage gibt dieselbe Antwort.
    private func generate(_ instructions: String, _ prompt: String, schema: [String: Any] = [:], maxTokens: Int, ownText: Bool = false) async throws -> String {
        let shape = schema.isEmpty ? nil : try? AppleSchema.make(schema)
        return try await Self.queue.run {
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: max(16, maxTokens))
            // Eigenen Text umschreiben: dafür sieht Apple die nachsichtigen Regeln vor (sonst lehnte es "Folie 4 zu voll" ab)
            let session = ownText ? LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations), instructions: instructions)
                : LanguageModelSession(instructions: instructions)
            if let shape {
                // Geführt: das Modell kann nur gültiges JSON in genau dieser Form liefern
                return try await session.respond(to: prompt, schema: shape, options: options).content.jsonString
            }
            return try await session.respond(to: prompt, options: options).content
        }
    }
}

/// JSON-Schema (wie für Gemini/Claude) in Apples Schema für geführte Generierung übersetzen.
@available(macOS 26.0, *)
enum AppleSchema {
    static func make(_ schema: [String: Any]) throws -> GenerationSchema {
        var counter = 0
        func node(_ s: [String: Any], name: String) -> DynamicGenerationSchema {
            if let options = s["enum"] as? [String] { return DynamicGenerationSchema(name: name, anyOf: options) }
            switch s["type"] as? String {
            case "object":
                let props = (s["properties"] as? [String: Any]) ?? [:]
                let required = Set((s["required"] as? [String]) ?? Array(props.keys))
                let given = s["ordered"] as? Bool == true ? s["required"] as? [String] : nil
                let ordered = given ?? props.keys.sorted { a, b in
                    // "label" vor "text" und "answerable" zuerst: so denkt das Modell in einer sinnvollen Reihenfolge
                    let rank = ["answerable": 0, "action": 0, "kind": 0, "date": 0, "start": 0, "label": 1, "subject": 1, "text": 2, "answer": 2]
                    return (rank[a] ?? 1, a) < (rank[b] ?? 1, b)
                }
                counter += 1
                return DynamicGenerationSchema(name: "\(name)\(counter)", properties: ordered.map { key in
                    DynamicGenerationSchema.Property(name: key, schema: node((props[key] as? [String: Any]) ?? [:], name: key),
                                                     isOptional: !required.contains(key))
                })
            case "array":
                let item = node((s["items"] as? [String: Any]) ?? ["type": "string"], name: name + "Item")
                return DynamicGenerationSchema(arrayOf: item, minimumElements: s["minItems"] as? Int, maximumElements: (s["maxItems"] as? Int) ?? 5)
            case "boolean": return DynamicGenerationSchema(type: Bool.self)
            case "integer": return DynamicGenerationSchema(type: Int.self)
            case "number": return DynamicGenerationSchema(type: Double.self)
            default: return DynamicGenerationSchema(type: String.self)
            }
        }
        return try GenerationSchema(root: node(schema, name: "Answer"), dependencies: [])
    }
}
#endif
