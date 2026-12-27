import AttachBarCore
import CoreGraphics
import Foundation
import Security

/// Geheimnisse (API-Schlüssel, Outlook-Anmeldung, Schlüssel fürs Gedächtnis) im macOS-Schlüsselbund.
///
/// Alles liegt in EINEM Eintrag: Ohne Apple Developer ID bindet macOS den Zugriff an den genauen Build. Nach jedem
/// Update fragt der Schlüsselbund deshalb einmal nach, und mit einem Eintrag bleibt es bei einem Dialog.
/// Bis der Zugriff erlaubt ist, ist der Zustand `locked`: nichts wird neu angelegt oder überschrieben.
/// Frühere Versionen nutzten secrets.json; die Datei wird übernommen und erst nach erfolgreichem Zurücklesen gelöscht.
enum Keychain {
    /// Wird (auf dem Hauptthread) gemeldet, sobald der Schlüsselbund lesbar ist.
    static let didUnlock = Notification.Name("AttachBarKeychainDidUnlock")

    /// Eigener Eintrag je Bundle-ID. Nil bei Testläufen (nacktes Binary, Testkopien): dann bleibt alles im Speicher, der
    /// Schlüsselbund wird nicht angefasst.
    private static let service = StorageScope.current.keychainService
    private static let account = "secrets"
    private static let lock = NSLock()
    private static let dialogLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String]?
    /// Änderungen, solange der Schlüsselbund gesperrt ist (nil: löschen).
    nonisolated(unsafe) private static var pending: [String: String?] = [:]
    /// Lesen ohne Dialog war nicht erlaubt: erst wieder über `unlock()` versuchen.
    nonisolated(unsafe) private static var needsDialog = false
    nonisolated(unsafe) private static var declined = false

    private static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Bildschirm entsperrt: noch einmal fragen, wenn der Dialog vorher gar nicht erscheinen konnte.
    static func screenUnlocked() {
        lock.lock(); let no = declined; lock.unlock()
        if !no, isLocked { unlock() }
    }
    /// Die alte Datei ist noch in Gebrauch, weil der Schlüsselbund nicht beschreibbar war.
    nonisolated(unsafe) private static var usesFile = false

    private static var oldFile: URL { AppSettings.supportDir.appendingPathComponent("secrets.json") }

    // MARK: Lesen und Ändern

    static var isLocked: Bool {
        lock.lock(); defer { lock.unlock() }
        loadQuietly()
        return cache == nil
    }

    static var isInKeychain: Bool {
        lock.lock(); defer { lock.unlock() }
        return cache != nil && !usesFile && service != nil
    }

    static func get(_ name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        loadQuietly()
        if let change = pending[name] { return change }
        return cache?[name]
    }

    static func set(_ value: String?, account name: String) {
        lock.lock()
        loadQuietly()
        let v = value.flatMap { $0.isEmpty ? nil : $0 }
        guard var dict = cache else {
            pending[name] = .some(v)
            lock.unlock()
            unlock()
            return
        }
        if dict[name] != v {
            dict[name] = v
            cache = dict
            store(dict)
        }
        lock.unlock()
    }

    /// Fragt im Hintergrund nach dem Zugriff (macOS zeigt dabei seinen Dialog). Ohne Wirkung, wenn schon lesbar.
    /// Testfassungen fragen nur, wenn der Nutzer selbst darauf klickt (`asked`).
    static func unlock(asked: Bool = false) {
        guard service != nil, asked || StorageScope.current.mayAsk else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard dialogLock.try() else { return }   // es ist schon ein Dialog offen
            defer { dialogLock.unlock() }
            // Hinter dem Sperrbildschirm lehnt macOS sofort ab, ohne zu fragen: warten, bis entsperrt ist (`screenUnlocked`)
            guard isLocked, !screenIsLocked else { return }
            let (status, dict) = read(interactive: true)
            guard status == errSecSuccess, let dict else {
                // Wer selbst abbricht, wird bis zum nächsten Start nicht wieder von allein gefragt.
                lock.lock(); declined = !screenIsLocked; lock.unlock()
                return
            }
            lock.lock()
            adopt(dict)
            lock.unlock()
            DispatchQueue.main.async { NotificationCenter.default.post(name: didUnlock, object: nil) }
        }
    }

    // MARK: Intern (unter `lock`)

    /// Ohne Dialog laden. Ist eine Erlaubnis nötig, bleibt `cache` leer.
    private static func loadQuietly() {
        guard cache == nil, !needsDialog else { return }
        guard service != nil else { cache = [:]; return }
        let (status, stored) = read(interactive: false)
        let old = readOldFile()
        switch status {
        case errSecSuccess:
            guard let stored else { needsDialog = true; return }
            // Beides da: zuletzt lief eine alte Version, ihre Werte sind neuer
            adopt(stored.merging(old ?? [:]) { _, new in new }, changed: old != nil)
            if old != nil, read(interactive: false).1 == cache { removeOldFile() }
        case errSecItemNotFound:
            cache = old ?? [:]
            guard let old else { return }
            if store(old), read(interactive: false).1 == old { removeOldFile() } else { usesFile = true }
        default:
            if let old { cache = old; usesFile = true } else { needsDialog = true }
        }
    }

    private static func adopt(_ dict: [String: String], changed: Bool = false) {
        var d = dict
        for (k, v) in pending { d[k] = v }
        let write = changed || !pending.isEmpty
        pending = [:]
        cache = d
        if write { store(d) }
    }

    @discardableResult
    private static func store(_ dict: [String: String]) -> Bool {
        guard let service else { return true }
        let query = query(service)
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: .sortedKeys) else { return false }
        if usesFile {
            try? data.write(to: oldFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: oldFile.path)
            return false
        }
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData] = data
            q[kSecAttrLabel] = "AttachBar"
            q[kSecAttrDescription] = "AttachBar keys"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    private static func query(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private static func read(interactive: Bool) -> (OSStatus, [String: String]?) {
        guard let service else { return (errSecItemNotFound, nil) }
        if !interactive { SecKeychainSetUserInteractionAllowed(false) }
        defer { if !interactive { SecKeychainSetUserInteractionAllowed(true) } }
        var q = query(service)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        let dict = (out as? Data).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
        return (status, dict)
    }

    private static func readOldFile() -> [String: String]? {
        guard let data = try? Data(contentsOf: oldFile) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: String]
    }

    private static func removeOldFile() { try? FileManager.default.removeItem(at: oldFile) }
}
