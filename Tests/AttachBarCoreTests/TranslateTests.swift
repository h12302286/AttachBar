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

    /// Small dictionaries stand in for the ones of macOS.
    private func isWord(_ w: String, _ l: String) -> Bool {
        let de: Set = ["termin", "gift", "rahmenvertrag", "bitte", "das"], en: Set = ["supplier", "gift", "burden", "commitment", "deadline"]
        return (l == "de" ? de : l == "en" ? en : []).contains(w.lowercased())
    }

    @Test func singleWordsUseTheOwnLanguages() {
        func from(_ t: String, _ c: String = "") -> String? { TranslatePrompt.source(of: t, context: c, isWord: isWord) }
        #expect(from("Termin") == "de")
        #expect(from("supplier") == "en")
        #expect(from("burden") == "en")
        #expect(from("Gift", "Das Gift der Schlange ist gefährlich für Menschen.") == "de")
        #expect(from("gift", "She brought a small gift for the children.") == "en")
        #expect(from("Commitment", "Wir brauchen dafür mehr Commitment von allen Beteiligten.") == "en")
        #expect(from("maison") == "fr")
        #expect(from("imorgon", "Jag kommer inte till mötet imorgon eftersom jag är sjuk.") == "sv")
        #expect(from("Jag kommer inte till mötet imorgon eftersom jag är sjuk.") == "sv")
        #expect(from("明日の会議は何時からですか") == "ja")
    }

    @Test func ownLanguagesComeFirst() {
        #expect(TranslatePrompt.likely(native: "de", fallback: "en", preferred: ["en-US", "de-DE", "fr-FR"]) == ["de", "en", "fr"])
        let c = TranslatePrompt.choices(first: ["de", "en"])
        #expect(c.prefix(3) == ["de", "en", "ar"] && c.count == TranslatePrompt.names.count)
        #expect(TranslatePrompt.user(text: "Termin", context: "", app: "", chosen: ("de", "fr")).contains("translate from German into French"))
    }

    @Test func languageComesFromTheSentence() {
        #expect(TranslatePrompt.source(of: "Rahmenvertrag", context: "Wir müssen den Rahmenvertrag bis Freitag unterschreiben.") == "de")
        #expect(TranslatePrompt.source(of: "eventually", context: "We will eventually move to the new office.") == "en")
        #expect(TranslatePrompt.source(of: "Können wir das bitte morgen noch einmal in Ruhe besprechen?", context: "") == "de")
    }

    @Test func smallModelGetsBothLanguages() {
        let word = TranslatePrompt.small(from: "de", to: "en", short: true), text = TranslatePrompt.small(from: "en", to: "de", short: false)
        #expect(word.contains("from German to English"))
        #expect(text.contains("from English into German"))
    }

    @Test func markersNeverReachTheText() {
        #expect(TranslatePrompt.parse(#"{"translation":"<<<Can we move it?>>>"}"#, selection: "Können wir es verschieben?")?.translation == "Can we move it?")
        #expect(!TranslatePrompt.smallUser(text: "Rahmenvertrag", context: "Der Rahmenvertrag ist da.").contains("<<<"))
    }
}
