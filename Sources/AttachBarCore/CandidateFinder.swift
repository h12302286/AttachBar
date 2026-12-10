import Foundation
import UniformTypeIdentifiers

public struct Candidate: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let modified: Date
    public let source: SourceKind
    /// Inhaltliche Passung zum Text (0 = keine).
    public var score: Double = 0
    /// Kurzer Grund für die Passung, z. B. "Sticker" oder "Text: rechnung".
    public var hint: String?
    /// Ein Ordner (kein Dokumentpaket): in der Schnellauswahl öffnet er sich, statt eingefügt zu werden.
    public var isFolder: Bool = false

    public init(url: URL, modified: Date, source: SourceKind, score: Double = 0, hint: String? = nil,
                isFolder: Bool = false) {
        self.url = url; self.modified = modified; self.source = source; self.score = score; self.hint = hint
        self.isFolder = isFolder
    }

    public var name: String { url.lastPathComponent }
}

public struct FolderSet: Equatable, Sendable {
    public var screenshots: URL
    public var downloads: URL
    public var pinned: URL?
    /// Wurzel für Spotlight (Standard: Benutzerordner).
    public var home: URL

    public init(screenshots: URL, downloads: URL, pinned: URL?,
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.screenshots = screenshots; self.downloads = downloads; self.pinned = pinned; self.home = home
    }

    public static func standard(pinned: URL?) -> FolderSet {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return FolderSet(screenshots: ScreenshotLocation.resolve(home: home),
                         downloads: home.appendingPathComponent("Downloads", isDirectory: true),
                         pinned: pinned, home: home)
    }

    public func url(for source: SourceKind) -> URL? {
        switch source {
        case .screenshots: return screenshots
        case .downloads: return downloads
        case .pinned: return pinned
        case .spotlight: return nil
        }
    }
}

/// Alles, was die Suche über Text und Bildinhalte wissen muss.
public struct SearchContext: Sendable {
    public var rules: RulesConfig
    public var query: ContentQuery
    public var index: [String: ImageInfo]
    /// Für Bilder ohne Indexeintrag: schneller Sticker-Test. In Tests ersetzbar.
    public var stickerCheck: @Sendable (URL) -> Bool

    public init(rules: RulesConfig, query: ContentQuery = .empty, index: [String: ImageInfo] = [:],
                stickerCheck: @escaping @Sendable (URL) -> Bool = { ImageAnalyzer.isSticker(url: $0) }) {
        self.rules = rules; self.query = query; self.index = index; self.stickerCheck = stickerCheck
    }
}

public enum CandidateFinder {
    /// Einfache Variante: nur Ordner, nach Datum.
    public static func find(category: RulesConfig.Category, folders: FolderSet, limit: Int = 6) -> [Candidate] {
        var rules = RulesConfig.defaults
        rules.spotlight.enabled = false
        rules.alwaysIncludeLatestScreenshot = false
        return find(category: category, folders: folders, context: SearchContext(rules: rules), limit: limit)
    }

    /// Volle Suche: Ordner + Spotlight, Inhaltsranking, Sticker-Filter, neuester Screenshot.
    public static func find(category: RulesConfig.Category, folders: FolderSet, context: SearchContext,
                            limit: Int = 6) -> [Candidate] {
        let allowed = category.fileTypes.compactMap { UTType($0) }
        let rules = context.rules
        var pool: [String: Candidate] = [:]
        func add(_ c: Candidate) {
            let key = c.url.standardizedFileURL.path
            if pool[key] == nil { pool[key] = c }
        }

        for source in category.sources {
            if source == .spotlight {
                guard rules.spotlight.enabled else { continue }
                let types = category.fileTypes
                for hit in SpotlightSearch.recent(types: types, days: rules.spotlight.days, root: folders.home,
                                                  exclude: rules.spotlight.excludePathContains, limit: 300) {
                    add(Candidate(url: hit.url, modified: hit.modified, source: .spotlight))
                }
                let words = context.query.terms.flatMap { $0 }
                for hit in SpotlightSearch.matching(terms: words, types: types, days: 365, root: folders.home,
                                                    exclude: rules.spotlight.excludePathContains) {
                    add(Candidate(url: hit.url, modified: hit.modified, source: .spotlight))
                }
            } else if let dir = folders.url(for: source) {
                scan(dir: dir, source: source, allowed: allowed).forEach(add)
                if source == .screenshots, rules.spotlight.enabled {
                    for hit in SpotlightSearch.screenCaptures(days: rules.spotlight.days, root: folders.home,
                                                              exclude: rules.spotlight.excludePathContains) {
                        add(Candidate(url: hit.url, modified: hit.modified, source: .screenshots))
                    }
                }
            }
        }
        // Screenshots und Kamerafotos: das Datum im Namen ist das echte (Verschieben ändert das Ablegedatum)
        for (k, c) in pool {
            if let d = DateHint.dateInName(c.name), c.source == .screenshots || isScreenshot(c.url) {
                pool[k] = Candidate(url: c.url, modified: d, source: c.source)
            }
        }

        var list = Array(pool.values).filter { matches($0.url, allowed: allowed) }
        list.sort { $0.modified > $1.modified }

        if category.requires == "sticker" {
            var checked = 0
            list = list.filter { c in
                if let info = context.index[c.url.path] { return info.isSticker || hasStickerTag(info) }
                if c.name.lowercased().contains("sticker") { return true }
                checked += 1
                return checked <= 150 && context.stickerCheck(c.url)
            }
        }

        Ranker.rank(&list, index: context.index, query: context.query)
        var result = Array(list.prefix(limit))

        // Neuester Screenshot als Zusatz, nur wenn der Text nichts Bestimmtes beschreibt (kein Inhalt, keine Zeit,
        // kein Foto). Sonst würde er echte Treffer verdrängen.
        let specific = (result.first?.score ?? 0) > 0 || context.query.dates != nil || context.query.prefersPhotos
        if rules.alwaysIncludeLatestScreenshot, category.requires == nil, !specific,
           allowed.contains(where: { UTType.png.conforms(to: $0) }),
           let latest = scan(dir: folders.screenshots, source: .screenshots, allowed: [.image]).max(by: { $0.modified < $1.modified }),
           !result.contains(where: { $0.url.standardizedFileURL == latest.url.standardizedFileURL }) {
            if result.count >= limit { result.removeLast() }
            result.insert(latest, at: min(1, result.count))   // direkt hinter dem besten Treffer
        }
        return result
    }

    static func hasStickerTag(_ info: ImageInfo) -> Bool {
        info.aiTags?.contains(where: { $0.hasPrefix("sticker") }) ?? false
    }

    static let keys: [URLResourceKey] = [.contentModificationDateKey, .addedToDirectoryDateKey, .isRegularFileKey,
                                         .contentTypeKey, .isHiddenKey]

    static func matches(_ url: URL, allowed: [UTType]) -> Bool {
        guard !allowed.isEmpty else { return true }
        guard let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
                ?? UTType(filenameExtension: url.pathExtension) else { return false }
        return allowed.contains { type.conforms(to: $0) }
    }

    static func scan(dir: URL, source: SourceKind, allowed: [UTType]) -> [Candidate] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        return items.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)),
                  v.isRegularFile == true, v.isHidden != true,
                  let type = v.contentType,
                  allowed.isEmpty || allowed.contains(where: { type.conforms(to: $0) })
            else { return nil }
            if source == .screenshots && !isScreenshot(url) { return nil }
            if FileFilter.isJunk(url) { return nil }
            // Downloads behalten oft das alte Änderungsdatum vom Server: das Ablegedatum zählt mehr.
            let date = [v.addedToDirectoryDate, v.contentModificationDate].compactMap { $0 }.max() ?? .distantPast
            return Candidate(url: url, modified: date, source: source)
        }
    }

    /// Echte macOS-Screenshots tragen das xattr kMDItemIsScreenCapture.
    /// Fallback auf den Dateinamen, falls das Attribut fehlt (z. B. nach Kopieren).
    public static func isScreenshot(_ url: URL) -> Bool {
        let attr = "com.apple.metadata:kMDItemIsScreenCapture"
        if getxattr(url.path, attr, nil, 0, 0, 0) > 0 { return true }
        let name = url.lastPathComponent.lowercased()
        return name.hasPrefix("screenshot") || name.hasPrefix("bildschirmfoto")
            || name.hasPrefix("screen shot")
    }
}

extension CandidateFinder {
    /// Freie Suche fürs Schnellauswahl-Fenster: jedes getippte Wort (oder eines seiner Synonyme) muss im Namen
    /// oder Inhalt vorkommen; Bildinhalte aus dem Index zählen mit ("himmel" findet Fotos mit Label "sky").
    /// Zeitangaben ("gestern", "montag") sind keine Suchwörter, sondern grenzen die Zeit ein.
    public static func search(_ text: String, folders: FolderSet, context: SearchContext, limit: Int = 40,
                              now: Date = Date()) -> [Candidate] {
        let rules = context.rules
        let dates = DateHint.range(in: text, now: now)
        let synonyms = ContentQuery.synonymTable(rules)
        let words = KeywordIntentClassifier.tokenize(text).filter { dates == nil || !DateHint.words.contains($0) }
        guard !words.isEmpty || dates != nil else { return [] }
        let groups = words.map { ContentQuery.expand($0, synonyms: synonyms) }
        let query = ContentQuery(terms: groups, dates: dates, prefersPhotos: ContentQuery.mentionsPhoto(words))

        var pool: [String: Candidate] = [:]
        func add(_ c: Candidate) {
            let key = c.url.standardizedFileURL.path
            if pool[key] == nil || pool[key]?.source == .spotlight { pool[key] = c }
        }
        if rules.spotlight.enabled, !words.isEmpty {
            for hit in SpotlightSearch.matching(terms: words, types: [], days: 0, root: folders.home,
                                                exclude: rules.spotlight.excludePathContains, all: true, limit: 400)
            where !isNoise(hit.url) && !isPlainFolder(hit.url) {
                add(Candidate(url: hit.url, modified: hit.modified, source: .spotlight))
            }
        }
        // Bildindex: Inhalt (Labels, Text im Bild, Beschreibung) mit Synonymen
        for (path, info) in context.index {
            let name = KeywordIntentClassifier.normalize((path as NSString).lastPathComponent)
            guard groups.allSatisfy({ Ranker.termScore($0, name: name, compactName: "", info: info).0 > 0 }),
                  FileManager.default.fileExists(atPath: path) else { continue }
            let url = URL(fileURLWithPath: path)
            add(Candidate(url: url, modified: Date(timeIntervalSince1970: info.modified), source: .spotlight))
        }
        // Ordner direkt durchsuchen (falls Spotlight fehlt oder noch nicht indexiert hat)
        for source in [SourceKind.screenshots, .downloads, .pinned] {
            guard let dir = folders.url(for: source) else { continue }
            for c in scan(dir: dir, source: source, allowed: []) {
                let name = KeywordIntentClassifier.normalize(c.name)
                let compact = String(name.filter { $0.isLetter || $0.isNumber })
                if words.isEmpty {
                    if let dates, dates.contains(Ranker.captureDate(c)) { add(c) }
                    continue
                }
                guard groups.allSatisfy({ g in g.contains { name.contains($0) || compact.contains($0) } }) else { continue }
                add(c)
            }
        }
        var list = Array(pool.values)
        Ranker.rank(&list, index: context.index, query: query)
        return Array(list.prefix(limit))
    }

    /// Dateien, die in einer Suche nach Bildern und Dokumenten nie gemeint sind (Bibliotheken, Programmdaten).
    static func isNoise(_ url: URL) -> Bool {
        let p = url.path
        return ["/site-packages/", "/venv/", "/.venv/", "/node_modules/", ".musiclibrary/", "/Music/Music/",
                "/__pycache__/", "/dist-packages/"].contains { p.contains($0) }
    }
}
// MARK: - Ordner

extension CandidateFinder {
    /// Ein echter Ordner, kein Paket wie .app, .pages oder .key (die gelten als Datei).
    public static func isPlainFolder(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return v.isDirectory == true && v.isPackage != true
    }

    /// Ordner, deren Name zu allen getippten Wörtern passt, auch in OneDrive, iCloud Drive & Co.
    /// Genauer Name vor Namensanfang vor "kommt vor", innerhalb davon zuletzt benutzt zuerst.
    public static func searchFolders(_ text: String, folders: FolderSet, rules: RulesConfig, limit: Int = 5) -> [Candidate] {
        guard rules.spotlight.enabled else { return [] }
        let words = KeywordIntentClassifier.tokenize(text)
        guard !words.isEmpty else { return [] }
        let hits = SpotlightSearch.folders(terms: words, root: folders.home,
                                           exclude: rules.spotlight.excludePathContains, limit: 200)
        let wanted = KeywordIntentClassifier.normalize(text).trimmingCharacters(in: .whitespaces)
        let ranked = hits.filter { !isNoise($0.url) }.map { hit -> (Candidate, Int) in
            let name = KeywordIntentClassifier.normalize(hit.url.lastPathComponent)
            let fit = name == wanted ? 3 : name.hasPrefix(wanted) ? 2 : 1
            return (Candidate(url: hit.url, modified: hit.modified, source: .spotlight, isFolder: true), fit)
        }
        return ranked.sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.modified > b.0.modified }
            .prefix(limit).map { $0.0 }
    }

    /// Inhalt eines Ordners: ohne Suchtext die direkten Einträge (neueste zuerst, Unterordner dabei),
    /// mit Suchtext alles darunter, dessen Name oder Inhalt passt.
    public static func contents(of folder: URL, query text: String, rules: RulesConfig, limit: Int = 200) -> [Candidate] {
        let words = KeywordIntentClassifier.tokenize(text)
        let cloud = CloudFolders.isCloud(folder.path)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .addedToDirectoryDateKey, .isDirectoryKey,
                                      .isPackageKey, .isHiddenKey]
        var pool: [String: Candidate] = [:]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        for url in items {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isHidden != true,
                  !FileFilter.isJunk(url) else { continue }
            let isFolder = v.isDirectory == true && v.isPackage != true
            let added = cloud ? nil : v.addedToDirectoryDate
            let date = [added, v.contentModificationDate].compactMap { $0 }.max() ?? .distantPast
            if !words.isEmpty {
                let name = KeywordIntentClassifier.normalize(url.lastPathComponent)
                guard words.allSatisfy({ name.contains($0) }) else { continue }
            }
            pool[url.standardizedFileURL.path] = Candidate(url: url, modified: date, source: .pinned, isFolder: isFolder)
        }
        if !words.isEmpty, rules.spotlight.enabled {
            for hit in SpotlightSearch.matching(terms: words, types: [], days: 0, root: folder,
                                                exclude: rules.spotlight.excludePathContains, all: true, limit: 400)
            where !isNoise(hit.url) {
                let key = hit.url.standardizedFileURL.path
                guard pool[key] == nil else { continue }
                pool[key] = Candidate(url: hit.url, modified: hit.modified, source: .spotlight,
                                      isFolder: isPlainFolder(hit.url))
            }
        }
        // Mit Suchtext: Treffer im Namen vor Treffern nur im Inhalt
        func inName(_ c: Candidate) -> Bool {
            let name = KeywordIntentClassifier.normalize(c.name)
            return words.allSatisfy { name.contains($0) }
        }
        return pool.values.map { ($0, words.isEmpty || inName($0)) }
            .sorted { a, b in a.1 != b.1 ? a.1 : a.0.modified > b.0.modified }
            .prefix(limit).map { $0.0 }
    }
}
