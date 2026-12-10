import AppKit
import QuickLookThumbnailing

/// Thumbnails per QLThumbnailGenerator, im Speicher gecacht (Schlüssel: Pfad + Änderungsdatum).
enum Thumbnails {
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSImage>()

    static func load(_ url: URL, modified: Date, side: CGFloat = 40) async -> NSImage {
        let key = "\(url.path)|\(modified.timeIntervalSince1970)|\(Int(side))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2 }
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                               scale: scale, representationTypes: .all)
        let image: NSImage
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
            image = rep.nsImage
        } else {
            image = NSWorkspace.shared.icon(forFile: url.path)
        }
        cache.setObject(image, forKey: key)
        return image
    }
}
