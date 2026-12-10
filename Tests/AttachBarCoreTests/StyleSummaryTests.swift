import Testing
@testable import AttachBarCore

@Suite struct StyleSummaryTests {
    @Test func describesCasualChatStyle() {
        let own = ["hey wie gehts dir", "bin gleich da 😂", "ok passt", "hey hab ich dir geschickt 😂", "danke dir!", "hey kommst du heute"]
        let s = StyleSummary.make(own: own, perConversation: [6, 0, 2], profile: ToneProfile.build(from: own))
        #expect(s.messages == 6)
        #expect(s.people == 1)
        let text = s.lines.map(\.text).joined(separator: "\n")
        #expect(text.contains("German"))
        #expect(text.contains("lowercase"))
        #expect(text.contains("😂"))
        #expect(!text.contains("—"))
    }

    @Test func emptyHistoryHasNoLines() {
        let s = StyleSummary.make(own: [], perConversation: [], profile: ToneProfile.build(from: []))
        #expect(s.messages == 0 && s.lines.isEmpty)
    }
}
