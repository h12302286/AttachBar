import Foundation

public enum ScreenshotLocation {
    /// Liest `defaults read com.apple.screencapture location`. Fallback: Schreibtisch.
    public static func resolve(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let desktop = home.appendingPathComponent("Desktop", isDirectory: true)
        guard let raw = readDefaults(), !raw.isEmpty else { return desktop }
        let expanded = (raw as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
            return desktop
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    static func readDefaults() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["read", "com.apple.screencapture", "location"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
