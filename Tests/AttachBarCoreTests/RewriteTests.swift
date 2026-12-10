import Testing
@testable import AttachBarCore

@Suite struct RewriteTests {
    @Test func parsesAndOrdersChoices() {
        let raw = """
        {"language":"de","improved":"Habt ihr die Unterlagen schon bekommen?","corrected":"habt ihr die Unterlagen schon bekommen?",
         "variants":[{"label":"Kürzer","text":"Unterlagen angekommen?"},{"label":"Formeller","text":"Haben Sie die Unterlagen erhalten?"}],
         "notes":["Unterlagen großgeschrieben"]}
        """
        let r = RewritePrompt.parse(raw, original: "habt ihr die unterlagen schon bekommen")
        #expect(r?.improved == "Habt ihr die Unterlagen schon bekommen?")
        #expect(r?.choices.map(\.label) == ["Only corrected", "Kürzer", "Formeller"])
        #expect(r?.notes.count == 1)
    }

    @Test func dropsDuplicatesDashesAndWrappingQuotes() {
        let raw = #"{"language":"en","improved":"\"Thanks — see you then.\"","corrected":"\"Thanks — see you then.\"","variants":[{"label":"Shorter","text":"\"Thanks — see you then.\""}],"notes":[]}"#
        let r = RewritePrompt.parse(raw, original: "thanks see you then")
        #expect(r?.improved == "Thanks, see you then.")
        #expect(r?.choices.isEmpty == true)
    }

    @Test func keepsQuotesTheOriginalHad() {
        let raw = #"{"language":"en","improved":"\"Done.\"","corrected":"\"Done.\"","variants":[],"notes":[]}"#
        #expect(RewritePrompt.parse(raw, original: "\"done\"")?.improved == "\"Done.\"")
    }

    @Test func rejectsEmpty() {
        #expect(RewritePrompt.parse(#"{"improved":"","corrected":"x"}"#, original: "x") == nil)
        #expect(RewritePrompt.parse("nonsense", original: "x") == nil)
    }

    @Test func tokensRoundTrip() {
        let s = "Hallo  Welt,\nwie geht's?\n\n- Punkt eins "
        #expect(TextDiff.tokens(s).joined() == s)
    }

    @Test func diffMarksOnlyChangedWords() {
        let segs = TextDiff.segments(old: "ich hab die unterlagen nicht bekommen", new: "Ich habe die Unterlagen nicht bekommen.")
        #expect(segs.map(\.text).joined() == "Ich habe die Unterlagen nicht bekommen.")
        let changed = segs.filter(\.changed).map(\.text)
        #expect(changed == ["Ich habe", "Unterlagen", "bekommen."])
        #expect(TextDiff.changedWords(old: "a b c", new: "a b c") == 0)
    }

    @Test func budgetGrowsWithText() {
        #expect(RewritePrompt.maxTokens(for: String(repeating: "x", count: 100)) < RewritePrompt.maxTokens(for: String(repeating: "x", count: 3000)))
        #expect(RewritePrompt.maxTokens(for: String(repeating: "x", count: 50_000)) == 16_000)
    }
}

@Suite struct SeparableVerbTests {
    @Test func keepsVerbParticleAtSentenceEnd() {
        #expect(CompletionPrompt.trimDangling(" das mal an") == " das mal an")
        #expect(CompletionPrompt.trimDangling(" dich später an") == " dich später an")
        #expect(CompletionPrompt.trimDangling(" dich gleich ab") == " dich gleich ab")
    }
    @Test func stillTrimsDanglingPrepositions() {
        #expect(CompletionPrompt.trimDangling(" in der Vorlesung bis") == " in der Vorlesung")
        #expect(CompletionPrompt.trimDangling(" treffen uns um") == " treffen uns")
        #expect(CompletionPrompt.trimDangling(" komme mit dem") == " komme")
    }
}
