import Foundation
import UniformTypeIdentifiers

/// Filtert Dateien heraus, die man nie hochladen will: Sperr- und Temp-Dateien von Office & Co.
/// sowie Text-/Code-Dateien in Entwicklerprojekten, die Programme laufend neu schreiben.
public enum FileFilter {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var repoCache: [String: Bool] = [:]

    public static func isJunk(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix("~$") || name.hasPrefix(".~lock") || name.hasPrefix("~") { return true }
        let lower = name.lowercased()
        for suffix in [".tmp", ".crdownload", ".part", ".partial", ".download", ".icloud", ".lock", ".swp"]
        where lower.hasSuffix(suffix) { return true }
        if isTextLike(url) && isInsideRepository(url) { return true }
        return false
    }

    /// Text, Markdown, CSV, JSON, Quellcode: in Projekten meist automatisch erzeugt.
    public static func isTextLike(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension) else { return false }
        return t.conforms(to: .text) || t.conforms(to: .sourceCode)
    }

    /// Liegt die Datei in einem Git-Projekt? (Ergebnis pro Ordner gecacht.)
    public static func isInsideRepository(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var dir = url.deletingLastPathComponent().standardizedFileURL
        var visited: [String] = []
        var found = false
        while dir.path.count > 1, dir.path != home {
            let p = dir.path
            lock.lock(); let cached = repoCache[p]; lock.unlock()
            if let cached { found = cached; break }
            visited.append(p)
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { found = true; break }
            dir = dir.deletingLastPathComponent()
        }
        lock.lock()
        if repoCache.count > 5000 { repoCache.removeAll() }
        for p in visited { repoCache[p] = found }
        lock.unlock()
        return found
    }
}
