import Foundation
import Testing
@testable import AttachBarCore

@Suite struct TempCopiesTests {
    @Test func onlyOwnNamesAreRecognized() {
        let id = UUID().uuidString
        #expect(TempCopies.owner(of: "attachbar-4711-\(id)") == 4711)
        #expect(TempCopies.owner(of: "attachbar-\(id)") == 0)
        #expect(TempCopies.owner(of: "attachbar-notes") == nil)
        #expect(TempCopies.owner(of: "attachbar--5-\(id)") == nil)
        #expect(TempCopies.owner(of: "other-4711-\(id)") == nil)
    }
}
