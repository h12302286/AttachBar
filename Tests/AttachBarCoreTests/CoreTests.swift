import Foundation
import Testing
@testable import AttachBarCore

@Suite struct ClassifierTests {
    let cats = RulesConfig.defaults.categories
    let c = KeywordIntentClassifier(suffixes: RulesConfig.defaults.suffixes, minPrefixLength: 0)
    func id(_ s: String) -> String? { c.classifySync(s, categories: cats)?.categoryID }

    @Test func germanKeywords() {
        #expect(id("Schau dir mal das Bildschirmfoto an") == "screenshots")
        #expect(id("hier der Screenshot") == "screenshots")
        #expect(id("Kannst du das Logo verbessern?") == "images")
        #expect(id("die Bilder von gestern") == "images")
        #expect(id("in den Bildern") == "images")
        #expect(id("zwei PDFs") == "documents")
        #expect(id("Fasse das PDF zusammen") == "documents")
        #expect(id("Lies die Dokumente") == "documents")
    }

    @Test func noFalsePositives() {
        #expect(id("Erkläre mir Ausbildung und Bildung") == nil)
        #expect(id("Hallo Claude") == nil)
        #expect(id("") == nil)
    }

    @Test func lastMentionWins() {
        #expect(id("Das Foto ist im PDF") == "documents")
        #expect(id("Im PDF ist ein Foto") == "images")
    }

    @Test func caseInsensitive() { #expect(id("SCREENSHOTS!") == "screenshots") }

    @Test func chained() async {
        let r = await ChainedIntentClassifier([KeywordIntentClassifier()]).classify("ein foto", categories: cats)
        #expect(r?.categoryID == "images")
    }

    @Test func configRoundTrip() throws {
        #expect(try RulesConfig.decode(RulesConfig.defaults.encoded()) == RulesConfig.defaults)
    }
}

@Suite final class FinderTests {
    let dir: URL
    deinit { try? FileManager.default.removeItem(at: dir) }
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("attachbar-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func touch(_ name: String, ageMinutes: Double) throws {
        let u = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: u)
        // Relevanzdatum = max(Ablegedatum, Änderung); Ablegedatum ist hier "jetzt", also Änderung in die Zukunft legen.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(3600 - ageMinutes * 60)], ofItemAtPath: u.path)
    }

    @Test func sortingTypeFilterAndLimit() throws {
        for i in 0..<8 { try touch("bild\(i).png", ageMinutes: Double(i)) }
        try touch("notiz.pdf", ageMinutes: 0.5)
        try touch(".versteckt.png", ageMinutes: 0)
        let folders = FolderSet(screenshots: dir, downloads: dir, pinned: nil)
        let r = CandidateFinder.find(category: RulesConfig.defaults.category(id: "images")!, folders: folders)
        #expect(r.count == 6)
        #expect(r.first?.name == "bild0.png")
        #expect(r.allSatisfy { $0.url.pathExtension == "png" })
        let docs = CandidateFinder.find(category: RulesConfig.defaults.category(id: "documents")!, folders: folders)
        #expect(docs.map(\.name) == ["notiz.pdf"])
        let recent = CandidateFinder.find(category: RulesConfig.defaults.fallback, folders: folders)
        #expect(recent.first?.name == "bild0.png")
        #expect(recent.contains { $0.name == "notiz.pdf" })
    }

    @Test func screenshotFilter() throws {
        try touch("Bildschirmfoto 2026-11-17 um 10.00.00.png", ageMinutes: 1)
        try touch("urlaub.png", ageMinutes: 0)
        let folders = FolderSet(screenshots: dir, downloads: dir.appendingPathComponent("nope"), pinned: nil)
        let r = CandidateFinder.find(category: RulesConfig.defaults.category(id: "screenshots")!, folders: folders)
        #expect(r.map(\.name) == ["Bildschirmfoto 2026-11-17 um 10.00.00.png"])
    }

    @Test func screenshotLocationExists() {
        #expect(FileManager.default.fileExists(atPath: ScreenshotLocation.resolve().path))
    }
}
