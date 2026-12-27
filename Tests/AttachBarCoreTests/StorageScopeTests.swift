import Testing
@testable import AttachBarCore

@Suite struct StorageScopeTests {
    @Test func bareBinaryNeverTouchesTheRealData() {
        for diagnostics in [true, false] {
            let s = StorageScope(bundleID: nil, diagnostics: diagnostics)
            #expect(s.keychainService == nil)
            #expect(s.folder != "AttachBar")
            #expect(!s.mayAsk)
        }
    }

    @Test func testCopiesStayOutOfTheKeychain() {
        let s = StorageScope(bundleID: "local.attachbar.preview", diagnostics: true)
        #expect(s.keychainService == nil && s.folder == "local.attachbar.preview" && !s.mayAsk)
    }

    @Test func theRealAppKeepsItsPlace() {
        let s = StorageScope(bundleID: "local.attachbar.AttachBar", diagnostics: false)
        #expect(s.keychainService == "local.attachbar.AttachBar" && s.folder == "AttachBar" && s.mayAsk)
        // A test build of the real app may read quietly, but never opens a dialog on its own
        #expect(!StorageScope(bundleID: "local.attachbar.AttachBar", diagnostics: true).mayAsk)
        // Someone who builds the app under their own ID gets their own entry
        #expect(StorageScope(bundleID: "org.example.fork", diagnostics: false).keychainService == "org.example.fork")
    }
}
