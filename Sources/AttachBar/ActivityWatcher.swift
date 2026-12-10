import AppKit
import ApplicationServices
import AttachBarCore

/// Der "Wächter": schaut alle paar Sekunden, welches Fenster vorne ist, und merkt sich dessen sichtbaren Text
/// (Webseite, Chat, Mail) sowie die Nachrichten, die man selbst abgeschickt hat. So kennt die Vervollständigung
/// auch, was man vor ein paar Minuten in einer anderen App gesehen hat.
///
/// Datenschutz: kein Tastatur-Mitschnitt (gelesen wird nur, was im Fenster steht, über die Bedienungshilfen),
/// nichts auf der Platte, nichts im Log. Alles verfällt nach 20 Minuten und wird beim Sperren, Ruhezustand oder
/// Ausschalten sofort gelöscht. Ausgeschlossene Apps und Passwortfelder werden nie gelesen.
@MainActor
final class ActivityWatcher {
    private let settings = AppSettings.shared
    private(set) var memory = RecentActivity()
    private var timer: Timer?
    private var lastKey = ""
    private var lastCapture: [String: Date] = [:]
    private var capturing = false
    private var observers: [NSObjectProtocol] = []

    private var pasteboardCount = NSPasteboard.general.changeCount
    private var lastTabs = Date.distantPast
    private var lastFiles = Date.distantPast
    private var tabsBusy = false
    /// Browser, die das Steuern per AppleScript abgelehnt haben (bis zum Neustart nicht mehr fragen).
    private var tabsDenied = Set<String>()
    private static let scriptQueue = DispatchQueue(label: "attachbar.tabs", qos: .utility)

    /// Fenster, das vorne bleibt, wird so oft neu gelesen (neue Chatnachrichten, gescrollte Seite).
    private let refresh: TimeInterval = 10

    var isOn: Bool { settings.assistantEnabled && settings.assistantUseHistory && !settings.isPaused }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.5
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.forget() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.forget() }
            })
    }

    func forget() {
        memory.clear()
        lastCapture.removeAll()
        lastKey = ""
    }

    /// Abgeschickte eigene Nachricht (Feld war gefüllt und ist jetzt leer).
    func recordWrote(app: String, title: String, text: String) {
        guard isOn else { return }
        memory.add(.init(kind: .wrote, app: app, title: title, text: text, at: Date()))
    }

    private func tick() {
        guard isOn, Permissions.isTrusted else {
            if !memory.entries.isEmpty { forget() }
            return
        }
        memory.prune()
        checkPasteboard()
        refreshTabsAndFiles()
        guard !capturing, let front = NSWorkspace.shared.frontmostApplication,
              let bundleID = front.bundleIdentifier,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !settings.assistantExcludedSet.contains(bundleID) else { return }
        let pid = front.processIdentifier
        let appName = (front.localizedName ?? bundleID).filter { !["\u{200E}", "\u{200F}"].contains($0) }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.1)
        guard let window = ax.element(kAXFocusedWindowAttribute) else { return }
        let title = ((window.attribute(kAXTitleAttribute) as String?) ?? "").filter { !["\u{200E}", "\u{200F}"].contains($0) }
        let key = bundleID + "\u{1}" + title
        let now = Date()
        if key == lastKey, let last = lastCapture[key], now.timeIntervalSince(last) < refresh { return }
        lastKey = key
        lastCapture[key] = now
        if lastCapture.count > 100 { lastCapture = lastCapture.filter { now.timeIntervalSince($0.value) < 1200 } }

        capturing = true
        let isBrowser = FocusMonitor.browserBundleIDs.contains(bundleID)
        Task.detached(priority: .utility) { [weak self] in
            let text = ScreenContext.read(pid: pid, budget: 0.2, limit: 3000)
            let url = isBrowser ? Self.pageURL(pid: pid) : ""
            await self?.store(app: appName, title: title, text: text, url: url)
        }
    }

    private func store(app: String, title: String, text: String, url: String) {
        capturing = false
        guard isOn else { return }
        memory.add(.init(kind: .seen, app: app, title: title, text: text, at: Date(), url: url))
    }

    // MARK: Zwischenablage

    /// Neu Kopiertes merken (Text, Links). Passwortmanager markieren ihre Einträge als "concealed": nie lesen.
    private func checkPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != pasteboardCount else { return }
        pasteboardCount = pb.changeCount
        let types = Set((pb.types ?? []).map(\.rawValue))
        let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
                      "com.agilebits.onepassword", "com.bitwarden.desktop"]
        guard types.isDisjoint(with: secret), let text = pb.string(forType: .string) else { return }
        let front = NSWorkspace.shared.frontmostApplication
        if let id = front?.bundleIdentifier, settings.assistantExcludedSet.contains(id) { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return }
        let app = (front?.localizedName ?? "").filter { !["\u{200E}", "\u{200F}"].contains($0) }
        let isURL = trimmed.hasPrefix("http") && !trimmed.contains(" ")
        memory.add(.init(kind: .copied, app: app, title: "", text: String(trimmed.prefix(1500)), at: Date(),
                         url: isURL ? trimmed : ""))
    }

    // MARK: Offene Tabs und zuletzt benutzte Dateien

    private static let scriptable: [(id: String, safari: Bool)] = [
        ("com.apple.Safari", true), ("com.google.Chrome", false), ("company.thebrowser.Browser", false),
        ("com.brave.Browser", false), ("com.microsoft.edgemac", false),
    ]

    private func refreshTabsAndFiles() {
        let now = Date()
        if settings.assistantUseTabs, !tabsBusy, now.timeIntervalSince(lastTabs) > 30 {
            lastTabs = now
            // Nur Browser, die laufen (ein Skript würde sonst den Browser starten)
            let running = Self.scriptable.filter { b in
                !tabsDenied.contains(b.id) && !NSRunningApplication.runningApplications(withBundleIdentifier: b.id).isEmpty
            }
            if !running.isEmpty {
                tabsBusy = true
                Self.scriptQueue.async { [weak self] in
                    var tabs: [RecentActivity.Tab] = []
                    var denied: [String] = []
                    for b in running {
                        let (list, refused) = Self.readTabs(bundleID: b.id, safari: b.safari)
                        tabs += list
                        if refused { denied.append(b.id) }
                    }
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.tabsBusy = false
                        self.tabsDenied.formUnion(denied)
                        if self.isOn && self.settings.assistantUseTabs { self.memory.tabs = Array(tabs.prefix(150)) }
                    }
                }
            }
        }
        if settings.assistantUseFiles, now.timeIntervalSince(lastFiles) > 120 {
            lastFiles = now
            let exclude = settings.rules.spotlight.excludePathContains
            Task.detached(priority: .utility) { [weak self] in
                let files = Self.recentFiles(exclude: exclude)
                await self?.setFiles(files)
            }
        }
    }

    private func setFiles(_ files: [RecentActivity.FileItem]) {
        if isOn && settings.assistantUseFiles { memory.files = files }
    }

    /// Titel und Adressen aller Tabs per AppleScript (macOS fragt beim ersten Mal nach Erlaubnis).
    nonisolated static func readTabs(bundleID: String, safari: Bool) -> ([RecentActivity.Tab], Bool) {
        let titleProp = safari ? "name" : "title"
        let source = """
        set out to ""
        tell application id "\(bundleID)"
            repeat with w in windows
                try
                    set ts to \(titleProp) of every tab of w
                    set us to URL of every tab of w
                    repeat with i from 1 to count of ts
                        set out to out & (item i of ts as text) & tab & (item i of us as text) & linefeed
                    end repeat
                end try
            end repeat
        end tell
        return out
        """
        var err: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue else {
            let code = (err?[NSAppleScript.errorNumber] as? Int) ?? 0
            return ([], code == -1743 || code == -1744)
        }
        let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName ?? "Browser"
        let tabs = result.split(separator: "\n").compactMap { line -> RecentActivity.Tab? in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[1].hasPrefix("http") else { return nil }
            return RecentActivity.Tab(browser: name, title: parts[0], url: parts[1])
        }
        return (tabs, false)
    }

    /// Dateien, die in den letzten 3 Tagen geöffnet wurden (Spotlight), ohne Systemordner, neueste zuerst.
    nonisolated static func recentFiles(exclude: [String]) -> [RecentActivity.FileItem] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", NSHomeDirectory(), "kMDItemLastUsedDate >= $time.today(-3) && kMDItemContentType != public.folder"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let paths = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n").map(String.init)
            .filter { path in
                !path.contains("/Library/") && !path.contains("/.") && !path.contains(".app/") && !path.hasSuffix(".app")
                    && !exclude.contains { !$0.isEmpty && path.contains($0) }
            }
            .prefix(400)
        var items: [RecentActivity.FileItem] = []
        for path in paths {
            guard let md = MDItemCreate(nil, path as CFString),
                  let used = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date else { continue }
            let url = URL(fileURLWithPath: path)
            let folder = url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            items.append(.init(name: url.lastPathComponent, folder: folder, used: used))
        }
        return Array(items.sorted { $0.used > $1.used }.prefix(40))
    }

    /// Adresse des Tabs vorne: AXDocument am Fenster (Safari), sonst AXURL der Web-Ansicht (Chromium, Arc …).
    nonisolated static func pageURL(pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let window = app.element(kAXFocusedWindowAttribute) else { return "" }
        func string(_ el: AXUIElement, _ attr: String) -> String? {
            if let u: URL = el.attribute(attr) { return u.absoluteString }
            if let s: String = el.attribute(attr), s.contains("://") { return s }
            return nil
        }
        if let s = string(window, kAXDocumentAttribute), s.hasPrefix("http") { return s }
        var queue = [window]
        var visited = 0
        let start = Date()
        while !queue.isEmpty, visited < 400, Date().timeIntervalSince(start) < 0.15 {
            let el = queue.removeFirst()
            visited += 1
            if el.role == "AXWebArea" {
                if let s = string(el, kAXURLAttribute), s.hasPrefix("http") { return s }
                continue
            }
            queue.append(contentsOf: ((el.attribute(kAXChildrenAttribute) as [AXUIElement]?) ?? []).prefix(60))
        }
        return ""
    }
}
