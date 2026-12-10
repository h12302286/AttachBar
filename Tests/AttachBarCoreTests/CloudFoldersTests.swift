import Testing
import Foundation
@testable import AttachBarCore

@Suite struct CloudFoldersTests {
    let home = "/Users/test"

    @Test func oneDriveIsRecognisedAndNamed() {
        let p = "/Users/test/Library/CloudStorage/OneDrive-Contoso/Projekte/2026/Angebot.pdf"
        let loc = CloudFolders.location(of: p)
        #expect(loc?.name == "OneDrive (Contoso)")
        #expect(loc?.inner == "/Projekte/2026/Angebot.pdf")
        #expect(CloudFolders.displayName("OneDrive2-Contoso Ltd") == "OneDrive (Contoso Ltd)")
        #expect(CloudFolders.displayName("GoogleDrive-name@example.com") == "Google Drive (name@example.com)")
        #expect(CloudFolders.displayName("Dropbox") == "Dropbox")
    }

    @Test func iCloudDriveIsRecognised() {
        let p = "/Users/test/Library/Mobile Documents/com~apple~CloudDocs/Steuer/Beleg.pdf"
        #expect(CloudFolders.location(of: p)?.name == "iCloud Drive")
        #expect(CloudFolders.prettyFolder("/Users/test/Library/Mobile Documents/com~apple~CloudDocs/Steuer", home: home)
                == "iCloud Drive › Steuer")
        // Andere Apps in Mobile Documents sind keine Cloud-Ablage des Nutzers
        #expect(!CloudFolders.isCloud("/Users/test/Library/Mobile Documents/iCloud~md~obsidian/Notes/a.md"))
    }

    @Test func libraryExclusionDoesNotHideCloudFiles() {
        let exclude = ["/Library/", "/node_modules/"]
        let cloud = "/Users/test/Library/CloudStorage/OneDrive-Contoso/Angebot.pdf"
        let cloudJunk = "/Users/test/Library/CloudStorage/OneDrive-Contoso/app/node_modules/x.js"
        let library = "/Users/test/Library/Application Support/Foo/data.pdf"
        func excluded(_ p: String) -> Bool { exclude.contains { CloudFolders.excludablePath(p).contains($0) } }
        #expect(!excluded(cloud))
        #expect(excluded(cloudJunk))
        #expect(excluded(library))
    }

    @Test func prettyFolderShortensPaths() {
        #expect(CloudFolders.prettyFolder("/Users/test/Library/CloudStorage/OneDrive-Contoso", home: home) == "OneDrive (Contoso)")
        #expect(CloudFolders.prettyFolder("/Users/test/Documents/Rechnungen", home: home) == "~/Documents/Rechnungen")
        #expect(CloudFolders.location(of: "/Users/test/Library/CloudStorage/") == nil)
    }

    @Test func folderContentsListNewestFirstAndFilter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cf-\(UUID().uuidString)")
        let sub = dir.appendingPathComponent("Belege")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent("alt-rechnung.pdf")
        let new = dir.appendingPathComponent("neu-angebot.pdf")
        try Data("a".utf8).write(to: old)
        try Data("b".utf8).write(to: new)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400 * 30)], ofItemAtPath: old.path)
        defer { try? FileManager.default.removeItem(at: dir) }

        var rules = RulesConfig.defaults
        rules.spotlight.enabled = false
        let all = CandidateFinder.contents(of: dir, query: "", rules: rules)
        #expect(all.count == 3)
        #expect(all.first { $0.name == "Belege" }?.isFolder == true)
        #expect(all.first { $0.name == "neu-angebot.pdf" }?.isFolder == false)
        let names = all.filter { !$0.isFolder }.map(\.name)
        #expect(names == ["neu-angebot.pdf", "alt-rechnung.pdf"])

        let filtered = CandidateFinder.contents(of: dir, query: "Rechnung", rules: rules)
        #expect(filtered.map(\.name) == ["alt-rechnung.pdf"])
    }

    @Test func packagesAreNotFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cf-\(UUID().uuidString)")
        let pkg = dir.appendingPathComponent("Deck.key")
        let plain = dir.appendingPathComponent("Plain")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(CandidateFinder.isPlainFolder(plain))
        #expect(!CandidateFinder.isPlainFolder(pkg))
    }
}
