import Foundation

/// Übersetzt typische Fehler der KI-Anbieter in einen Satz, mit dem man etwas anfangen kann.
public enum ProviderError {
    public static func explain(code: Int, message: String) -> String? {
        let m = message.lowercased()
        switch code {
        case 402:
            if m.contains("credit") || m.contains("prepay") || m.contains("billing") {
                return "Your Google AI Studio credits are used up. Top them up at ai.studio/projects, or switch the AI model in Settings."
            }
            return "Payment required by the AI provider. Check billing for your API key."
        case 429:
            if m.contains("credit balance") || m.contains("billing") {
                return "Your Anthropic credit balance is too low. Add credits at console.anthropic.com."
            }
            return "Too many requests or the quota of your API key is used up. Try again in a minute."
        case 401:
            return "The API key was rejected. Paste a new one in Settings → AI model."
        case 400 where m.contains("api key not valid") || m.contains("api_key_invalid"):
            return "The API key is not valid. Paste a new one in Settings → AI model."
        case 403:
            if m.contains("aiplatform") && (m.contains("has not been used") || m.contains("disabled")) {
                return "Vertex AI is not enabled in the Google Cloud project of this key. Enable the Vertex AI API there, or choose Google Gemini (AI Studio) in Settings."
            }
            if m.contains("aiplatform") && m.contains("blocked") {
                return "This API key may not use Vertex AI. Allow the Vertex AI API under the key's restrictions in the Google Cloud Console."
            }
            if m.contains("generativelanguage") && (m.contains("has not been used") || m.contains("disabled")) {
                return "This key is for Google Cloud, not AI Studio. Choose Vertex AI in Settings, or create a key at aistudio.google.com."
            }
            if m.contains("blocked") || m.contains("permission") {
                return "The API key is not allowed to use this model. Check the key's restrictions."
            }
            return nil
        default:
            return nil
        }
    }
}
