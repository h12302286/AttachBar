import Foundation
import ImageIO
import UniformTypeIdentifiers
import AttachBarCore

/// Optional: lässt Claude ein Bild einmal beschreiben (Ergebnis wird im lokalen Index gecacht).
/// Raw HTTP gegen die Messages API, da es für Swift kein offizielles SDK gibt.
struct ClaudeImageDescriber {
    let apiKey: String
    let model: String

    enum Failure: Error, LocalizedError {
        case http(Int, String), refusal, badResponse, imageUnreadable
        var errorDescription: String? {
            switch self {
            case .http(let code, let msg): return "Claude API \(code): \(msg)"
            case .refusal: return "Claude declined to describe the image"
            case .badResponse: return "Unexpected response from the Claude API"
            case .imageUnreadable: return "Image could not be read"
            }
        }
        /// Bei diesen Fehlern lohnt es sich nicht, mit weiteren Bildern weiterzumachen.
        var isFatal: Bool {
            if case .http(let code, _) = self { return code == 401 || code == 403 || code == 400 }
            return false
        }
    }

    struct Result: Decodable { let description: String; let tags: [String] }

    func describe(_ url: URL, isSticker: Bool) async throws -> Result {
        guard let (data, mediaType) = Self.encodeImage(url, keepAlpha: isSticker) else { throw Failure.imageUnreadable }

        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "description": ["type": "string"],
                "tags": ["type": "array", "items": ["type": "string"]]
            ],
            "required": ["description", "tags"],
            "additionalProperties": false
        ]
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2048,
            "output_config": [
                "effort": "low",
                "format": ["type": "json_schema", "schema": schema]
            ],
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "image", "source": ["type": "base64", "media_type": mediaType, "data": data.base64EncodedString()]],
                    ["type": "text", "text": """
                    Beschreibe dieses Bild für eine lokale Dateisuche.
                    description: ein kurzer Satz auf Deutsch.
                    tags: 5 bis 15 kurze Stichwörter, jeweils auf Deutsch und Englisch: Art des Bildes \
                    (Screenshot, Foto, Sticker, Logo, Diagramm, Dokument, Illustration), sichtbare Objekte, \
                    Marken oder Apps, wichtige sichtbare Wörter.
                    """]
                ]
            ]]
        ]

        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (respData, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any]
        guard status == 200, let json else {
            let msg = ((json?["error"] as? [String: Any])?["message"] as? String) ?? "Error"
            throw Failure.http(status, msg)
        }
        if json["stop_reason"] as? String == "refusal" { throw Failure.refusal }
        let text = (json["content"] as? [[String: Any]])?
            .first { $0["type"] as? String == "text" }?["text"] as? String
        guard let text, let parsed = try? JSONDecoder().decode(Result.self, from: Data(text.utf8)) else {
            throw Failure.badResponse
        }
        return parsed
    }

    /// Verkleinert auf `maxPixel` (Standard 768 px). JPEG für Fotos, PNG wenn Transparenz wichtig ist (Sticker).
    static func encodeImage(_ url: URL, keepAlpha: Bool, maxPixel: Int = 768) -> (Data, String)? {
        guard let img = ImageAnalyzer.loadImage(url, maxPixel: maxPixel) else { return nil }
        let out = NSMutableData()
        let type = keepAlpha ? UTType.png : UTType.jpeg
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, keepAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (out as Data, keepAlpha ? "image/png" : "image/jpeg")
    }
}
