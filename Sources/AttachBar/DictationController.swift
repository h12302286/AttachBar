import AppKit
import AttachBarCore
import AVFoundation
import Carbon.HIToolbox
import SwiftUI

/// Taste zum Diktieren.
enum DictationKey: String, CaseIterable, Identifiable {
    case rightCommand, rightOption, fn, leftControl, leftOption, rightControl, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .rightCommand: "Right ⌘"
        case .rightOption: "Right ⌥"
        case .fn: "fn (🌐)"
        case .rightControl: "Right ⌃"
        case .leftControl: "Left ⌃"
        case .leftOption: "Left ⌥"
        case .off: "Off"
        }
    }
    /// Für die kleine Kachel.
    var short: String { self == .fn ? "fn" : label }
    var keyCode: UInt16 {
        switch self {
        case .rightCommand: UInt16(kVK_RightCommand)
        case .rightOption: UInt16(kVK_RightOption)
        case .fn: UInt16(kVK_Function)
        case .rightControl: UInt16(kVK_RightControl)
        case .leftControl: UInt16(kVK_Control)
        case .leftOption: UInt16(kVK_Option)
        case .off: .max
        }
    }
    var flag: NSEvent.ModifierFlags {
        switch self {
        case .rightCommand: .command
        case .rightOption: .option
        case .fn: .function
        case .rightControl, .leftControl: .control
        case .leftOption: .option
        case .off: []
        }
    }
}

@MainActor
final class DictationModel: ObservableObject {
    enum Phase: Equatable { case listening, writing, message(String) }
    @Published var phase = Phase.listening
    @Published var levels = [Float](repeating: 0, count: 14)
    var onDrag: (Bool) -> Void = { _ in }
    /// Kurzer Hinweis in der Leiste (Sprachmodell lädt). Der erkannte Text erscheint erst fertig im Feld.
    @Published var note = ""
    @Published var handsFree = false
    /// Befehl für den markierten Text statt Diktat.
    @Published var editing = false
    var onStop: () -> Void = {}
    var onCancel: () -> Void = {}
}

/// Diktieren in jeder App: Taste halten und sprechen, loslassen, der fertige Text steht im Feld. Erkannt wird auf dem
/// Mac; das gewählte Sprachmodell glättet nur den Text. Der Ton wird nie gespeichert.
@MainActor
final class DictationController {
    struct Past: Identifiable { let id = UUID(); let date: Date; let app: String; let text: String }

    private let assistant: AssistantController
    private var settings: AppSettings { assistant.settings }
    let model = DictationModel()
    /// Die letzten Diktate, nur im Arbeitsspeicher (falls das Feld weg war).
    private(set) var history: [Past] = []
    /// Namen, die gerade wichtig sind (Teilnehmende heute, offener Chat).
    var names: () -> [String] = { [] }

    private var hold = HoldKey()
    private var keyDown = false
    private var monitors: [Any] = []
    private var holdMonitors: [Any] = []
    private let keys = KeyInterceptor()
    private var mic: MicCapture?
    private var session: AnyObject?
    private var starting: Task<Void, Error>?
    private var limit: Task<Void, Never>?
    private var hiding: Task<Void, Never>?
    private(set) var isActive = false
    private var busy = false

    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = ClickableHostingView(rootView: DictationPill(model: model))
        return p
    }()

    /// Für die Einstellungen (letzte Diktate).
    static weak var current: DictationController?

    init(assistant: AssistantController) {
        self.assistant = assistant
        Self.current = self
        keys.allowed = [.cancel]
        keys.handler = { [weak self] _ in self?.cancel() }
        model.onStop = { [weak self] in self?.stop() }
        model.onCancel = { [weak self] in self?.cancel() }
        model.onDrag = { [weak self] in self?.dragged(ended: $0) }
    }

    static var isSupported: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    /// Taste beobachten. Nur Umschalttasten; andere Tasten werden erst gesehen, solange die Diktiertaste gedrückt ist.
    func watchKey() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard Self.isSupported, settings.dictationEnabled, settings.dictationKey != .off else { return }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                let code = e.keyCode, flags = e.modifierFlags, t = e.timestamp
                MainActor.assumeIsolated { self?.flags(code, flags, t) }
            },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                let code = e.keyCode, flags = e.modifierFlags, t = e.timestamp
                MainActor.assumeIsolated { self?.flags(code, flags, t) }
                return e
            },
        ].compactMap { $0 }
    }

    private func flags(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ t: TimeInterval) {
        let key = settings.dictationKey
        guard code == key.keyCode else {
            // Zweite Umschalttaste: ⇧ schaltet auf "Markierung bearbeiten", alles andere ist ein Kürzel
            if keyDown, code == UInt16(kVK_Shift) || code == UInt16(kVK_RightShift) { if flags.contains(.shift) { model.editing = true } }
            else if keyDown { run(hold.otherKey()) }
            return
        }
        let down = flags.contains(key.flag)
        guard down != keyDown else { return }
        keyDown = down
        if down {
            if hold.isIdle { model.editing = flags.contains(.shift) }
            holdMonitors = [NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { if let self { self.run(self.hold.otherKey()) } }
            }].compactMap { $0 }
            run(hold.press(at: t))
        } else {
            holdMonitors.forEach(NSEvent.removeMonitor)
            holdMonitors = []
            run(hold.release(at: t))
        }
    }

    private func run(_ a: HoldKey.Action) {
        switch a {
        case .none: break
        case .arm:
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(HoldKey.holdDelay))
                guard let self, self.keyDown else { return }
                self.run(self.hold.armed())
            }
        case .start(let free): start(handsFree: free)
        case .stop: stop()
        case .cancel: cancel()
        }
    }

    /// Ein Kürzel von AttachBar (⌥T …) wurde gedrückt. Das sehen die Tastenbeobachter nicht, das Halten meinte aber das Kürzel.
    func shortcutPressed() { if keyDown { run(hold.otherKey()) } }

    /// Kürzel "Dictate": an und aus, freihändig.
    func toggle() {
        if isActive { stop() } else { model.editing = false; hold.reset(latched: true); start(handsFree: true) }
    }

    // MARK: Aufnahme

    private func start(handsFree: Bool) {
        guard !isActive, !busy, !settings.isPaused else { hold.reset(); return }
        guard #available(macOS 26.0, *) else { message(SpeechError.unsupported.localizedDescription); hold.reset(); return }
        guard !IsSecureEventInputEnabled() else { message("Not in password fields"); hold.reset(); return }
        switch MicCapture.access {
        case .authorized: break
        case .notDetermined:
            hold.reset()
            Task { if await MicCapture.requestAccess() { self.message("Ready. Hold \(self.settings.dictationKey.label) and speak.") } }
            return
        default: hold.reset(); message(SpeechError.denied.localizedDescription); return
        }
        isActive = true
        hiding?.cancel()
        model.phase = .listening
        model.note = ""
        model.handsFree = handsFree
        model.levels = model.levels.map { _ in 0 }
        let hints = self.hints()
        let s = SpeechSession(languages: settings.speechLanguages, both: true, words: hints) { _ in }
        session = s
        let m = MicCapture { [weak self] b in
            s.feed(b)
            let l = MicCapture.level(b)
            Task { @MainActor in self?.level(l) }
        }
        do { try m.start() } catch {
            isActive = false; hold.reset(); message(error.localizedDescription); return
        }
        mic = m
        starting = Task {
            try await s.start { Task { @MainActor [weak self] in self?.model.note = "macOS is loading the language model once…"; self?.layout() } }
        }
        keys.start()
        show()
        // Vergessene freihändige Aufnahme
        limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10 * 60))
            if !Task.isCancelled { self?.stop() }
        }
    }

    /// Wortschatz für den Erkenner: eigene Wörter, Teilnehmende von heute, übliche englische Begriffe.
    private func hints() -> [String] { SpeechVocabulary.hints(own: Dictation.Words(settings.dictationWords).names + names()) }

    private func level(_ l: Float) {
        guard isActive else { return }
        model.levels = Array(model.levels.dropFirst()) + [l]
    }

    func cancel() {
        guard isActive else { return }
        if #available(macOS 26.0, *) { (session as? SpeechSession)?.cancel() }
        end()
        hide()
    }

    private func end() {
        mic?.stop(); mic = nil
        keys.stop()
        limit?.cancel()
        session = nil
        starting = nil
        isActive = false
        hold.reset()
    }

    func stop() {
        guard isActive, #available(macOS 26.0, *), let s = session as? SpeechSession else { return }
        let started = starting
        let editing = model.editing
        end()
        busy = true
        model.phase = .writing
        layout()
        Task {
            defer { busy = false }
            do {
                try await started?.value
                let heard = SpeechSession.heard(await s.finish())
                guard let (language, texts, unsure) = Dictation.pick(heard, hints: hints()) else { message(s.error?.localizedDescription ?? "Didn't hear anything"); return }
                if editing { try await edit(texts) } else { await write(texts, unsure: unsure, language: language) }
            } catch { message(error.localizedDescription) }
        }
    }

    // MARK: Text

    private func write(_ texts: [String], unsure: [String], language: String) async {
        let field = assistant.focusedField()
        let before = field?.textBeforeCaret ?? ""
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        let out = await Self.polish(texts, unsure: unsure, language: language, words: Dictation.Words(settings.dictationWords), names: names(), app: app,
                                    before: before, llm: settings.dictationPolish ? assistant.makeLLM() : nil)
        guard !out.isEmpty else { message("Didn't hear anything"); return }
        history.insert(Past(date: Date(), app: app, text: out), at: 0)
        history = Array(history.prefix(20))
        hide()
        guard Permissions.isTrusted else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(out, forType: .string)
            message("Copied. Allow Accessibility to insert text directly.")
            return
        }
        Keys.insert(Dictation.joined(out, before: before))
    }

    /// Glätten mit dem Modell, höchstens 4 Sekunden. Klappt es nicht oder weicht der Text ab, bleibt das Gesagte.
    nonisolated static func polish(_ texts: [String], unsure: [String] = [], language: String, words: Dictation.Words, names: [String], app: String, before: String,
                                   llm: AssistantLLM?) async -> String {
        let tidy = texts.map { Dictation.tidy($0, language: language) }
        guard let main = tidy.first else { return "" }
        // Eigene Schreibweisen schon ohne Modell: vom zweiten Erkenner übernehmen, fast Richtiges berichtigen
        let first = (words.names + names).isEmpty ? main : Dictation.fixNames(main, other: tidy.dropFirst().first, names: words.names + names)
        let shaped = Dictation.shaped(first, language: language)
        // Eine fertige Liste macht das kleine Modell nur schlechter
        guard let llm, Dictation.needsModel(first), !(llm.isSmall && shaped.contains("\n")) else { return words.apply(shaped) }
        let raw = await withTaskGroup(of: String?.self) { g -> String? in
            g.addTask {
                llm.isSmall
                    ? try? await llm.complete(system: Dictation.smallSystem, user: shaped, schema: [:], maxTokens: 800)
                    : try? await llm.complete(system: Dictation.system, user: Dictation.user([shaped] + tidy.dropFirst(), app: app, before: before, words: words.names + names, unsure: unsure),
                                              schema: Dictation.schema, maxTokens: 300 + first.count)
            }
            g.addTask { try? await Task.sleep(for: .seconds(4)); return nil }
            let r = await g.next() ?? nil
            g.cancelAll()
            return r
        }
        return words.apply(raw.flatMap { Dictation.accept($0, heard: [shaped] + tidy.dropFirst(), names: words.names + names + SpeechVocabulary.english) } ?? shaped)
    }

    private func edit(_ instruction: [String]) async throws {
        guard let sel = await Translator.readSelection() else { message("Select the text to change first"); return }
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else { message("Set up an AI model in Settings"); return }
        try llm.checkLength(sel.text)
        let raw = try await llm.complete(system: Dictation.editSystem, user: Dictation.editUser(sel.text, instruction: instruction),
                                         schema: Dictation.schema, maxTokens: 600 + sel.text.count)
        guard let out = Dictation.parseEdit(raw) else { message("No result received"); return }
        history.insert(Past(date: Date(), app: sel.app, text: out), at: 0)
        if sel.editable {
            hide()
            Keys.insert(sel.lead + out + sel.trail)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(out, forType: .string)
            message("Copied")
        }
    }

    // MARK: Anzeige

    private func show() {
        layout()
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in self?.layout() }
    }

    private func hide() { hiding?.cancel(); panel.orderOut(nil) }

    private func message(_ text: String) {
        model.phase = .message(text)
        show()
        fadeSoon(text.count > 40 ? 5 : 2)
    }

    /// Bildschirm steht fest, solange die Leiste zu sehen ist (sonst springt sie der Maus hinterher).
    private var screen: NSScreen?
    static var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    var barFrame: NSRect { panel.frame }
    var barWindow: NSWindow { panel }
    private var drag: (mouse: NSPoint, origin: NSPoint)?

    private var spot: CGPoint {
        get {
            let d = UserDefaults.standard
            guard d.object(forKey: "dictationBarX") != nil else { return PillPlacement.standard }
            return CGPoint(x: d.double(forKey: "dictationBarX"), y: d.double(forKey: "dictationBarY"))
        }
        set { UserDefaults.standard.set(newValue.x, forKey: "dictationBarX"); UserDefaults.standard.set(newValue.y, forKey: "dictationBarY") }
    }

    private func layout() {
        if screen == nil || !panel.isVisible { screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main }
        guard drag == nil, let view = panel.contentView, let v = screen?.visibleFrame else { return }
        view.layoutSubtreeIfNeeded()
        panel.setFrame(PillPlacement.frame(size: view.fittingSize, visible: v, spot: spot), display: true)
    }

    /// Mit der Maus verschieben; die Stelle bleibt gemerkt.
    private func dragged(ended: Bool) {
        let m = Self.mouse()
        if drag == nil { drag = (m, panel.frame.origin); hiding?.cancel() }
        guard let d = drag else { return }
        panel.setFrameOrigin(NSPoint(x: d.origin.x + m.x - d.mouse.x, y: d.origin.y + m.y - d.mouse.y))
        guard ended else { return }
        drag = nil
        screen = NSScreen.screens.first { $0.frame.contains(m) } ?? screen
        if let v = screen?.visibleFrame { spot = PillPlacement.spot(frame: panel.frame, visible: v) }
        layout()
        if !isActive, !busy { fadeSoon(3) }
    }

    /// Aus den Einstellungen: Leiste zeigen, damit man sie verschieben kann.
    func showToMove() {
        guard !isActive, !busy else { return }
        model.phase = .message("Drag me where you want")
        show()
        fadeSoon(12)
    }
    func resetPosition() { spot = PillPlacement.standard; if panel.isVisible { layout() } else { showToMove() } }

    private func fadeSoon(_ seconds: Double) {
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.panel.orderOut(nil) }
        }
    }

    /// Bild für die Diagnose.
    func preview(_ phase: DictationModel.Phase, note: String = "", handsFree: Bool = false, editing: Bool = false) {
        model.phase = phase; model.note = note; model.handsFree = handsFree; model.editing = editing
        model.levels = (0..<14).map { 0.25 + 0.6 * abs(sinf(Float($0) * 0.9)) }
        show()
    }
}

struct DictationPill: View {
    static let barHeight: CGFloat = 28
    @ObservedObject var model: DictationModel

    var body: some View {
        HStack(spacing: 7) { content }
            .padding(.horizontal, 10).frame(height: Self.barHeight)
            .background(VisualEffectBackground(cornerRadius: Self.barHeight / 2))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: Array(Glow.colors.prefix(5)), startPoint: .leading, endPoint: .trailing), lineWidth: 1).opacity(0.7))
            .contentShape(Capsule())
            .help("Drag to move")
            .fixedSize()
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { _ in model.onDrag(false) }.onEnded { _ in model.onDrag(true) })
    }

    /// Feste Breite: mit einer Höchstbreite misst SwiftUI eine Zeile und schneidet die zweite unten ab.
    private static func width(_ t: String, _ size: CGFloat, max: CGFloat) -> CGFloat {
        min(max, ceil((t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium)]).width) + 4)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .listening:
            if model.handsFree { button("xmark", "Cancel (esc)", model.onCancel) }
            if model.editing { Label("Edit", systemImage: "wand.and.stars").font(.system(size: 10, weight: .semibold)) }
            HStack(spacing: 2) {
                ForEach(Array(model.levels.enumerated()), id: \.offset) { i, l in
                    Capsule().fill(LinearGradient(colors: [Glow.colors[0], Glow.colors[2]], startPoint: .top, endPoint: .bottom))
                        .frame(width: 2.5, height: 3 + CGFloat(l) * 13)
                }
            }
            .frame(height: 16)
            .animation(.easeOut(duration: 0.1), value: model.levels)
            .accessibilityLabel("Listening")
            if !model.note.isEmpty { Text(model.note).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary) }
            if model.handsFree { button("checkmark", "Insert", model.onStop) }
        case .writing:
            ProgressView().controlSize(.mini)
            Text(model.editing ? "Editing…" : "Writing…").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        case .message(let m):
            Text(m).font(.system(size: 11, weight: .medium)).lineLimit(2).frame(width: Self.width(m, 11, max: 380))
        }
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)).frame(width: 18, height: 18)
                .background(Circle().fill(Color.primary.opacity(0.1))).contentShape(Circle())
        }
        .buttonStyle(.plain).help(help)
    }
}
