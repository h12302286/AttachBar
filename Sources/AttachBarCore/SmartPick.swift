import Foundation
import UniformTypeIdentifiers

/// Was die Schnellauswahl (⌥ Leertaste) zeigt, bevor etwas gesucht wird: die zuletzt entstandenen oder
/// benutzten Dateien (Screenshots, Downloads, Fotos, Dokumente), die neueste zuerst. Alles andere über die Suche.
public enum SmartPick {
    /// Dateitypen, die man anhängt (Bilder, Videos, Dokumente). Programmcode und Daten nicht.
    public static let types = ["public.image", "public.movie", "com.adobe.pdf", "public.composite-content",
                               "public.spreadsheet", "public.presentation", "public.plain-text", "public.audio"]
    static let codeExtensions: Set<String> = ["py", "js", "ts", "tsx", "jsx", "swift", "json", "sh", "zsh", "css", "html",
                                              "htm", "xml", "yml", "yaml", "log", "plist", "c", "h", "m", "cpp", "java",
                                              "kt", "rb", "go", "rs", "toml", "lock", "ipynb", "sql", "env", "ini", "cfg"]

    public static func isAttachable(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if codeExtensions.contains(ext) { return false }
        let p = url.path
        if p.contains("/Library/") || p.contains("/.") || p.contains(".app/") { return false }
        return !CandidateFinder.isNoise(url)
    }

    /// "Bericht (1).pdf", "Bericht Kopie.pdf", "Bericht copy.pdf" -> "bericht.pdf"
    static func original(_ name: String) -> String? {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        let stripped = base.replacingOccurrences(of: "\\s*(\\(\\d+\\)|kopie|copy)( \\d+)?$", with: "",
                                                 options: [.regularExpression, .caseInsensitive])
        guard stripped != base, !stripped.isEmpty else { return nil }
        return (ext.isEmpty ? stripped : stripped + "." + ext).lowercased()
    }

    static func isImage(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return t.conforms(to: .image)
    }

    /// Die neuesten Dateien, die neueste zuerst; Kopien "(1)" nur, wenn das Original fehlt.
    public static func recent(_ pool: [Candidate], now: Date = Date(), limit: Int = 40) -> [Candidate] {
        let names = Set(pool.map { $0.name.lowercased() })
        func date(_ c: Candidate) -> Date { min(Ranker.captureDate(c), now) }
        return pool
            .filter { c in original(c.name).map { !names.contains($0) } ?? true }
            .sorted { date($0) > date($1) }
            .prefix(limit)
            .map { $0 }
    }

    /// Kandidaten: kürzlich benutzte Dateien (Spotlight, 21 Tage), Bildschirmfotos, Downloads und angeheftete Ordner.
    public static func pool(folders: FolderSet, rules: RulesConfig) -> [Candidate] {
        var pool: [String: Candidate] = [:]
        func add(_ c: Candidate) {
            guard isAttachable(c.url) else { return }
            let key = c.url.standardizedFileURL.path
            if let old = pool[key], old.source != .spotlight { return }
            pool[key] = c
        }
        let exclude = rules.spotlight.excludePathContains
        if rules.spotlight.enabled {
            for hit in SpotlightSearch.recent(types: types, days: 21, root: folders.home, exclude: exclude, limit: 400) {
                add(Candidate(url: hit.url, modified: hit.modified, source: .spotlight))
            }
            for hit in SpotlightSearch.screenCaptures(days: 14, root: folders.home, exclude: exclude, limit: 100) {
                add(Candidate(url: hit.url, modified: hit.modified, source: .screenshots))
            }
        }
        for source in [SourceKind.screenshots, .downloads, .pinned] {
            guard let dir = folders.url(for: source) else { continue }
            for c in CandidateFinder.scan(dir: dir, source: source, allowed: []) { add(c) }
        }
        // Screenshots und Kamerafotos: Datum aus dem Namen
        return pool.values.map { c in
            if isImage(c.url), let d = DateHint.dateInName(c.name) { return Candidate(url: c.url, modified: d, source: c.source) }
            return c
        }
    }
}
