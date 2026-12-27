import Foundation

/// Namen der temporären Datenbank-Kopien: "attachbar-<pid>-<UUID>", früher "attachbar-<UUID>".
public enum TempCopies {
    /// Prozess, dem die Kopie gehört. 0: altes Format ohne Prozess. Nil: gehört nicht AttachBar.
    public static func owner(of name: String) -> Int32? {
        guard name.hasPrefix("attachbar-") else { return nil }
        let rest = String(name.dropFirst("attachbar-".count))
        if UUID(uuidString: rest) != nil { return 0 }
        guard let dash = rest.firstIndex(of: "-"), let pid = Int32(rest[..<dash]), pid > 0,
              UUID(uuidString: String(rest[rest.index(after: dash)...])) != nil else { return nil }
        return pid
    }
}
