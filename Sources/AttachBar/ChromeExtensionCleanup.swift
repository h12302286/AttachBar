import Foundation

/// Die Chrome-Erweiterung wurde entfernt. Räumt ihre Registrierung in den Browsern und den Erweiterungsordner auf,
/// damit Chrome AttachBar nicht mehr startet.
enum ChromeExtensionCleanup {
    static let hostName = "local.attachbar"

    static func run() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dirs = ["Google/Chrome", "Google/Chrome Beta", "Google/Chrome Canary", "Chromium", "BraveSoftware/Brave-Browser",
                    "Microsoft Edge", "Vivaldi", "Arc/User Data", "Dia/User Data"]
        for d in dirs {
            let f = base.appendingPathComponent(d).appendingPathComponent("NativeMessagingHosts/\(hostName).json")
            if fm.fileExists(atPath: f.path) { try? fm.removeItem(at: f) }
        }
        try? fm.removeItem(at: AppSettings.supportDir.appendingPathComponent("ChromeExtension", isDirectory: true))
    }
}
