import Foundation
import AttachBarCore

/// Bilder aus Chats für Antwortvorschläge vorbereiten. Zwei Stufen:
/// 1. Lokal mit Apple Vision (immer, kostenlos, nichts verlässt den Mac): was zu sehen ist und welcher Text im Bild
///    steht. Das landet als "[Bild: …]" im Verlauf, damit auch Modelle ohne Bildeingabe wissen, worum es geht.
/// 2. Das Bild selbst, verkleinert, für Modelle mit Bildeingabe (Gemini, Claude) und den Claude-Connector.
enum ChatImageLoader {
    struct Prepared: Sendable {
        var conversation: Conversation
        var images: [LLMImage]
    }

    /// Ergebnisse der lokalen Analyse je Datei (Pfad + Änderungsdatum), damit Vision nicht bei jedem Neuladen läuft.
    private static let cache = NoteCache()

    /// Beschreibt die relevanten Bilder und hängt die Beschreibung an die Nachrichten. `withImages`: auch die
    /// Bilddaten für das Modell laden.
    static func prepare(_ c: Conversation, withImages: Bool = true, max: Int = 3) async -> Prepared {
        let picked = ChatImages.relevant(c, max: max)
        guard !picked.isEmpty else { return Prepared(conversation: c, images: []) }
        var c = c
        var images: [LLMImage] = []
        for m in picked {
            guard let path = m.imagePath else { continue }
            let url = URL(fileURLWithPath: path)
            let note = await note(for: url)
            if let i = c.messages.firstIndex(where: { $0.id == m.id }) { c.messages[i].imageNote = note }
            if withImages, let img = await encode(url) { images.append(img) }
        }
        return Prepared(conversation: c, images: images)
    }

    static func note(for url: URL) async -> String? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let key = url.path + "|\(modified.timeIntervalSince1970)"
        if let hit = await cache.get(key) { return hit }
        let note = await Task.detached(priority: .userInitiated) { () -> String? in
            guard let info = ImageAnalyzer.analyzeForChat(url) else { return nil }
            return ChatImages.note(labels: info.labels, text: info.text, isSticker: info.isSticker)
        }.value
        if let note { await cache.set(key, note) }
        return note
    }

    static func encode(_ url: URL) async -> LLMImage? {
        await Task.detached(priority: .userInitiated) { () -> LLMImage? in
            let sticker = ImageAnalyzer.isSticker(url: url)
            guard let (data, mime) = ClaudeImageDescriber.encodeImage(url, keepAlpha: sticker, maxPixel: 1024) else { return nil }
            return LLMImage(data: data, mimeType: mime)
        }.value
    }

    private actor NoteCache {
        private var notes: [String: String] = [:]
        func get(_ key: String) -> String? { notes[key] }
        func set(_ key: String, _ value: String) {
            if notes.count > 300 { notes.removeAll() }
            notes[key] = value
        }
    }
}
