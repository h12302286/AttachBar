import Foundation
import Testing
@testable import AttachBarCore

/// Fälle aus echten Fehltreffern: häufige Wörter überstimmten seltene, Zeitangaben wurden ignoriert,
/// zusammengesetzte Wörter fanden nichts, der neueste Screenshot verdrängte echte Treffer.
@Suite struct ImageSearchTests {
    let rules = RulesConfig.defaults
    let cal = Calendar(identifier: .gregorian)
    // Donnerstag, 26.11.2026, 10:00
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 10))! }

    func day(_ d: Int, _ m: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d))! }

    @Test func dateWords() {
        #expect(DateHint.range(in: "der Screenshot von gestern", now: now, calendar: cal)?.start == day(25))
        #expect(DateHint.range(in: "das Foto vom Montag", now: now, calendar: cal)?.start == day(23))
        #expect(DateHint.range(in: "vor 3 Tagen", now: now, calendar: cal)?.start == day(23))
        #expect(DateHint.range(in: "der Screenshot vom 12.11.", now: now, calendar: cal)?.start == day(12))
        #expect(DateHint.range(in: "das Bild von der Kuppel", now: now, calendar: cal) == nil)
        #expect(DateHint.dateInName("Screenshot 2026-11-25 at 16.01.41.png", calendar: cal)
                == cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 16, minute: 1, second: 41)))
        #expect(DateHint.dateInName("IMG_20260512_101500.jpg", calendar: cal) != nil)
        #expect(DateHint.dateInName("urlaub.jpg", calendar: cal) == nil)
    }

    @Test func compoundWordsGetSynonymsOfTheirParts() {
        let q = ContentQuery(text: "das Drohnenfoto mit der Menschenmenge", rules: rules)
        let all = q.terms.flatMap { $0 }
        #expect(all.contains("dji") && all.contains("crowd"))
        #expect(q.prefersPhotos)
        #expect(!ContentQuery(text: "das Bildschirmfoto", rules: rules).prefersPhotos)
        #expect(ContentQuery(text: "die Pflanzen", rules: rules).terms.flatMap { $0 }.contains("plant"))
    }

    @Test func wordStartBeatsInsideWord() {
        #expect(Ranker.occurs("seite", in: "moodle seite") == 1)
        #expect(Ranker.occurs("seite", in: "moodle startseite") == 0.6)
        #expect(Ranker.occurs("mail", in: "neue email") == 0.6)
        #expect(Ranker.occurs("hunter", in: "x") == 0)
    }

    @Test func rareWordOutweighsCommonWord() {
        // 40 Screenshots mit "mail", einer mit "hunter"
        var index: [String: ImageInfo] = [:]
        for i in 0..<40 { index["/s/\(i).png"] = ImageInfo(modified: 0, labels: ["screenshot"], text: "neue mail von anna \(i)", isSticker: false) }
        index["/s/hunter.png"] = ImageInfo(modified: 0, labels: ["screenshot"], text: "james from hunter", isSticker: false)
        let q = ContentQuery(text: "screenshot der mail von hunter", rules: rules)
        var list = index.keys.map { Candidate(url: URL(fileURLWithPath: $0), modified: Date(), source: .screenshots) }
        Ranker.rank(&list, index: index, query: q)
        #expect(list.first?.name == "hunter.png")
    }

    @Test func dateAndPhotoPreference() {
        let shot = Candidate(url: URL(fileURLWithPath: "/d/Screenshot 2026-11-25 at 10.00.00.png"), modified: day(26), source: .screenshots)
        let old = Candidate(url: URL(fileURLWithPath: "/d/Screenshot 2026-11-20 at 10.00.00.png"), modified: day(26), source: .screenshots)
        var list = [old, shot]
        Ranker.rank(&list, index: [:], query: ContentQuery(text: "der Screenshot von gestern", rules: rules, now: now))
        #expect(list.first?.name == shot.name)

        let index = ["/d/foto.jpg": ImageInfo(modified: 0, labels: ["people"], text: "", isSticker: false),
                     shot.url.path: ImageInfo(modified: 0, labels: ["screenshot", "people"], text: "", isSticker: false)]
        var photos = [shot, Candidate(url: URL(fileURLWithPath: "/d/foto.jpg"), modified: day(1), source: .downloads)]
        Ranker.rank(&photos, index: index, query: ContentQuery(text: "das Foto von der Person", rules: rules))
        #expect(photos.first?.name == "foto.jpg")
    }

    @Test func latestScreenshotDoesNotPushAsideRealMatches() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ab-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["kuppel.jpg", "a.jpg", "b.jpg", "Screenshot 2026-11-26 at 09.00.00.png"] { try Data("x".utf8).write(to: dir.appendingPathComponent(n)) }
        var r = rules
        r.spotlight.enabled = false
        let folders = FolderSet(screenshots: dir, downloads: dir, pinned: nil, home: dir)
        let ctx = SearchContext(rules: r, query: ContentQuery(text: "das Bild von der Kuppel", rules: r), stickerCheck: { _ in false })
        let found = CandidateFinder.find(category: r.category(id: "images")!, folders: folders, context: ctx, limit: 3)
        #expect(found.first?.name == "kuppel.jpg")
        #expect(found.dropFirst().first?.name.hasPrefix("Screenshot") == false)
    }

    @Test func oldRulesGetNewSynonyms() throws {
        let v3 = """
        {"version":3,"suffixes":[""],"synonyms":{"hund":["dog","hound"]},"categories":[],"fallback":{"id":"recent","title":"x","keywords":[],"sources":["downloads"],"fileTypes":[]}}
        """
        _ = RulesConfig.defaults
        let cfg = try RulesConfig.decode(Data(v3.utf8))
        #expect(cfg.synonyms["hund"] == ["dog", "hound"])
        #expect(cfg.synonyms["pflanze"] != nil)
    }
}
