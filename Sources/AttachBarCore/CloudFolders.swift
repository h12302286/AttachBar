import Foundation

/// Cloud-Ordner im Benutzerordner: OneDrive, Google Drive, Dropbox, Box (alle unter ~/Library/CloudStorage)
/// und iCloud Drive (~/Library/Mobile Documents/com~apple~CloudDocs). Sie liegen unter /Library/, das die
/// Suche sonst ausschließt, gehören aber zu den eigenen Dateien.
public enum CloudFolders {
    public struct Location: Equatable, Sendable {
        /// Wurzel des Cloud-Ordners, z. B. ".../Library/CloudStorage/OneDrive-Contoso".
        public let root: String
        /// Anzeigename, z. B. "OneDrive (Contoso)" oder "iCloud Drive".
        public let name: String
        /// Pfad innerhalb der Wurzel, beginnt mit "/" (Wurzel selbst: "/").
        public let inner: String
    }

    static let storage = "/Library/CloudStorage/"
    static let iCloud = "/Library/Mobile Documents/com~apple~CloudDocs"

    public static func location(of path: String) -> Location? {
        if let r = path.range(of: iCloud) {
            let root = String(path[..<r.upperBound])
            let rest = String(path[r.upperBound...])
            guard rest.isEmpty || rest.hasPrefix("/") else { return nil }
            return Location(root: root, name: "iCloud Drive", inner: rest.isEmpty ? "/" : rest)
        }
        guard let r = path.range(of: storage) else { return nil }
        let after = path[r.upperBound...]
        let folder = after.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard !folder.isEmpty, !folder.hasPrefix(".") else { return nil }
        let root = String(path[..<r.upperBound]) + folder
        let rest = String(path.dropFirst(root.count))
        return Location(root: root, name: displayName(folder), inner: rest.isEmpty ? "/" : rest)
    }

    public static func isCloud(_ path: String) -> Bool { location(of: path) != nil }

    /// "OneDrive-Contoso" → "OneDrive (Contoso)", "OneDrive2-Contoso Ltd" → "OneDrive (Contoso Ltd)",
    /// "GoogleDrive-name@example.com" → "Google Drive (name@example.com)", "Dropbox" → "Dropbox".
    public static func displayName(_ folder: String) -> String {
        let parts = folder.split(separator: "-", maxSplits: 1).map(String.init)
        var provider = parts.first ?? folder
        while let last = provider.last, last.isNumber { provider.removeLast() }
        let known = ["OneDrive": "OneDrive", "GoogleDrive": "Google Drive", "Dropbox": "Dropbox", "Box": "Box",
                     "pCloud": "pCloud", "ProtonDrive": "Proton Drive", "Nextcloud": "Nextcloud"]
        let pretty = known[provider] ?? provider
        guard parts.count == 2, !parts[1].isEmpty else { return pretty }
        return "\(pretty) (\(parts[1]))"
    }

    /// Teil des Pfads, auf den die Ausschlussregeln wirken: bei Cloud-Dateien nur der Teil im Cloud-Ordner,
    /// damit "/Library/" OneDrive nicht ausschließt, "/node_modules/" darin aber schon.
    public static func excludablePath(_ path: String) -> String {
        guard let loc = location(of: path) else { return path }
        return loc.inner
    }

    /// Ordnerangabe für die Anzeige: "OneDrive (Contoso) › Projekte › 2026" statt des langen Library-Pfads.
    public static func prettyFolder(_ dir: String, home: String) -> String {
        if let loc = location(of: dir) {
            let inner = loc.inner.split(separator: "/").joined(separator: " › ")
            return inner.isEmpty ? loc.name : "\(loc.name) › \(inner)"
        }
        return dir.hasPrefix(home) ? "~" + dir.dropFirst(home.count) : dir
    }
}
