import Foundation
import AttachBarCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence auf dem Mac: kostenlos, ohne Schlüssel, nichts verlässt das Gerät. Die Basis für alle, die keinen
/// API-Key haben wollen. Schwächer als Gemini oder Claude und mit kleinem Kontext (4096 Tokens): lange Anfragen werden
/// in der Mitte gekürzt (Anfang mit den Anweisungen und Ende mit dem Text am Cursor bleiben).
enum AppleIntelligence {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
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

    func complete(system: String, user: String, schema: [String: Any], maxTokens: Int) async throws -> String {
        // Das kleine Modell folgt kurzen Anweisungen besser als den langen für Gemini und Claude
        let instructions = AppleIntelligence.compact[system] ?? AppleIntelligence.shorten(system, to: 4000)
        let options = GenerationOptions(temperature: 0.3, maximumResponseTokens: max(64, min(maxTokens, 900)))
        let generation = schema.isEmpty ? nil : try? AppleSchema.make(schema)
        func run(_ instr: String, _ prompt: String) async throws -> String {
            let session = LanguageModelSession(instructions: instr)
            if let generation {
                // Geführt: das Modell kann nur gültiges JSON in genau dieser Form liefern
                return try await session.respond(to: prompt, schema: generation, options: options).content.jsonString
            }
            return try await session.respond(to: prompt, options: options).content
        }
        do {
            return try await run(instructions, AppleIntelligence.shorten(user, to: 6000))
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            return try await run(AppleIntelligence.shorten(instructions, to: 2000), AppleIntelligence.shorten(user, to: 2500))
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
                let ordered = props.keys.sorted { a, b in
                    // "label" vor "text" und "answerable" zuerst: so denkt das Modell in einer sinnvollen Reihenfolge
                    let rank = ["answerable": 0, "label": 1, "subject": 1, "text": 2, "answer": 2]
                    return (rank[a] ?? 1, a) < (rank[b] ?? 1, b)
                }
                counter += 1
                return DynamicGenerationSchema(name: "\(name)\(counter)", properties: ordered.map { key in
                    DynamicGenerationSchema.Property(name: key, schema: node((props[key] as? [String: Any]) ?? [:], name: key),
                                                     isOptional: !required.contains(key))
                })
            case "array":
                let item = node((s["items"] as? [String: Any]) ?? ["type": "string"], name: name + "Item")
                return DynamicGenerationSchema(arrayOf: item, minimumElements: s["minItems"] as? Int, maximumElements: s["maxItems"] as? Int)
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

extension AppleIntelligence {
    /// Kurze Fassungen der großen Anweisungen, nur für das Modell auf dem Gerät.
    static let compact: [String: String] = [
        CompletionPrompt.system: """
        Du bist eine Autovervollständigung. Die Person tippt gerade; der Cursor steht am Ende ihres Textes.
        Gib in "text" NUR die Wörter, die direkt nach dem Cursor kommen, bis der Satz fertig ist (2 bis 10 Wörter).
        Regeln:
        - Wiederhole nie, was schon dasteht. Beginne genau am Cursor.
        - Gleiche Sprache, Du/Sie und Schreibweise wie die Person (schreibt sie klein, schreib klein).
        - Uhrzeiten, Orte, Namen und Zahlen nur, wenn sie in Kalender, Bildschirm oder Text stehen. Sonst allgemein bleiben.
        - Passt nichts sicher, gib "" zurück.
        Beispiel: Text "Hey Lena, wollen wir morgen nach der Vorlesung" -> text " noch einen Kaffee trinken?"
        Beispiel: Text "Danke dir, bis" -> text " morgen!"
        Beispiel: Text "Ich schick dir die Unterlagen" -> text " heute Abend."
        """,
        InboxPrompt.system: """
        Du bist die Person, die mit "Ich" im Verlauf schreibt. Schreibe drei verschiedene Antworten, die SIE an den \
        Absender der letzten Nachricht schickt. Jede beantwortet genau die letzte Nachricht.
        Beispiel, letzte Nachricht "Hast du morgen um 15 Uhr Zeit für einen Call?":
        {"replies":[{"label":"Zusagen","text":"Ja, 15 Uhr passt, bis morgen!"},{"label":"Andere Zeit","text":"Um 15 Uhr kann ich leider nicht, ginge 17 Uhr?"},{"label":"Nachfragen","text":"Klar, worum geht es genau?"}]}
        Beispiel, letzte Nachricht "Ich hab den Job bekommen!":
        {"replies":[{"label":"Freuen","text":"Wahnsinn, herzlichen Glückwunsch zum Job! 🎉"},{"label":"Feiern","text":"Das müssen wir feiern, wann hast du Zeit?"},{"label":"Nachfragen","text":"Mega! Wann fängst du an?"}]}
        Beispiel, letzte Nachricht "Sorry, ich schaff es heute nicht":
        {"replies":[{"label":"Verständnis","text":"Kein Problem, dann ein andermal!"},{"label":"Verschieben","text":"Schade! Passt dir nächste Woche?"},{"label":"Nachfragen","text":"Alles okay bei dir?"}]}
        Regeln:
        - Sprache: die "Antwortsprache", sonst die Sprache der letzten Nachricht.
        - Ton wie im Ton-Profil (Du/Sie, Länge, Emojis). Chats kurz und locker, ohne Gruß am Ende.
        - Nenne die Sache beim Namen. Nichts erfinden: Zeiten, Orte, Zahlen und Links nur aus Verlauf oder Kalender.
        - Keine Gedankenstriche.
        """,
    ]
}
