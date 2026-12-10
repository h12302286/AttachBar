import Foundation
import Testing
@testable import AttachBarCore

@Suite struct SmartPickTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func c(_ name: String, hoursAgo: Double, dir: String = "/Users/x/Downloads") -> Candidate {
        Candidate(url: URL(fileURLWithPath: dir + "/" + name), modified: now.addingTimeInterval(-hoursAgo * 3600), source: .downloads)
    }

    @Test func newestFirst() {
        let pool = [c("Rechnung.pdf", hoursAgo: 200), c("Bildschirmfoto neu.png", hoursAgo: 0.2), c("Deck.pdf", hoursAgo: 5)]
        #expect(SmartPick.recent(pool, now: now).map(\.name) == ["Bildschirmfoto neu.png", "Deck.pdf", "Rechnung.pdf"])
    }

    @Test func dateInNameCountsAndCopiesAreDropped() {
        // Datei erst heute kopiert, aber laut Name vor einem Jahr fotografiert
        let pool = [c("WhatsApp Image 2026-01-02 at 10.00.00.jpeg", hoursAgo: 0.1), c("Vertrag.pdf", hoursAgo: 3),
                    c("Vertrag (1).pdf", hoursAgo: 1)]
        let list = SmartPick.recent(pool, now: now).map(\.name)
        #expect(list.first == "Vertrag.pdf")
        #expect(!list.contains("Vertrag (1).pdf"))
        #expect(SmartPick.recent(pool, now: now, limit: 1).count == 1)
    }

    @Test func codeAndLibraryFilesAreNotAttachable() {
        #expect(!SmartPick.isAttachable(URL(fileURLWithPath: "/Users/x/Code/app/main.swift")))
        #expect(!SmartPick.isAttachable(URL(fileURLWithPath: "/Users/x/Library/Caches/a.png")))
        #expect(SmartPick.isAttachable(URL(fileURLWithPath: "/Users/x/Downloads/Angebot.pdf")))
    }
}
