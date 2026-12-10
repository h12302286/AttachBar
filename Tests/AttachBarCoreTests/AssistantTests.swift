import Foundation
import Testing
@testable import AttachBarCore

@Suite struct AssistantTests {
    let message = "Ich bin gerade am abklären, ob es einen Screen/Leinwand gibt. Ansonsten musst du außer deinem Pannel nichts vorbereiten. Hauptthema ist ja:"

    @Test func termsFromEventMessage() {
        let t = AssistantText.terms(message, rules: .defaults)
        #expect(t.contains("pannel"))
        #expect(t.contains("hauptthema"))
        #expect(t.contains("leinwand"))
        #expect(!t.contains("ansonsten"))
        #expect(!t.contains("vorbereiten"))
    }

    @Test func typoTolerantMatch() {
        #expect(AssistantText.fuzzyContains("Panel: Ideas to Products", "pannel"))
        #expect(!AssistantText.fuzzyContains("Planung Q4", "pannel"))
        #expect(AssistantText.score("Panel: Ideas to Products · Hauptthema", terms: ["pannel", "hauptthema", "leinwand"]) == 2)
    }

    @Test func excerptAroundHits() {
        let long = String(repeating: "Lorem ipsum dolor sit amet. ", count: 40) + "Das Hauptthema des Panels: Ideas to Products." + String(repeating: " Ende.", count: 40)
        let e = AssistantText.excerpt(long, terms: ["hauptthema"])
        #expect(e.contains("Ideas to Products"))
        #expect(e.count <= 430)
    }

    @Test func joinAddsSpaceOnlyWhenNeeded() {
        #expect(AssistantText.joined("From Lab", after: "Hauptthema ist ja:") == " From Lab")
        #expect(AssistantText.joined("From Lab", after: "Hauptthema ist ja: ") == "From Lab")
        #expect(AssistantText.joined(", danke", after: "Super") == ", danke")
    }

    @Test func promptAndParse() {
        let snip = AssistantSnippet(id: "e1", kind: .event, title: "Panel: Ideas to Products",
                                    text: "Thema: Ideas to Products: Where Every Startup Begins")
        let user = AssistantPrompt.user(text: message, app: "WhatsApp", window: "Lisa", snippets: [snip])
        #expect(user.contains("[e1] Kalender · Panel"))
        #expect(user.contains("Hauptthema ist ja:"))
        let raw = """
        ```json
        {"suggestions":[{"text":"Ideas to Products: Where Every Startup Begins","source":"e1","attach":null}]}
        ```
        """
        let s = AssistantPrompt.parse(raw, snippets: [snip])
        #expect(s.count == 1)
        #expect(s[0].text.hasPrefix("Ideas to"))
        #expect(s[0].label == "Calendar · Panel: Ideas to Products")
        #expect(AssistantPrompt.parse("kein json", snippets: []).isEmpty)
    }

    @Test func nameCandidates() {
        let n = AssistantText.nameCandidates("Hallo, ich habe mit Lisa und Herrn Kowalski gesprochen. Montag passt.")
        #expect(n.contains("Lisa"))
        #expect(n.contains("Kowalski"))
        #expect(!n.contains("Montag"))
    }
}

@Suite struct CompletionTests {
    @Test func parsesAndFixesSpacing() {
        #expect(CompletionPrompt.parse(#"{"text":" Ideas to Products"}"#, after: "Hauptthema ist ja:") == " Ideas to Products")
        #expect(CompletionPrompt.parse(#"{"text":"From Lab"}"#, after: "Hauptthema ist ja:") == " From Lab")
        #expect(CompletionPrompt.parse(#"{"text":" morgen?"}"#, after: "Passt es dir ") == "morgen?")
        #expect(CompletionPrompt.parse(#"{"text":"ema ist ja"}"#, after: "Das Hauptth") == "ema ist ja")
        #expect(CompletionPrompt.parse(#"{"text":""}"#, after: "Fertig.") == nil)
        #expect(CompletionPrompt.parse("Unsinn", after: "x") == nil)
    }

    @Test func removesRepeatedTail() {
        #expect(CompletionPrompt.clean("ist ja: From Lab", after: "Hauptthema ist ja:") == " From Lab")
    }

    @Test func nextWordTakesPunctuation() {
        #expect(CompletionPrompt.nextWord(" From Lab to") == " From")
        #expect(CompletionPrompt.nextWord("ema, und dann") == "ema,")
    }

    @Test func promptContainsContext() {
        let ctx = [AssistantSnippet(id: "e1", kind: .event, title: "Panel: Ideas to Products", text: "Ort: Musterstadt")]
        let u = CompletionPrompt.user(text: "Hauptthema ist ja:", app: "WhatsApp", window: "Lisa", context: ctx)
        #expect(u.contains("Kalender: Panel: Ideas to Products"))
        #expect(u.hasSuffix("<<<Hauptthema ist ja:>>>"))
    }
}
