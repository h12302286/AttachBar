import AppKit
import SwiftUI
import Combine
import ApplicationServices
import UniformTypeIdentifiers
import AttachBarCore

/// Schnellauswahl (⌥ Leertaste): Fenster wie Spotlight, in jeder App. Suchen, auswählen, einfügen.
/// Das Fenster aktiviert AttachBar nicht: die App vorne bleibt vorne, nur die Tastatur geht kurz ins Suchfeld.
@MainActor
final class QuickPickerController: NSObject, NSWindowDelegate {
    private let settings = AppSettings.shared
    private let indexer: ImageIndexer
    private let focus = FocusMonitor()
    private let dialogs = OpenDialogMonitor()
    let model = PickerModel()
    private lazy var panel = makePanel()
    private var keyMonitor: Any?
    private var queryObserver: AnyCancellable?
    private var generation = 0
    private var initial: [Candidate] = []
    private var initialTitle = "Recent"
    private var target: Target?
    /// Geöffnete Ordner (Suche → Ordner → Unterordner). Leer: normale Suche.
    private var folderStack: [URL] = []
    /// Zählt jedes Öffnen. Die "Zuletzt"-Liste gehört zum Öffnen, nicht zur Suche: Leert das Öffnen ein altes
    /// Suchfeld, darf die dadurch ausgelöste Suche die gerade ladende Liste nicht verwerfen.
    private var openToken = 0
    private var initialLoading = false
    /// Suchtext, bevor ein Ordner geöffnet wurde (kommt beim Zurückgehen wieder).
    private var queryBeforeFolder: [String] = []

    struct Target {
        let pid: pid_t
        let appName: String
        let dialog: OpenDialogContext?
    }

    init(indexer: ImageIndexer) {
        self.indexer = indexer
        super.init()
        model.onPick = { [weak self] c in self?.pick(c) }
        model.onReveal = { [weak self] c in
            self?.close()
            NSWorkspace.shared.activateFileViewerSelecting([c.url])
        }
        queryObserver = model.$query
            .removeDuplicates()
            .debounce(for: .milliseconds(140), scheduler: RunLoop.main)
            .sink { [weak self] q in self?.runQuery(q) }
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() { isVisible ? close() : open() }

    // MARK: Öffnen

    func open() {
        guard !settings.isPaused else { NSSound.beep(); return }
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == me ? nil : $0 }
        let trusted = Permissions.isTrusted

        // Ziel merken: offener Öffnen-Dialog oder die App vorne
        let dialog: OpenDialogContext? = trusted ? dialogs.detect() : nil
        target = front.map { Target(pid: $0.processIdentifier, appName: $0.localizedName ?? "app", dialog: dialog) }
        var targetText = "Insert into: \(target?.appName ?? "active app")"
        if dialog != nil { targetText += " (Open dialog)" }
        else if let t = target, ExtensionBridge.shared.isConnected(browserPid: t.pid) { targetText += " (web page)" }
        model.target = targetText
        if !trusted { model.target = "Accessibility permission missing: cannot insert" }

        // Ohne Suche: die neuesten Dateien, die neueste zuerst. Alles andere über das Suchfeld.
        settings.reloadRulesIfChanged()
        let rules = settings.rules
        initialTitle = "Recent"
        folderStack = []
        queryBeforeFolder = []
        model.folder = nil
        model.clearMarks()
        model.query = ""
        model.title = initialTitle
        model.setItems(initial)
        model.busy = true
        generation += 1
        openToken += 1
        let token = openToken
        initialLoading = true
        let folders = settings.folders
        Task.detached(priority: .userInitiated) {
            let found = SmartPick.recent(SmartPick.pool(folders: folders, rules: rules))
            await MainActor.run {
                guard token == self.openToken else { return }
                self.initial = found
                self.initialLoading = false
                guard self.panel.isVisible, self.folderStack.isEmpty,
                      self.model.query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                self.model.setItems(found)
                self.model.busy = false
            }
        }

        position()
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        model.focusToken += 1
        startKeys()
    }

    func close() {
        stopKeys()
        panel.orderOut(nil)
        generation += 1
    }

    // MARK: Suchen

    private func runQuery(_ q: String) {
        guard panel.isVisible else { return }
        let text = q.trimmingCharacters(in: .whitespaces)
        generation += 1
        let gen = generation
        if let folder = folderStack.last {
            model.title = text.isEmpty ? "Folder: \(folder.lastPathComponent)" : "Search in \(folder.lastPathComponent): \(text)"
            model.busy = true
            let rules = settings.rules
            Task.detached(priority: .userInitiated) {
                let found = CandidateFinder.contents(of: folder, query: text, rules: rules)
                await MainActor.run {
                    guard gen == self.generation else { return }
                    self.model.setItems(found)
                    self.model.busy = false
                }
            }
            return
        }
        if text.isEmpty {
            model.title = initialTitle
            model.setItems(initial)
            model.busy = initialLoading
            return
        }
        model.title = "Search: \(text)"
        model.busy = true
        let folders = settings.folders
        let context = SearchContext(rules: settings.rules, index: indexer.snapshot)
        let rules = settings.rules
        Task.detached(priority: .userInitiated) {
            // Passende Ordner zuerst (wenige), dann Dateien
            let dirs = CandidateFinder.searchFolders(text, folders: folders, rules: rules, limit: 4)
            let files = CandidateFinder.search(text, folders: folders, context: context, limit: 40)
            let found = dirs + files
            await MainActor.run {
                guard gen == self.generation else { return }
                self.model.setItems(found)
                self.model.busy = false
            }
        }
    }

    // MARK: Ordner

    private func enter(_ folder: Candidate) {
        queryBeforeFolder.append(model.query)
        folderStack.append(folder.url)
        model.folder = CloudFolders.prettyFolder(folder.url.path, home: FileManager.default.homeDirectoryForCurrentUser.path)
        if model.query.isEmpty { runQuery("") } else { model.query = "" }
    }

    /// Einen Ordner zurück; ganz oben wieder die alte Suche.
    private func goBack() {
        guard !folderStack.isEmpty else { return }
        folderStack.removeLast()
        let previous = queryBeforeFolder.popLast() ?? ""
        model.folder = folderStack.last.map {
            CloudFolders.prettyFolder($0.path, home: FileManager.default.homeDirectoryForCurrentUser.path)
        }
        if model.query == previous { runQuery(previous) } else { model.query = previous }
    }

    // MARK: Einfügen

    private func pick(_ c: Candidate) {
        if c.isFolder { enter(c); return }
        insert([c.url])
    }

    /// Eine oder mehrere Dateien (und markierte Ordner) in der Reihenfolge der Markierung einfügen.
    private func insert(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let t = target
        close()
        guard Permissions.isTrusted else { Permissions.showOnboarding(); return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))   // Fokus geht zurück an die App vorne
            if let d = t?.dialog {
                await OpenDialogFiller.select(urls, in: d)
                return
            }
            var rest = urls
            if let pid = t?.pid, ExtensionBridge.shared.isConnected(browserPid: pid) {
                rest = []
                for u in urls {
                    let r = await ExtensionBridge.shared.insert(u, browserPid: pid)
                    if !r.ok {
                        NSLog("AttachBar: Einsetzen über Erweiterung fehlgeschlagen (\(r.error ?? "?")), nutze ⌘V")
                        rest.append(u)
                    }
                }
                if rest.isEmpty { return }
            }
            Paster.paste(rest, imageAsData: settings.pasteImagesAsData)
        }
    }

    // MARK: Tasten (nur solange das Fenster offen ist und nur für dieses Fenster)

    private func startKeys() {
        stopKeys()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handleKey(e) ? nil : e
        }
    }

    private func stopKeys() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.contains(.command)
        switch Int(e.keyCode) {
        case 126, 125:                                              // ↑ ↓, mit ⇧ mehrere markieren
            let d = e.keyCode == 126 ? -1 : 1
            if e.modifierFlags.contains(.shift) { model.extendMarks(d) } else { model.move(d) }
            return true
        case 53:                                                    // esc: erst Markierung weg, dann zu
            if !model.marks.isEmpty { model.clearMarks() } else { close() }
            return true
        case 48:                                                    // ⇥ öffnet Ordner
            if let c = model.selected, c.isFolder { enter(c) }
            return true
        case 124:                                                   // → öffnet Ordner
            if let c = model.selected, c.isFolder { enter(c); return true }
            return false
        case 51, 123:                                               // ⌫ / ← bei leerem Feld: zurück
            if model.query.isEmpty, !folderStack.isEmpty { goBack(); return true }
            return false
        case 36, 76:                                                // ↩
            if cmd, let c = model.selected { model.onReveal(c) }
            else if !model.marks.isEmpty { insert(model.marked.map(\.url)) }
            else if let c = model.selected { pick(c) }
            return true
        default: break
        }
        if cmd, let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1...9).contains(n), n <= model.items.count {
            pick(model.items[n - 1])
            return true
        }
        return false
    }

    // MARK: Fenster

    private func makePanel() -> PickerPanel {
        let p = PickerPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        p.isMovableByWindowBackground = true
        p.level = .modalPanel
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.isReleasedWhenClosed = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.delegate = self
        p.contentView = NSHostingView(rootView: PickerView(model: model))
        return p
    }

    /// Mittig auf dem Bildschirm mit der Maus, etwas oberhalb der Mitte (wie Spotlight).
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let origin = NSPoint(x: vf.midX - size.width / 2, y: vf.minY + vf.height * 0.62 - size.height / 2)
        panel.setFrameOrigin(NSPoint(x: max(vf.minX, origin.x), y: max(vf.minY, min(origin.y, vf.maxY - size.height))))
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        MainActor.assumeIsolated { if panel.isVisible { close() } }
    }
}

final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Modell

@MainActor
final class PickerModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var items: [Candidate] = []
    @Published var selection: URL?
    @Published var title = "Suggestions"
    @Published var target = ""
    @Published var busy = false
    /// Geöffneter Ordner für die Anzeige im Suchfeld (nil: normale Suche).
    @Published var folder: String?
    /// Hochzählen setzt den Fokus ins Suchfeld.
    @Published var focusToken = 0
    /// Markierte Dateien (⇧↑/⇧↓, ⌘-Klick, ⇧-Klick). Bleiben beim Weitersuchen erhalten.
    @Published private(set) var marks = MarkList<URL>()
    private var markedCandidates: [URL: Candidate] = [:]
    var onPick: (Candidate) -> Void = { _ in }
    var onReveal: (Candidate) -> Void = { _ in }

    var selected: Candidate? { items.first { $0.url == selection } ?? items.first }
    var marked: [Candidate] { marks.ids.compactMap { markedCandidates[$0] } }
    func isMarked(_ c: Candidate) -> Bool { marks.contains(c.url) }

    private func remember(_ urls: [URL]) {
        for u in urls { if let c = items.first(where: { $0.url == u }) { markedCandidates[u] = c } }
    }

    func toggleMark(_ c: Candidate) {
        markedCandidates[c.url] = c
        marks.toggle(c.url)
        selection = c.url
    }

    func markRange(to c: Candidate) {
        let urls = MarkList.range(in: items.map(\.url), from: selection, to: c.url)
        remember(urls)
        marks.add(urls)
        selection = c.url
    }

    func extendMarks(_ delta: Int) {
        let urls = items.map(\.url)
        remember(urls)
        if let next = marks.extend(in: urls, from: selected?.url, by: delta) { selection = next }
    }

    func clearMarks() { marks.clear(); markedCandidates = [:] }

    func setItems(_ list: [Candidate]) {
        items = list
        selection = list.first?.url
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        let i = items.firstIndex { $0.url == selection } ?? 0
        selection = items[max(0, min(items.count - 1, i + delta))].url
    }
}

// MARK: - Ansicht

struct PickerView: View {
    @ObservedObject var model: PickerModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: model.folder == nil ? "paperclip" : "folder")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary)
                if let folder = model.folder {
                    Text(folder)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: 300, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                }
                TextField(model.folder == nil ? "Search files and folders: name or content …" : "Filter this folder …",
                          text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 21))
                    .focused($searchFocused)
                if model.busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            HStack(spacing: 0) {
                list
                Divider()
                PickerPreview(candidate: model.selected)
                    .frame(width: 270)
            }

            Divider()

            HStack(spacing: 14) {
                if model.marks.isEmpty {
                    Text(model.title).lineLimit(1)
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                        Text("\(model.marks.count) selected").fontWeight(.semibold).foregroundStyle(.primary)
                    }
                    .lineLimit(1)
                }
                Text(model.target).lineLimit(1).foregroundStyle(.tertiary)
                Spacer()
                Text(!model.marks.isEmpty ? "↩ insert all   ⇧↑↓ / ⌘-click select more   esc clears"
                     : model.folder == nil ? "↩ insert / open folder   ⇧↑↓ select several   ⌘↩ Finder   esc"
                                           : "↩ insert   ⌫ back   ⇧↑↓ select several   ⌘↩ Finder   esc")
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(width: 800, height: 500)
        .background(VisualEffectBackground(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .onAppear { searchFocused = true }
        .onChange(of: model.focusToken) { _, _ in searchFocused = true }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(model.items.enumerated()), id: \.element.url) { i, c in
                        PickerRow(candidate: c, selected: c.url == model.selected?.url, marked: model.isMarked(c),
                                  number: i < 9 ? i + 1 : nil)
                            .id(c.url)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { model.onPick(c) }
                            .onTapGesture {
                                let flags = NSEvent.modifierFlags
                                if flags.contains(.command) { model.toggleMark(c) }
                                else if flags.contains(.shift) { model.markRange(to: c) }
                                else { model.selection = c.url }
                            }
                    }
                    if model.items.isEmpty && !model.busy {
                        Text(model.query.isEmpty ? "No suggestions" : "No results for “\(model.query)”")
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                }
                .padding(8)
            }
            .onChange(of: model.selection) { _, sel in
                if let sel { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(sel) } }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct PickerRow: View {
    let candidate: Candidate
    let selected: Bool
    var marked = false
    let number: Int?
    @State private var thumb: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if let thumb {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .bottomTrailing) {
                if marked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color.accentColor)
                        .background(Circle().fill(Color.white).padding(2))
                        .offset(x: 5, y: 5)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(PickerFormat.subtitle(candidate))
                    .font(.system(size: 11))
                    .opacity(selected ? 0.85 : 0.6)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if candidate.isFolder {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).opacity(0.5)
            }
            if let number {
                Text("⌘\(number)").font(.system(size: 11, design: .rounded)).opacity(selected ? 0.85 : 0.45)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(selected ? Color.accentColor : marked ? Color.accentColor.opacity(0.2) : Color.clear))
        .task(id: candidate.url) {
            thumb = await Thumbnails.load(candidate.url, modified: candidate.modified, side: 36)
        }
    }
}

struct PickerPreview: View {
    let candidate: Candidate?
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let c = candidate {
                ZStack {
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 210)

                Text(c.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(3)
                    .textSelection(.enabled)

                VStack(alignment: .leading, spacing: 4) {
                    detail("Kind", PickerFormat.kind(c.url))
                    detail(c.isFolder ? "Items" : "Size", c.isFolder ? PickerFormat.itemCount(c.url) : PickerFormat.size(c.url))
                    detail("Date", PickerFormat.date(c.modified))
                    detail("Where", PickerFormat.folder(c.url))
                    if let hint = c.hint { detail("Match", hint) }
                }
                Spacer()
            } else {
                Spacer()
            }
        }
        .padding(14)
        .task(id: candidate?.url) {
            image = nil
            if let c = candidate { image = await Thumbnails.load(c.url, modified: c.modified, side: 240) }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Text(value).lineLimit(2).truncationMode(.middle)
        }
        .font(.system(size: 11))
    }
}

enum PickerFormat {
    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "en_US")
        f.unitsStyle = .short
        return f
    }()

    static func subtitle(_ c: Candidate) -> String {
        var parts = [folder(c.url), relative.localizedString(for: c.modified, relativeTo: Date())]
        if let hint = c.hint { parts.append(hint) }
        return parts.joined(separator: " · ")
    }

    static func folder(_ url: URL) -> String {
        CloudFolders.prettyFolder(url.deletingLastPathComponent().path,
                                  home: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    static func itemCount(_ url: URL) -> String {
        let n = (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.filter { !$0.hasPrefix(".") }.count ?? 0
        return n == 1 ? "1 item" : "\(n) items"
    }

    static func kind(_ url: URL) -> String {
        let t = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
        return t?.localizedDescription ?? url.pathExtension.uppercased()
    }

    static func size(_ url: URL) -> String {
        let s = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)
    }

    static func date(_ d: Date) -> String {
        d.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Nur für Aufnahmen (--demo-video): Unschärfe innerhalb des Fensters statt dahinter, damit nichts vom
/// echten Bildschirm ins Bild kommt.
private struct BlurWithinWindowKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var blurWithinWindow: Bool {
        get { self[BlurWithinWindowKey.self] }
        set { self[BlurWithinWindowKey.self] = newValue }
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    var cornerRadius: CGFloat = 0
    @Environment(\.blurWithinWindow) private var withinWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = withinWindow ? .withinWindow : .behindWindow
        v.state = .active
        if cornerRadius > 0 { v.maskImage = Self.mask(cornerRadius) }
        return v
    }

    /// Dehnbare Maske für abgerundete Ecken (randloses Fenster, Schatten folgt der Form).
    static func mask(_ r: CGFloat) -> NSImage {
        let side = r * 2 + 1
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Diagnose: AttachBar --picker-preview zeigt die Schnellauswahl mit erfundenen Dateien und drei markierten,
/// hinter allen Fenstern und ohne Fokus (für Bildschirmfotos).
@MainActor
enum PickerPreviewWindow {
    private static var panel: NSPanel?

    static func show() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AttachBarPickerPreview", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let names = ["Q3 Board Update.pdf", "Pitch Deck v7.key", "Term Sheet draft.docx", "Team offsite.jpg",
                     "Cap table.xlsx", "Product roadmap.pdf", "Customer interviews.md", "Invoice 2026-118.pdf"]
        let now = Date()
        let items = names.enumerated().map { i, n -> Candidate in
            let u = dir.appendingPathComponent(n)
            if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: Data("preview".utf8)) }
            return Candidate(url: u, modified: now.addingTimeInterval(Double(-i) * 5400), source: .downloads)
        }
        let m = PickerModel()
        m.title = "Recent"
        m.target = "Insert into: Mail"
        m.setItems(items)
        m.toggleMark(items[0]); m.toggleMark(items[1]); m.toggleMark(items[2])
        m.selection = items[2].url
        let p = PickerPanel(contentRect: NSRect(x: 200, y: 200, width: 800, height: 500),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.contentView = NSHostingView(rootView: PickerView(model: m))
        p.orderBack(nil)
        panel = p
    }
}
