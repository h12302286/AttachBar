import CryptoKit
import Foundation

/// Kleine Dateien (To-dos, Termine, Meeting-Vorbereitungen) verschlüsselt speichern, mit demselben Schlüssel wie das
/// Gedächtnis (AES-GCM, 256 Bit; der Schlüssel liegt im Schlüsselbund).
enum SealedStore {
    private static let lock = NSLock()

    /// Nil, solange der Schlüsselbund gesperrt ist. Ein neuer Schlüssel entsteht nur, wenn sicher noch keiner da ist.
    static func key() -> SymmetricKey? {
        lock.lock(); defer { lock.unlock() }
        guard !Keychain.isLocked else { return nil }
        if let b64 = Keychain.get("memory-key"), let data = Data(base64Encoded: b64), data.count == 32 { return SymmetricKey(data: data) }
        let k = SymmetricKey(size: .bits256)
        Keychain.set(k.withUnsafeBytes { Data($0) }.base64EncodedString(), account: "memory-key")
        return k
    }

    enum Loaded<T> { case value(T), none, locked }

    /// Liest `name`.sealed. Eine unverschlüsselte `name`.json aus älteren Versionen wird übernommen und danach gelöscht.
    static func load<T: Codable>(_ type: T.Type, _ name: String) -> Loaded<T> {
        guard let key = key() else { return .locked }
        let old = AppSettings.supportDir.appendingPathComponent(name + ".json")
        if let d = try? Data(contentsOf: file(name)), let box = try? AES.GCM.SealedBox(combined: d),
           let plain = try? AES.GCM.open(box, using: key), let v = try? JSONDecoder().decode(T.self, from: plain) {
            return .value(v)
        }
        guard let d = try? Data(contentsOf: old), let v = try? JSONDecoder().decode(T.self, from: d) else { return .none }
        if save(v, name) { try? FileManager.default.removeItem(at: old) }
        return .value(v)
    }

    @discardableResult
    static func save<T: Codable>(_ value: T, _ name: String) -> Bool {
        guard let key = key(), let plain = try? JSONEncoder().encode(value),
              let sealed = try? AES.GCM.seal(plain, using: key).combined else { return false }
        do {
            try AppSettings.prepareSupportDir()
            try sealed.write(to: file(name), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(name).path)
            return true
        } catch { return false }
    }

    static func delete(_ name: String) { try? FileManager.default.removeItem(at: file(name)) }

    private static func file(_ name: String) -> URL { AppSettings.supportDir.appendingPathComponent(name + ".sealed") }
}
