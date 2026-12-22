import Foundation
import AttachBarCore

/// Ein Sprachmodell, das aus Text und Fundstellen kurze Vorschläge formuliert (JSON).
protocol AssistantLLM: Sendable {
    var name: String { get }
    /// `schema`: JSON-Schema der Antwort (Claude erzwingt es, Gemini bekommt JSON-Modus).
    func complete(system: String, user: String, schema: [String: Any], maxTokens: Int) async throws -> String
    /// Mehrere unabhängige Vorschläge in einer Anfrage (Gemini: candidateCount). Standard: einer.
    func completeMany(system: String, user: String, schema: [String: Any], maxTokens: Int, count: Int) async throws -> [String]
}

/// Ein Bild für die Anfrage (JPEG oder PNG, verkleinert).
struct LLMImage: Sendable {
    let data: Data
    let mimeType: String
}

/// Bilder, die zur aktuellen Anfrage gehören. Als Task-Local, damit alle Modelle (auch hinter HedgedLLM) sie
/// sehen, ohne dass jede Schnittstelle einen weiteren Parameter braucht:
/// `try await LLMInput.$images.withValue(images) { try await llm.complete(…) }`
enum LLMInput {
    @TaskLocal static var images: [LLMImage] = []
}

extension AssistantLLM {
    func completeMany(system: String, user: String, schema: [String: Any], maxTokens: Int, count: Int) async throws -> [String] {
        [try await complete(system: system, user: user, schema: schema, maxTokens: maxTokens)]
    }
}

enum LLMSchemas {
    static let completion: [String: Any] = [
        "type": "object",
        "properties": ["text": ["type": "string"]],
        "required": ["text"],
        "additionalProperties": false,
    ]
}

enum LLMError: LocalizedError {
    case http(Int, String)
    case empty
    case refusal

    var errorDescription: String? {
        switch self {
        case .http(let code, let msg): return ProviderError.explain(code: code, message: msg) ?? "HTTP \(code): \(msg)"
        case .empty: return "empty response"
        case .refusal: return "refused"
        }
    }

    /// Falscher Schlüssel o. ä.: nicht ständig neu versuchen.
    var isFatal: Bool {
        if case .http(let code, _) = self { return code == 400 || code == 401 || code == 402 || code == 403 }
        return false
    }
}

/// Google Gemini über die REST-API (generateContent). Standard: gemini-3.1-flash-lite, im Rennen mit gemini-3.5-flash-lite.
struct GeminiClient: AssistantLLM {
    let apiKey: String
    let model: String
    /// "minimal" schaltet das Nachdenken bei Modellen ab, die sonst denken (z. B. gemini-3-flash-preview).
    var thinkingLevel: String? = nil
    /// true: Google Cloud Vertex AI (aiplatform.googleapis.com, wird mit GCP-Guthaben verrechnet) statt AI Studio.
    var vertex = false
    /// Antwortzeit-Grenze; ganze Mails brauchen länger als ein paar Wörter.
    var timeout: TimeInterval = 3
    var name: String { vertex ? "Vertex (\(model))" : "Gemini (\(model))" }

    func complete(system: String, user: String, schema: [String: Any], maxTokens: Int) async throws -> String {
        guard let first = try await completeMany(system: system, user: user, schema: schema, maxTokens: maxTokens, count: 1).first
        else { throw LLMError.empty }
        return first
    }

    func completeMany(system: String, user: String, schema: [String: Any], maxTokens: Int, count: Int) async throws -> [String] {
        let images = LLMInput.images
        var generation: [String: Any] = ["responseMimeType": "application/json", "maxOutputTokens": maxTokens]
        if count > 1 { generation["candidateCount"] = count }
        if let thinkingLevel { generation["thinkingConfig"] = ["thinkingLevel": thinkingLevel] }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": images.map { img -> [String: Any] in
                ["inline_data": ["mime_type": img.mimeType, "data": img.data.base64EncodedString()]]
            } + [["text": user]]]],
            "generationConfig": generation,
        ]
        let escaped = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        let url = vertex
            ? "https://aiplatform.googleapis.com/v1/publishers/google/models/\(escaped):generateContent"
            : "https://generativelanguage.googleapis.com/v1beta/models/\(escaped):generateContent"
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.timeoutInterval = images.isEmpty ? timeout : timeout + 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200, let json else {
            let msg = ((json?["error"] as? [String: Any])?["message"] as? String) ?? "Error"
            throw LLMError.http(status, msg)
        }
        let texts = ((json["candidates"] as? [[String: Any]]) ?? []).map { c -> String in
            let parts = (c["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            return (parts ?? []).compactMap { $0["text"] as? String }.joined()
        }.filter { !$0.isEmpty }
        guard !texts.isEmpty else { throw LLMError.empty }
        return texts
    }
}

extension GeminiClient {
    static let defaultModel = "gemini-3.1-flash-lite"
    /// Gemessen im Free-Tier: beide Lite-Modelle antworten meist in 0,5 bis 1 s, schwanken aber stark.
    static let backupModel = "gemini-3.5-flash-lite"

    static func raced(apiKey: String, model: String, vertex: Bool = false) -> AssistantLLM {
        // Modelle, die sonst nachdenken (Flash ohne Lite), brauchen "minimal"
        func client(_ m: String) -> GeminiClient {
            GeminiClient(apiKey: apiKey, model: m, thinkingLevel: m.contains("lite") ? nil : "minimal", vertex: vertex)
        }
        let backup = model == backupModel ? defaultModel : backupModel
        return HedgedLLM(base: client(model), backup: client(backup))
    }

    /// Stärkeres Modell für ganze Antworten und knifflige Sätze (gemessen über Vertex: ~1,1 s mit "minimal").
    /// Kommt es nicht binnen 1,8 s, springt das schnelle Lite-Modell ein.
    static let smartModel = "gemini-3.5-flash"

    static func smart(apiKey: String, vertex: Bool = false) -> AssistantLLM {
        HedgedLLM(base: GeminiClient(apiKey: apiKey, model: smartModel, thinkingLevel: "minimal", vertex: vertex, timeout: 8),
                  backup: GeminiClient(apiKey: apiKey, model: defaultModel, vertex: vertex, timeout: 8), after: 2.5)
    }
}

/// Anthropic Claude über die Messages-API (Raw HTTP, Swift hat kein offizielles SDK).
struct ClaudeTextClient: AssistantLLM {
    let apiKey: String
    let model: String
    var name: String { "Claude (\(model))" }

    func complete(system: String, user: String, schema: [String: Any], maxTokens: Int) async throws -> String {
        let images = LLMInput.images
        let body: [String: Any] = [
            "model": model,
            "max_tokens": max(256, maxTokens),
            "system": system,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": images.map { img -> [String: Any] in
                ["type": "image", "source": ["type": "base64", "media_type": img.mimeType, "data": img.data.base64EncodedString()]]
            } + [["type": "text", "text": user]]]],
        ]
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = images.isEmpty ? 3 : 15
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200, let json else {
            let msg = ((json?["error"] as? [String: Any])?["message"] as? String) ?? "Error"
            throw LLMError.http(status, msg)
        }
        if json["stop_reason"] as? String == "refusal" { throw LLMError.refusal }
        let text = (json["content"] as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String
        guard let text, !text.isEmpty else { throw LLMError.empty }
        return text
    }
}

/// Gegen Ausreißer bei der Wartezeit (Gemini schwankt im Free-Tier zwischen 0,5 und 8 s und meldet oft 503):
/// Nach `after` Sekunden ohne Antwort, oder sofort wenn die erste Anfrage scheitert, läuft dieselbe Anfrage
/// parallel beim Ersatzmodell. Die schnellere Antwort gewinnt, die andere wird abgebrochen.
struct HedgedLLM: AssistantLLM {
    let base: AssistantLLM
    var backup: AssistantLLM? = nil
    var after: TimeInterval = 0.7
    var name: String { backup.map { "\(base.name) + \($0.name)" } ?? base.name }

    func complete(system: String, user: String, schema: [String: Any], maxTokens: Int) async throws -> String {
        guard let first = try await completeMany(system: system, user: user, schema: schema, maxTokens: maxTokens, count: 1).first
        else { throw LLMError.empty }
        return first
    }

    func completeMany(system: String, user: String, schema: [String: Any], maxTokens: Int, count: Int) async throws -> [String] {
        nonisolated(unsafe) let schema = schema
        // Wer zuletzt schneller war, startet zuerst (Vertex schwankt je Modell und Tageszeit)
        var first = base, second = backup ?? base
        if backup != nil, await LatencyBook.shared.faster(second.name, than: first.name) { swap(&first, &second) }
        let after = self.after
        let firstFailed = AsyncFlag()
        return try await withThrowingTaskGroup(of: [String].self) { group in
            group.addTask {
                let t0 = Date()
                do {
                    let r = try await first.completeMany(system: system, user: user, schema: schema, maxTokens: maxTokens, count: count)
                    await LatencyBook.shared.record(first.name, Date().timeIntervalSince(t0))
                    return r
                } catch {
                    if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                        await LatencyBook.shared.record(first.name, 4)
                    }
                    await firstFailed.set(); throw error
                }
            }
            group.addTask {
                let deadline = Date().addingTimeInterval(after)
                while Date() < deadline, !(await firstFailed.value) {
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                let t0 = Date()
                // Einspringer: nur ein Kandidat, dafür schnell
                let r = try await second.completeMany(system: system, user: user, schema: schema, maxTokens: maxTokens, count: 1)
                await LatencyBook.shared.record(second.name, Date().timeIntervalSince(t0))
                return r
            }
            var lastError: Error?
            for _ in 0..<2 {
                do {
                    if let texts = try await group.next() { group.cancelAll(); return texts }
                } catch {
                    if !(error is CancellationError) { lastError = error }
                }
            }
            throw lastError ?? LLMError.empty
        }
    }
}

/// Gleitender Mittelwert der Antwortzeit je Modell (nur im Speicher).
actor LatencyBook {
    static let shared = LatencyBook()
    private var avg: [String: TimeInterval] = [:]

    func record(_ name: String, _ seconds: TimeInterval) {
        avg[name] = avg[name].map { $0 * 0.7 + seconds * 0.3 } ?? seconds
    }

    /// Ist `a` deutlich (>150 ms) schneller als `b`? Ohne Messung: nein.
    func faster(_ a: String, than b: String) -> Bool {
        guard let x = avg[a], let y = avg[b] else { return false }
        return x + 0.15 < y
    }
}

actor AsyncFlag {
    private(set) var value = false
    func set() { value = true }
}
