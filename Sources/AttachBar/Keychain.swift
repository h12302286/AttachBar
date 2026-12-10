import Foundation
import Security

/// Ablage für API-Schlüssel.
///
/// Früher im Anmelde-Schlüsselbund. Bei selbst signierten Apps bindet macOS solche Einträge aber an den genauen
/// Build (cdhash); nach jedem Update fragt der Schlüsselbund neu nach und blockiert so lange. Deshalb liegen die
/// Schlüssel jetzt in einer Datei, die nur der eigene Benutzer lesen darf (Rechte 600), so wie es z. B. gcloud
/// macht. Alte Einträge aus dem Schlüsselbund werden einmal übernommen und dort gelöscht.
enum Keychain {
    static let service = "local.attachbar.AttachBar"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String]?

    private static var fileURL: URL { AppSettings.supportDir.appendingPathComponent("secrets.json") }

    private static func load() -> [String: String] {
        if let c = cache { return c }
        let data = (try? Data(contentsOf: fileURL)) ?? Data()
        let c = (try? JSONSerialization.jsonObject(with: data) as? [String: String]) ?? [:]
        cache = c
        return c
    }

    private static func save(_ dict: [String: String]) {
        cache = dict
        let fm = FileManager.default
        try? fm.createDirectory(at: AppSettings.supportDir, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        // Erst mit Rechten 600 anlegen, dann schreiben: der Inhalt ist nie für andere lesbar
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        try? data.write(to: fileURL)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    static func get(_ account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return load()[account]
    }

    static func set(_ value: String?, account: String) {
        lock.lock(); defer { lock.unlock() }
        var dict = load()
        if let value, !value.isEmpty { dict[account] = value } else { dict.removeValue(forKey: account) }
        save(dict)
        deleteLegacy(account)
    }

    /// Einmal beim Start (im Hintergrund): Schlüssel aus dem alten Schlüsselbund-Eintrag übernehmen.
    /// Das kann ein letztes Mal einen Systemdialog auslösen.
    static func warmUp(_ accounts: [String]) {
        for a in accounts where get(a) == nil {
            if let v = readLegacy(a) { set(v, account: a) }
        }
    }

    private static func readLegacy(_ account: String) -> String? {
        let q: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func deleteLegacy(_ account: String) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(q as CFDictionary)
    }
}
