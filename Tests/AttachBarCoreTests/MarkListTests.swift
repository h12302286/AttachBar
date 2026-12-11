import Testing
@testable import AttachBarCore

@Suite struct MarkListTests {
    let list = ["a", "b", "c", "d", "e"]

    @Test func toggleKeepsOrderWithoutDuplicates() {
        var m = MarkList<String>()
        m.toggle("c"); m.toggle("a"); m.add(["c", "b"])
        #expect(m.ids == ["c", "a", "b"])
        m.toggle("a")
        #expect(m.ids == ["c", "b"])
    }

    @Test func rangeWorksInBothDirections() {
        #expect(MarkList.range(in: list, from: "b", to: "d") == ["b", "c", "d"])
        #expect(MarkList.range(in: list, from: "d", to: "b") == ["b", "c", "d"])
        #expect(MarkList.range(in: list, from: nil, to: "c") == ["c"])
        #expect(MarkList.range(in: list, from: "a", to: "x").isEmpty)
    }

    @Test func shiftArrowsGrowAndShrink() {
        var m = MarkList<String>()
        var cur = m.extend(in: list, from: "b", by: 1)
        #expect(cur == "c" && m.ids == ["b", "c"])
        cur = m.extend(in: list, from: cur, by: 1)
        #expect(cur == "d" && m.ids == ["b", "c", "d"])
        cur = m.extend(in: list, from: cur, by: -1)
        #expect(cur == "c" && m.ids == ["b", "c"])
    }

    @Test func shiftArrowAtTheEndMarksTheLastItem() {
        var m = MarkList<String>()
        let cur = m.extend(in: list, from: "e", by: 1)
        #expect(cur == "e" && m.ids == ["e"])
    }

    @Test func marksSurviveANewSearch() {
        var m = MarkList<String>()
        m.toggle("a")
        _ = m.extend(in: ["x", "y"], from: "x", by: 1)
        #expect(m.ids == ["a", "x", "y"])
    }
}
