import Foundation
import Testing
@testable import AttachBarCore

struct TranslateTests {
    @Test func picksTheReadersLanguage() {
        #expect(TranslatePrompt.languages(setting: "auto", preferred: ["en-DE", "de-DE"]) == ("de", "en"))
        #expect(TranslatePrompt.languages(setting: "auto", preferred: ["de-DE"]) == ("de", "en"))
        #expect(TranslatePrompt.languages(setting: "auto", preferred: ["en-US"]) == ("en", "de"))
        #expect(TranslatePrompt.languages(setting: "fr", preferred: ["de-DE"]) == ("fr", "en"))
    }

    @Test func parsesALookup() {
        let raw = """
        {"source":"en","target":"de","translation":"die Unumkehrbarkeit","alternatives":["die Unwiderruflichkeit",\
        "die Unumkehrbarkeit","die Irreversibilität"],"synonyms":["irreversibility","permanence"],\
        "meaning":"Ein Schaden lässt sich nicht wiedergutmachen — nie.","example":"The irremediability of the harm matters."}
        """
        let t = TranslatePrompt.parse(raw, selection: "irremediability")
        #expect(t?.translation == "die Unumkehrbarkeit")
        #expect(t?.alternatives == ["die Unwiderruflichkeit", "die Irreversibilität"])   // no duplicate of the main one
        #expect(t?.synonyms == ["irreversibility", "permanence"])
        #expect(t?.meaning.contains("—") == false)
        #expect(t?.isLookup == true)
    }

    @Test func longTextIsJustTranslated() {
        let raw = #"{"source":"en","target":"de","translation":"Feuer und Einsturz","alternatives":["x"],"synonyms":["y"],"meaning":"z","example":"e"}"#
        let t = TranslatePrompt.parse(raw, selection: "Fire and collapse score highest on all three.")
        #expect(t?.translation == "Feuer und Einsturz")
        #expect(t?.isLookup == false)
    }

    @Test func sentenceAroundTheSelection() {
        let text = "Rank risks by scale. Rank by scope and irremediability first. Fire scores highest."
        let r = (text as NSString).range(of: "irremediability")
        #expect(TranslatePrompt.sentence(around: r, in: text) == "Rank by scope and irremediability first.")
    }
}
