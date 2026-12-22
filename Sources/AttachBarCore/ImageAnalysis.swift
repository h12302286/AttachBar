import Foundation
import CoreGraphics
import ImageIO
import Vision

/// Was AttachBar über ein Bild weiß. Wird lokal gecacht (Schlüssel: Pfad + Änderungsdatum).
public struct ImageInfo: Codable, Equatable, Sendable {
    /// Änderungsdatum der Datei bei der Analyse (Sekunden seit 1970).
    public var modified: Double
    /// Objektlabels von Apple Vision (englisch, klein geschrieben), z. B. "dog", "outdoor".
    public var labels: [String]
    /// Erkannter Text im Bild (OCR), normalisiert und gekürzt.
    public var text: String
    /// Freigestelltes Bild mit transparentem Rand (typisch für Sticker).
    public var isSticker: Bool
    /// Optional: Beschreibung und Stichwörter von Claude.
    public var aiDescription: String?
    public var aiTags: [String]?

    public init(modified: Double, labels: [String], text: String, isSticker: Bool,
                aiDescription: String? = nil, aiTags: [String]? = nil) {
        self.modified = modified; self.labels = labels; self.text = text; self.isSticker = isSticker
        self.aiDescription = aiDescription; self.aiTags = aiTags
    }
}

public enum ImageAnalyzer {
    /// Lädt ein verkleinertes Bild (schnell, auch für große Fotos).
    public static func loadImage(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Lokale Analyse mit Apple Vision: Objekte, Text, Sticker. Nichts verlässt den Mac.
    public static func analyze(_ url: URL, modified: Date) -> ImageInfo? {
        guard let image = loadImage(url, maxPixel: 1024) else { return nil }
        let (labels, text) = vision(image)
        return ImageInfo(
            modified: modified.timeIntervalSince1970,
            labels: labels,
            text: String(KeywordIntentClassifier.normalize(text).prefix(600)),
            isSticker: isSticker(image)
        )
    }

    /// Für Chats: wie `analyze`, aber der erkannte Text bleibt wörtlich (Groß-/Kleinschreibung, Satzzeichen).
    public static func analyzeForChat(_ url: URL) -> (labels: [String], text: String, isSticker: Bool)? {
        guard let image = loadImage(url, maxPixel: 1600) else { return nil }
        let (labels, text) = vision(image)
        return (labels, text, isSticker(image))
    }

    private static func vision(_ image: CGImage) -> (labels: [String], text: String) {
        let classify = VNClassifyImageRequest()
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = .accurate
        ocr.usesLanguageCorrection = true
        ocr.recognitionLanguages = ["de-DE", "en-US"]

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([classify, ocr])

        let labels = (classify.results ?? [])
            .filter { $0.confidence >= 0.3 }
            .prefix(12)
            .map { $0.identifier.lowercased().replacingOccurrences(of: "_", with: " ") }
        let text = (ocr.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
        return (Array(labels), text)
    }

    /// Schneller Sticker-Test ohne Vision (für Dateien, die noch nicht im Index sind).
    public static func isSticker(url: URL) -> Bool {
        guard let image = loadImage(url, maxPixel: 128) else { return false }
        return isSticker(image)
    }

    /// Sticker = Rand überwiegend transparent, Mitte überwiegend deckend.
    public static func isSticker(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst: return false
        default: break
        }
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * side + x) * 4 + 3] }
        var border = 0, borderClear = 0
        for i in 0..<side {
            for (x, y) in [(i, 0), (i, side - 1), (0, i), (side - 1, i)] {
                border += 1
                if alpha(x, y) < 25 { borderClear += 1 }
            }
        }
        var center = 0, centerSolid = 0
        for y in side / 4..<(3 * side / 4) {
            for x in side / 4..<(3 * side / 4) {
                center += 1
                if alpha(x, y) > 200 { centerSolid += 1 }
            }
        }
        return Double(borderClear) / Double(border) > 0.6 && Double(centerSolid) / Double(center) > 0.3
    }
}

/// Persistenter Cache der Bildanalysen (~/Library/Caches/AttachBar/image-index.json).
/// Enthält nur Bild-Metadaten, nie getippten Text.
public actor ImageIndex {
    public let fileURL: URL
    private var entries: [String: ImageInfo] = [:]
    private var dirty = false

    public init(fileURL: URL = ImageIndex.defaultURL) {
        self.fileURL = fileURL
        self.entries = Self.readSnapshot(fileURL)
    }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AttachBar", isDirectory: true)
            .appendingPathComponent("image-index.json")
    }

    /// Synchron lesbar, z. B. vom Native-Messaging-Host.
    public nonisolated static func readSnapshot(_ url: URL = defaultURL) -> [String: ImageInfo] {
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: ImageInfo].self, from: data) else { return [:] }
        return dict
    }

    public func snapshot() -> [String: ImageInfo] { entries }

    public func info(for url: URL) -> ImageInfo? { entries[url.path] }

    public func needsAnalysis(_ url: URL, modified: Date) -> Bool {
        guard let e = entries[url.path] else { return true }
        return abs(e.modified - modified.timeIntervalSince1970) > 1
    }

    public func set(_ info: ImageInfo, for url: URL) {
        var merged = info
        // KI-Beschreibung behalten, solange sich die Datei nicht geändert hat.
        if let old = entries[url.path], abs(old.modified - info.modified) <= 1, info.aiTags == nil {
            merged.aiDescription = old.aiDescription
            merged.aiTags = old.aiTags
        }
        entries[url.path] = merged
        dirty = true
    }

    public func setAI(description: String, tags: [String], for url: URL) {
        guard var e = entries[url.path] else { return }
        e.aiDescription = description
        e.aiTags = tags.map { KeywordIntentClassifier.normalize($0) }
        entries[url.path] = e
        dirty = true
    }

    /// Entfernt Einträge für Dateien, die es nicht mehr gibt, und begrenzt die Größe.
    public func prune(maxEntries: Int = 3000) {
        let fm = FileManager.default
        for path in entries.keys where !fm.fileExists(atPath: path) {
            entries[path] = nil
            dirty = true
        }
        if entries.count > maxEntries {
            let keep = entries.sorted { $0.value.modified > $1.value.modified }.prefix(maxEntries)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            dirty = true
        }
    }

    public func save() {
        guard dirty else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
            dirty = false
        }
    }
}
