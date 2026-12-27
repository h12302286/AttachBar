import AppKit

/// Solange ein Fenster offen ist, verhält sich AttachBar wie eine normale App: Symbol im Dock, ⌘-Tab, eigene Menüs.
/// Wechselt man in eine andere App, treten Meetings und Message Center zur Seite. Das Dock-Symbol, ⌘-Tab oder das
/// Kürzel holen sie zurück, so wie sie waren. Ohne offenes Fenster bleibt nur das Symbol in der Menüleiste.
@MainActor
final class AppWindows: NSObject {
    static let shared = AppWindows()

    var openMeetings: () -> Void = {}
    var openInbox: () -> Void = {}
    var openSettings: () -> Void = {}
    /// Während AttachBar selbst WhatsApp nach vorne holt, bleibt alles, wo es ist.
    var hold = false

    private struct Entry { let window: NSWindow; let stepsAside: Bool }
    private var open: [Entry] = []
    private var aside: [NSWindow] = []
    private var quietUntil = Date.distantPast
    private var lastOther: NSRunningApplication?
    private var started = false
    private var clicks: Any?
    private var placeUntil = Date.distantPast

    private func start() {
        guard !started else { return }
        started = true
        NSApp.mainMenu = makeMenu()
        clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in MainActor.assumeIsolated { self?.clickedElsewhere() } }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(otherActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(place), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willClose), name: NSWindow.willCloseNotification, object: nil)
    }

    /// Fenster zeigen und AttachBar nach vorne holen.
    func present(_ w: NSWindow, stepsAside: Bool) {
        start()
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { lastOther = front }
        if !open.contains(where: { $0.window === w }) { open.append(Entry(window: w, stepsAside: stepsAside)) }
        aside.removeAll { $0 === w }
        quiet()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        w.collectionBehavior.insert(.moveToActiveSpace)
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        placeSoon()
        // macOS darf das Aktivieren ablehnen, wenn eine andere App vorne ist. Dann läge das Fenster zwar oben, die
        // andere App gälte aber weiter als aktiv, und ein Wechsel dorthin wäre nicht zu bemerken.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, w.isVisible, !NSApp.isActive else { return }
            self.quiet()
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            w.makeKeyAndOrderFront(nil)
        }
    }

    /// Klick in eine andere App, die macOS schon für aktiv hielt: Dann kommt keine Meldung über den Wechsel.
    private func clickedElsewhere() {
        guard !NSApp.isActive else { return }
        stepAside()
    }

    /// Gleich wird AttachBar aus einem anderen Grund aktiv (Menüleiste): zur Seite getretene Fenster bleiben weg.
    func quiet() { quietUntil = Date().addingTimeInterval(0.6) }

    /// Klick auf das Dock-Symbol oder erneutes Öffnen der App.
    func reopen() {
        if !restore(), !open.contains(where: { $0.window.isVisible || $0.window.isMiniaturized }) { openMeetings() }
    }

    @discardableResult private func restore() -> Bool {
        guard !aside.isEmpty else { return false }
        let back = aside
        aside = []
        for w in back { w.orderFront(nil) }
        back.last?.makeKeyAndOrderFront(nil)
        placeSoon()
        return true
    }

    /// Aus einer App im Vollbild heraus wechselt macOS beim Aktivieren den Space. Das Fenster bliebe sonst unsichtbar im
    /// alten Space zurück: nach dem Wechsel noch einmal zeigen, dann zieht es mit.
    private func placeSoon() {
        placeUntil = Date().addingTimeInterval(3)
        for t in [0.4, 1.2] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in self?.place() } }
    }
    @objc private func place() {
        guard Date() < placeUntil, NSApp.isActive else { return }
        for w in NSApp.orderedWindows.reversed() where w.isVisible && !w.isMiniaturized && !w.isOnActiveSpace && open.contains(where: { $0.window === w }) {
            w.orderOut(nil)
            w.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func becameActive() {
        guard Date() > quietUntil else { return }
        restore()
    }

    @objc private func otherActivated(_ n: Notification) {
        // Nur echte Apps, keine Systemdialoge (Schlüsselbund, Rechte)
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current, app.activationPolicy == .regular else { return }
        lastOther = app
        stepAside()
    }

    private func stepAside() {
        guard !hold, AppSettings.shared.windowsStepAside, NSApp.modalWindow == nil else { return }
        // Von hinten nach vorne merken, damit das vorderste beim Zurückholen wieder vorne liegt
        for w in NSApp.orderedWindows.reversed() where w.isVisible && !w.isMiniaturized && w.attachedSheet == nil {
            guard open.contains(where: { $0.window === w && $0.stepsAside }) else { continue }
            aside.append(w)
            w.orderOut(nil)
        }
    }

    @objc private func willClose(_ n: Notification) {
        guard let w = n.object as? NSWindow, open.contains(where: { $0.window === w }) else { return }
        open.removeAll { $0.window === w }
        aside.removeAll { $0 === w }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.open.isEmpty, NSApp.activationPolicy() == .regular else { return }
            let wasActive = NSApp.isActive
            NSApp.setActivationPolicy(.accessory)
            if wasActive { self.lastOther?.activate() }
        }
    }

    // MARK: Menüs

    private func makeMenu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.submenu = m
            bar.addItem(i)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        add("AttachBar", [
            item("About AttachBar", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings …", #selector(settingsItem), ",", target: self),
            .separator(),
            // ⌘Q schließt nur die Fenster: Vorschläge und Diktat laufen in der Menüleiste weiter
            item("Close Windows, Keep Running", #selector(closeAll), "q", target: self),
            item("Quit AttachBar Completely", #selector(NSApplication.terminate(_:)), "q", [.command, .option]),
        ])
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("Window", [
            item("Meetings", #selector(meetingsItem), target: self), item("Message Center", #selector(inboxItem), target: self), .separator(),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return bar
    }

    @objc private func settingsItem() { openSettings() }
    @objc private func meetingsItem() { openMeetings() }
    @objc private func inboxItem() { openInbox() }
    @objc func closeAll() { for e in open { e.window.close() } }
}
