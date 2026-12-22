import Testing
@testable import AttachBarCore

@Suite struct CompletionFieldTests {
    @Test func noSuggestionsInTitlesAndSubjects() {
        #expect(CompletionField.skip(role: "AXTextField", label: "Add a title", isChat: false))
        #expect(CompletionField.skip(role: "AXTextArea", label: "Title", isChat: false))
        #expect(CompletionField.skip(role: "AXTextArea", label: "Betreff", isChat: false))
        #expect(CompletionField.skip(role: "AXSearchField", label: "", isChat: false))
        #expect(CompletionField.skip(role: "AXTextArea", label: "Location", isChat: false))
    }

    @Test func suggestionsStayInMailBodiesAndChats() {
        #expect(!CompletionField.skip(role: "AXTextArea", label: "Message body", isChat: false))
        #expect(!CompletionField.skip(role: "AXTextArea", label: "", isChat: false))
        #expect(!CompletionField.skip(role: "AXTextField", label: "Type a message", isChat: true))
        #expect(!CompletionField.skip(role: "AXTextArea", label: "Notes", isChat: false))
    }
}
