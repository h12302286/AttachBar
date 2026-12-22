import Foundation
import Testing
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import AttachBarCore

@Suite struct PrefixAndStickerIntentTests {
    let rules = RulesConfig.defaults
    func id(_ s: String) -> String? { KeywordIntentClassifier(rules: rules).classifySync(s, categories: rules.categories)?.categoryID }

    @Test func earlyDetectionWhileTyping() {
        #expect(id("schau dir den scr") == "screenshots")
        #expect(id("schau dir den Scre") == "screenshots")
        #expect(id("hier der Screen") == "screenshots")
        #expect(id("das Dok") == "documents")
        #expect(id("ein Sti") == "stickers")
    }

    @Test func germanCompounds() {
        #expect(id("Profilbild hochladen ") == "images")
        #expect(id("ein Passfoto ") == "images")
        #expect(id("das Bildschirmfoto ") == "screenshots")
        #expect(id("Ausbildung ") == nil)
        #expect(id("Lebenslaufdokument ") == "documents")
    }

    @Test func prefixOnlyForWordBeingTyped() {
        #expect(id("scr ist weg ") == nil)      // abgeschlossenes Wort "scr" ist kein Keyword
        #expect(id("ab") == nil)                // zu kurz
        #expect(id("login") == nil)
    }

    @Test func stickerSentence() {
        #expect(id("Ja, ich will diesen Sticker machen.") == "stickers")
        let q = ContentQuery(text: "Ja, ich will diesen Sticker machen.", rules: rules)
        #expect(q.terms.contains { $0.contains("sticker") })
        #expect(!q.terms.contains { $0.contains("will") || $0.contains("machen") })
    }

    @Test func oldRulesFileStillLoads() throws {
        let v1 = """
        {"version":1,"suffixes":[""],"categories":[],"fallback":{"id":"recent","title":"x","keywords":[],"sources":["downloads"],"fileTypes":[]}}
        """
        let cfg = try RulesConfig.decode(Data(v1.utf8))
        #expect(cfg.version == 1)
        #expect(cfg.minPrefixLength == 3)
        #expect(cfg.spotlight.enabled)
    }
}

@Suite struct RankingTests {
    let rules = RulesConfig.defaults

    @Test func germanWordMatchesEnglishLabel() {
        let q = ContentQuery(text: "nimm das Foto mit dem Hund", rules: rules)
        let dog = ImageInfo(modified: 0, labels: ["dog", "outdoor"], text: "", isSticker: false)
        let cat = ImageInfo(modified: 0, labels: ["cat"], text: "", isSticker: false)
        #expect(Ranker.match(name: "IMG_1.jpg", info: dog, query: q).score > Ranker.match(name: "IMG_2.jpg", info: cat, query: q).score)
    }

    @Test func ocrAndFilename() {
        let q = ContentQuery(text: "die Rechnung von Telekom", rules: rules)
        let ocr = ImageInfo(modified: 0, labels: [], text: "telekom rechnung november", isSticker: false)
        #expect(Ranker.match(name: "scan.png", info: ocr, query: q).score > 0)
        #expect(Ranker.match(name: "Telekom-Rechnung.pdf", info: nil, query: q).score > 0)
        #expect(Ranker.match(name: "urlaub.pdf", info: nil, query: q).score == 0)
    }

    @Test func stickerAttribute() {
        let q = ContentQuery(text: "diesen Sticker", rules: rules)
        let s = ImageInfo(modified: 0, labels: [], text: "", isSticker: true)
        #expect(Ranker.match(name: "a.png", info: s, query: q).hint == "Sticker")
    }
}

@Suite struct ImageTests {
    func makePNG(transparentBorder: Bool) throws -> URL {
        let side = 64
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if !transparentBorder {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 12, y: 12, width: 40, height: 40))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ab-\(UUID()).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return url
    }

    @Test func detectsSticker() throws {
        let sticker = try makePNG(transparentBorder: true)
        let photo = try makePNG(transparentBorder: false)
        defer { try? FileManager.default.removeItem(at: sticker); try? FileManager.default.removeItem(at: photo) }
        #expect(ImageAnalyzer.isSticker(url: sticker))
        #expect(!ImageAnalyzer.isSticker(url: photo))
    }

    @Test func visionAnalysisRuns() throws {
        let url = try makePNG(transparentBorder: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let info = ImageAnalyzer.analyze(url, modified: Date())
        #expect(info?.isSticker == true)
    }

    @Test func indexPersists() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ab-index-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let a = ImageIndex(fileURL: file)
        await a.set(ImageInfo(modified: 5, labels: ["dog"], text: "", isSticker: false), for: URL(fileURLWithPath: "/tmp/x.png"))
        await a.save()
        #expect(ImageIndex.readSnapshot(file)["/tmp/x.png"]?.labels == ["dog"])
    }
}

@Suite struct HostTests {
    @Test func acceptParsing() {
        #expect(AcceptFilter.types(from: "image/*") == ["public.image"])
        #expect(AcceptFilter.types(from: ".pdf, image/png").contains("com.adobe.pdf"))
        #expect(AcceptFilter.types(from: "").isEmpty)
        #expect(AcceptFilter.types(from: "*/*").isEmpty)
    }

}

@Test func junkFilesAreSkipped() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ab-junk-\(UUID().uuidString)")
    let repo = dir.appendingPathComponent("project")
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(FileFilter.isJunk(dir.appendingPathComponent("~$Report_v4.xlsx")))
    #expect(FileFilter.isJunk(dir.appendingPathComponent("film.mp4.crdownload")))
    #expect(!FileFilter.isJunk(dir.appendingPathComponent("Report_v4.xlsx")))
    // In Git-Projekten: Text/Code raus, PDFs und Bilder bleiben
    #expect(FileFilter.isJunk(repo.appendingPathComponent("journal/2026-11-18.md")))
    #expect(FileFilter.isJunk(repo.appendingPathComponent("decisions.csv")))
    #expect(!FileFilter.isJunk(repo.appendingPathComponent("thesis.pdf")))
    #expect(!FileFilter.isJunk(dir.appendingPathComponent("notes.md")))
}

@Test func nameMatchIgnoresHyphens() {
    let q = ContentQuery(terms: [["greenloop"]])
    #expect(Ranker.match(name: "Why narratives matter, green-loop.pdf", info: nil, query: q).score == 2)
}

@Test func datei_isNotADocumentKeyword() {
    let rules = RulesConfig.defaults
    let intent = KeywordIntentClassifier(suffixes: rules.suffixes, minPrefixLength: 0)
        .classifySync("Eine Datei hierher ziehen oder hochladen", categories: rules.categories)
    #expect(intent == nil)
}

@Test func freeSearchFindsByNameInFolders() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ab-search-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for n in ["Greenloop-Jam_Abgabe.pdf", "Rechnung Telekom.pdf", "urlaub.jpg"] {
        try Data("x".utf8).write(to: dir.appendingPathComponent(n))
    }
    var rules = RulesConfig.defaults
    rules.spotlight.enabled = false
    let folders = FolderSet(screenshots: dir, downloads: dir, pinned: nil, home: dir)
    let r = CandidateFinder.search("greenloop abg", folders: folders, context: SearchContext(rules: rules))
    #expect(r.map(\.name) == ["Greenloop-Jam_Abgabe.pdf"])
}
