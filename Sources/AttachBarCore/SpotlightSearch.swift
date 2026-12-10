import Foundation
import CoreServices

/// Durchsucht den ganzen Benutzerordner über den Spotlight-Index (schnell, ohne selbst Ordner zu scannen).
public enum SpotlightSearch {
    /// `modified` ist das Relevanzdatum: zuletzt von dir geöffnet oder hinzugefügt (Download, Screenshot),
    /// nur ohne diese Angaben die letzte Änderung. So rutschen Dateien, die Programme im Hintergrund
    /// ständig neu schreiben, nicht nach oben.
    public struct Hit: Sendable { public let url: URL; public let modified: Date }

    /// Zuletzt geänderte Dateien der gegebenen Typen.
    public static func recent(types: [String], days: Int, root: URL, exclude: [String], limit: Int = 400) -> [Hit] {
        guard !types.isEmpty else { return [] }
        let typeClause = types.map { "kMDItemContentTypeTree == \"\(escape($0))\"" }.joined(separator: " || ")
        let d = max(1, days)
        let query = "(kMDItemLastUsedDate >= $time.today(-\(d)) || kMDItemDateAdded >= $time.today(-\(d)) || kMDItemFSContentChangeDate >= $time.today(-\(d))) && (\(typeClause))"
        return run(query, root: root, exclude: exclude, limit: limit, textNeedsUse: true,
                   since: Date().addingTimeInterval(-Double(d + 1) * 86400))
    }

    /// Dateien, deren Name oder Inhalt einen der Begriffe enthält (z. B. "rechnung").
    /// `all`: jedes Wort muss passen (Suchfeld), sonst reicht eins (Kontext aus Seite oder Nachricht).
    public static func matching(terms: [String], types: [String], days: Int, root: URL, exclude: [String],
                                all: Bool = false, limit: Int = 200) -> [Hit] {
        let words = terms.filter { $0.count >= (all ? 1 : 3) }.prefix(8)
        guard !words.isEmpty else { return [] }
        let termClause = words.map { t -> String in
            let e = escape(t)
            return "(kMDItemDisplayName == \"*\(e)*\"cd || kMDItemTextContent == \"\(e)*\"cdw)"
        }.joined(separator: all ? " && " : " || ")
        var query = "(\(termClause))"
        if days > 0 {
            query = "(kMDItemLastUsedDate >= $time.today(-\(days)) || kMDItemFSContentChangeDate >= $time.today(-\(days))) && " + query
        }
        if !types.isEmpty {
            query += " && (" + types.map { "kMDItemContentTypeTree == \"\(escape($0))\"" }.joined(separator: " || ") + ")"
        }
        return run(query, root: root, exclude: exclude, limit: limit)
    }

    /// Echte Bildschirmfotos der letzten Tage, auch wenn sie inzwischen in einem anderen Ordner liegen
    /// (z. B. von einem Aufräum-Skript nach "Bilder/Screenshots/2026-11" verschoben).
    public static func screenCaptures(days: Int, root: URL, exclude: [String], limit: Int = 200) -> [Hit] {
        let d = max(1, days)
        let query = "kMDItemIsScreenCapture == 1 && kMDItemContentCreationDate >= $time.today(-\(d))"
        return run(query, root: root, exclude: exclude, limit: limit)
    }

    /// Dateien, deren Name einen der Begriffe enthält, unabhängig vom Alter.
    public static func names(terms: [String], types: [String], root: URL, exclude: [String], limit: Int = 30) -> [Hit] {
        let words = terms.filter { $0.count >= 4 }.prefix(8)
        guard !words.isEmpty else { return [] }
        var query = "(" + words.map { "kMDItemDisplayName == \"*\(escape($0))*\"cd" }.joined(separator: " || ") + ")"
        if !types.isEmpty {
            query += " && (" + types.map { "kMDItemContentTypeTree == \"\(escape($0))\"" }.joined(separator: " || ") + ")"
        }
        return run(query, root: root, exclude: exclude, limit: 2000).prefix(limit * 4).map { $0 }
    }

    /// Ordner, deren Name alle Begriffe enthält (auch in OneDrive, iCloud Drive & Co.).
    /// Zuletzt benutzte oder geänderte Ordner zuerst.
    public static func folders(terms: [String], root: URL, exclude: [String], limit: Int = 20) -> [Hit] {
        let words = terms.filter { !$0.isEmpty }.prefix(8)
        guard !words.isEmpty else { return [] }
        let names = words.map { "kMDItemDisplayName == \"*\(escape($0))*\"cd" }.joined(separator: " && ")
        let query = "kMDItemContentType == \"public.folder\" && (\(names))"
        return run(query, root: root, exclude: exclude, limit: limit)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "*", with: "")
    }

    /// `textNeedsUse`: Text-/Code-Dateien nur, wenn du sie selbst schon einmal geöffnet hast.
    /// Dateien, die Programme im Hintergrund schreiben (Logs, Journale, CSV-Exporte), haben nie ein
    /// "zuletzt geöffnet"-Datum und tauchen so nicht als Vorschlag auf.
    /// `since`: Cloud-Treffer mit älterem Relevanzdatum fallen weg (für "zuletzt"-Listen; sonst käme jede
    /// frisch synchronisierte Datei als "neu").
    static func run(_ queryString: String, root: URL, exclude: [String], limit: Int, textNeedsUse: Bool = false,
                    since: Date? = nil) -> [Hit] {
        guard let query = MDQueryCreate(kCFAllocatorDefault, queryString as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, [root.path] as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        defer { MDQueryStop(query) }

        let count = MDQueryGetResultCount(query)
        var hits: [Hit] = []
        hits.reserveCapacity(min(count, 2000))
        for i in 0..<min(count, 2000) {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { continue }
            let cloud = CloudFolders.isCloud(path)
            let checked = CloudFolders.excludablePath(path)
            guard !exclude.contains(where: { checked.contains($0) }) else { continue }
            let url = URL(fileURLWithPath: path)
            guard !FileFilter.isJunk(url) else { continue }
            let used = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
            if textNeedsUse && used == nil && FileFilter.isTextLike(url) { continue }
            // In Cloud-Ordnern ist "hinzugefügt" der Zeitpunkt des Synchronisierens, nicht deiner.
            let added = cloud ? nil : MDItemCopyAttribute(item, "kMDItemDateAdded" as CFString) as? Date
            let changed = MDItemCopyAttribute(item, kMDItemFSContentChangeDate) as? Date
            let date = [used, added].compactMap { $0 }.max() ?? changed ?? .distantPast
            if cloud, let since, date < since { continue }
            hits.append(Hit(url: url, modified: date))
        }
        hits.sort { $0.modified > $1.modified }
        return Array(hits.prefix(limit))
    }
}
