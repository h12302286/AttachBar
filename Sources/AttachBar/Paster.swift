import AppKit
import Carbon.HIToolbox

/// Legt die Datei in die Zwischenablage, schickt ⌘V an die aktive App und stellt danach
/// die vorherige Zwischenablage wieder her.
@MainActor
enum Paster {
    static func paste(_ url: URL, imageAsData: Bool) { paste([url], imageAsData: imageAsData) }

    /// Mehrere Dateien auf einmal: ein Eintrag pro Datei, wie beim Kopieren im Finder.
    static func paste(_ urls: [URL], imageAsData: Bool) {
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        let saved = snapshot(pb)

        let items: [NSPasteboardItem] = urls.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            // Bild als Daten nur bei einer einzelnen Datei; bei mehreren würden manche Apps sonst alles doppelt einfügen.
            if imageAsData, urls.count == 1, let png = pngData(url) {
                item.setData(png, forType: .png)
            }
            return item
        }
        pb.clearContents()
        pb.writeObjects(items)
        let ourChange = pb.changeCount

        sendCommandV()

        // Die Ziel-App liest die Zwischenablage asynchron; danach zurücksetzen,
        // aber nur wenn inzwischen niemand sonst etwas kopiert hat.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            MainActor.assumeIsolated {
                guard pb.changeCount == ourChange else { return }
                restore(saved, to: pb)
            }
        }
    }

    /// Text an der Cursorposition einfügen (über die Zwischenablage, die danach wiederhergestellt wird).
    static func pasteText(_ text: String) {
        let pb = NSPasteboard.general
        let saved = snapshot(pb)
        pb.clearContents()
        pb.setString(text, forType: .string)
        let ourChange = pb.changeCount
        sendCommandV()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            MainActor.assumeIsolated {
                guard pb.changeCount == ourChange else { return }
                restore(saved, to: pb)
            }
        }
    }

    // MARK: Zwischenablage sichern/wiederherstellen

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]

    private static func snapshot(_ pb: NSPasteboard) -> Snapshot {
        (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
    }

    private static func restore(_ saved: Snapshot, to pb: NSPasteboard) {
        pb.clearContents()
        guard !saved.isEmpty else { return }
        let items: [NSPasteboardItem] = saved.map { pairs in
            let i = NSPasteboardItem()
            for (t, d) in pairs { i.setData(d, forType: t) }
            return i
        }
        pb.writeObjects(items)
    }

    private static func pngData(_ url: URL) -> Data? {
        guard let img = NSImage(contentsOf: url), let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: ⌘V

    static func sendCommandV() {
        Keys.send(keyCode: Keys.code(for: "v") ?? CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
    }
}
