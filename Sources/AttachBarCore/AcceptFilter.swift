import Foundation
import UniformTypeIdentifiers

/// Übersetzt das HTML-Attribut accept="image/*,.pdf" in UTType-Identifier.
public enum AcceptFilter {
    public static func types(from accept: String?) -> [String] {
        guard let accept, !accept.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var out: [String] = []
        for raw in accept.split(separator: ",") {
            let item = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard !item.isEmpty else { continue }
            let id: String?
            switch item {
            case "image/*": id = UTType.image.identifier
            case "video/*": id = UTType.movie.identifier
            case "audio/*": id = UTType.audio.identifier
            case "text/*": id = UTType.text.identifier
            case "*/*", "*": return []
            default:
                if item.hasPrefix(".") { id = UTType(filenameExtension: String(item.dropFirst()))?.identifier }
                else { id = UTType(mimeType: item)?.identifier }
            }
            if let id, !out.contains(id) { out.append(id) }
        }
        return out
    }
}
