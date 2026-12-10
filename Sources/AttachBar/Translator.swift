import AppKit
import SwiftUI
import CoreServices
import AttachBarCore

/// ⌥T: übersetzt den markierten Text in jeder App. Kleines Fenster an der Markierung mit der besten Übersetzung im
/// Kontext, Alternativen, Synonymen und Bedeutung. ⇥ ersetzt die Markierung (in Textfeldern) oder kopiert,
/// ⌥1 bis ⌥3 nimmt eine Alternative, esc schließt. Enter wird nie abgefangen.
@MainActor
final class Translator {
    struct Selection {
        let text: String
        let context: String
        let rect: CGRect?        // Cocoa-Koordinaten
        let editable: Bool
        let app: String
        /// Leerraum vor und nach der Markierung (bleibt beim Ersetzen erhalten)
        var lead = ""
        var trail = ""
    }

    private let assistant: AssistantController
    private let model = TranslateModel()
    private let keys = KeyInterceptor()
    private let glow = GlowOverlay()
    private var cache: [String: TranslationResult] = [:]
    private var task: Task<Void, Never>?
    private var monitors: [Any] = []
    private var selection: Selection?

    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: TranslateView(model: model, onCopy: { [weak self] s in self?.copy(s) }))
        return p
    }()

    init(assistant: AssistantController) {
        self.assistant = assistant
        keys.allowed = [.cancel, .confirm, .pick(0), .pick(1), .pick(2)]
        keys.handler = { [weak self] key in self?.handle(key) }
    }

    var isVisible: Bool { panel.isVisible }

    func trigger() {
        if panel.isVisible { hide(); return }
        Task {
            guard let sel = await Self.readSelection() else {
                NSSound.beep()
                return
            }
            show(sel)
        }
    }

    // MARK: Ablauf

    /// Vorschau ohne echte Markierung (Diagnose).
    func preview(text: String, context: String, rect: CGRect, canned: TranslationResult? = nil) {
        if let canned {
            let (native, _) = TranslatePrompt.languages(setting: AppSettings.shared.translateTarget, preferred: Locale.preferredLanguages)
            cache["\(native)|\(text)|\(context.prefix(300))"] = canned
        }
        show(Selection(text: text, context: context, rect: rect, editable: true, app: "Preview"))
    }

    private func show(_ sel: Selection) {
        selection = sel
        let (native, fallback) = TranslatePrompt.languages(setting: AppSettings.shared.translateTarget,
                                                           preferred: Locale.preferredLanguages)
        model.reset(text: sel.text, editable: sel.editable)
        layout()
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.appeared = true }
        keys.start()
        watch()

        let key = "\(native)|\(sel.text)|\(sel.context.prefix(300))"
        if let hit = cache[key] { model.set(hit); layout(); return }
        // Stärkeres Modell: trifft die Bedeutung im Kontext deutlich besser und ist kaum langsamer
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else {
            // Ohne Modell: Definition aus dem macOS-Lexikon, wenn es eine gibt
            let def = Self.dictionaryDefinition(sel.text)
            model.fail(def.map { "No language model set up (Settings). Dictionary: \($0)" }
                       ?? "Set up a language model in Settings → Writing assistant to translate.")
            layout()
            return
        }
        let short = TranslatePrompt.isShort(sel.text)
        task?.cancel()
        task = Task {
            let started = Date()
            do {
                let raw = try await llm.complete(system: TranslatePrompt.system(native: native, fallback: fallback),
                                                 user: TranslatePrompt.user(text: sel.text, context: short ? sel.context : "", app: sel.app),
                                                 schema: TranslatePrompt.schema,
                                                 maxTokens: short ? 400 : min(6000, sel.text.count * 2 + 300))
                guard !Task.isCancelled else { return }
                guard let t = TranslatePrompt.parse(raw, selection: sel.text) else { model.fail("No translation received."); layout(); return }
                cache[key] = t
                if cache.count > 200 { cache.removeAll() }
                model.ms = Int(Date().timeIntervalSince(started) * 1000)
                withAnimation(.easeOut(duration: 0.2)) { model.set(t) }
                layout()
            } catch {
                if Task.isCancelled { return }
                model.fail(error.localizedDescription)
                layout()
            }
        }
    }

    private func handle(_ key: KeyInterceptor.Key) {
        switch key {
        case .cancel: hide()
        case .confirm: if let t = model.result { use(t.translation) }
        case .pick(let i):
            if let t = model.result, t.alternatives.indices.contains(i) { use(t.alternatives[i]) }
        default: break
        }
    }

    /// In Textfeldern die Markierung ersetzen (mit Leuchten), sonst kopieren.
    private func use(_ text: String) {
        guard let sel = selection else { return }
        if sel.editable {
            hide()
            if let r = sel.rect { glow.flash(around: r.insetBy(dx: -6, dy: -3), duration: 1.0) }
            Keys.insert(sel.lead + text + sel.trail)
        } else {
            copy(text)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.copied = text
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            if model.copied == text { hide() }
        }
    }

    func hide() {
        task?.cancel()
        keys.stop()
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        model.appeared = false
        panel.orderOut(nil)
        selection = nil
    }

    /// Schließen bei Klick daneben, anderer Taste oder App-Wechsel.
    private func watch() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            },
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
                // ⌥T selbst (Kürzel) und die abgefangenen Tasten lösen das hier nicht aus; alles andere schließt
                MainActor.assumeIsolated { if e.keyCode != 17 { self?.hide() } }
            },
        ].compactMap { $0 }
    }

    private func layout() {
        guard let view = panel.contentView else { return }
        let size = view.fittingSize
        let anchor = selection?.rect ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        var origin = NSPoint(x: anchor.minX - 14, y: anchor.minY - size.height + 6)   // unter der Markierung
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        if let s = screen?.frame {
            if origin.y < s.minY + 4 { origin.y = anchor.maxY - 6 }                   // sonst darüber
            origin.x = min(max(s.minX + 4, origin.x), s.maxX - size.width - 4)
            origin.y = min(max(s.minY + 4, origin.y), s.maxY - size.height - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    // MARK: Markierung lesen

    /// Markierter Text der App vorne: über Bedienungshilfen, sonst über ⌘C (Zwischenablage wird zurückgesetzt).
    static func readSelection(maxLength: Int = 6000) async -> Selection? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let pid = front.processIdentifier
        let appName = front.localizedName ?? ""
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        // Chromium/Electron: Baum für Bedienungshilfen einschalten
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var el = app.element(kAXFocusedUIElementAttribute)
        var text = ""
        for _ in 0..<5 {
            guard let e = el else { break }
            if let s: String = e.attribute(kAXSelectedTextAttribute), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = s
                break
            }
            el = e.parent
        }
        var rect: CGRect?
        var context = ""
        var editable = false
        if !text.isEmpty, let e = el {
            if let rv: AXValue = e.attribute(kAXSelectedTextRangeAttribute) {
                var r = CFRange()
                if AXValueGetValue(rv, .cfRange, &r) {
                    rect = bounds(e, r)
                    if let full = e.textContent, full.count < 200_000 {
                        context = TranslatePrompt.sentence(around: NSRange(location: r.location, length: r.length), in: full)
                    }
                }
            }
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
            let role = e.role ?? ""
            editable = settable.boolValue && ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
                || (role != "AXWebArea" && settable.boolValue)
        }
        if text.isEmpty {
            guard let copied = await copySelection() else { return nil }
            text = copied
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength else { return nil }
        let lead = String(text.prefix { $0.isWhitespace }), trail = String(text.reversed().prefix { $0.isWhitespace }.reversed())
        return Selection(text: trimmed, context: context, rect: rect, editable: editable, app: appName, lead: lead, trail: trail)
    }

    private static func bounds(_ el: AXUIElement, _ r: CFRange) -> CGRect? {
        var range = r
        guard let rv = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, rv, &out) == .success,
              let v = out, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        AXValueGetValue(v as! AXValue, .cgRect, &rect)
        guard rect.width > 1, rect.height > 4, rect.height < 4000 else { return nil }
        return rect.flippedToCocoa
    }

    /// ⌘C senden, Text lesen, alte Zwischenablage zurück.
    static func copySelection() async -> String? {
        let pb = NSPasteboard.general
        let saved = (pb.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        let before = pb.changeCount
        Keys.send(keyCode: Keys.code(for: "c") ?? 8, flags: .maskCommand)
        var text: String?
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(25))
            if pb.changeCount != before { text = pb.string(forType: .string); break }
        }
        if pb.changeCount != before {
            pb.clearContents()
            if !saved.isEmpty {
                pb.writeObjects(saved.map { pairs in
                    let i = NSPasteboardItem()
                    for (t, d) in pairs { i.setData(d, forType: t) }
                    return i
                })
            }
        }
        return text
    }

    static func dictionaryDefinition(_ word: String) -> String? {
        let range = CFRange(location: 0, length: (word as NSString).length)
        guard let def = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String? else { return nil }
        return String(def.prefix(240))
    }
}

// MARK: Ansicht

@MainActor
final class TranslateModel: ObservableObject {
    @Published var text = ""
    @Published var result: TranslationResult?
    @Published var error: String?
    @Published var editable = false
    @Published var appeared = false
    @Published var copied: String?
    @Published var ms = 0
    let start = Date()

    func reset(text: String, editable: Bool) {
        self.text = text; self.editable = editable
        result = nil; error = nil; copied = nil; appeared = false; ms = 0
    }
    func set(_ t: TranslationResult) { result = t; error = nil }
    func fail(_ msg: String) { error = msg }
}

struct TranslateView: View {
    @ObservedObject var model: TranslateModel
    let onCopy: (String) -> Void

    private var short: Bool { TranslatePrompt.isShort(model.text) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { t in
            let angle = t.date.timeIntervalSince(model.start) * (model.result == nil && model.error == nil ? 220 : 40)
            content
                .padding(14)
                .frame(width: short ? 340 : 460, alignment: .leading)
                .background(VisualEffectBackground(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Glow.gradient(angle), lineWidth: 1.5))
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Glow.gradient(angle), lineWidth: 8).blur(radius: 12).opacity(0.4))
                .padding(14)
                .scaleEffect(model.appeared ? 1 : 0.95, anchor: .top)
                .opacity(model.appeared ? 1 : 0)
        }
        .fixedSize()
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "character.bubble")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: Array(Glow.colors.prefix(3)), startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(short ? model.text : String(model.text.prefix(60)) + (model.text.count > 60 ? "…" : ""))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                if let r = model.result, !r.source.isEmpty {
                    Text("\(r.source.uppercased()) → \(r.target.uppercased())")
                        .font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Capsule().fill(.primary.opacity(0.08)))
                }
            }
            if let err = model.error {
                Text(err).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let r = model.result {
                result(r)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.10)).frame(width: 180, height: 16)
                    RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.06)).frame(width: 240, height: 10)
                }
                .redacted(reason: .placeholder)
            }
        }
    }

    @ViewBuilder private func result(_ r: TranslationResult) -> some View {
        Text(r.translation)
            .font(.system(size: r.isLookup ? 20 : 14, weight: r.isLookup ? .semibold : .regular))
            .fixedSize(horizontal: false, vertical: true)
            .lineLimit(r.isLookup ? 3 : 18)
            .onTapGesture { onCopy(r.translation) }
        if !r.meaning.isEmpty {
            Text(r.meaning).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !r.alternatives.isEmpty {
            chips(r.alternatives, numbered: true)
        }
        if !r.synonyms.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Synonyms").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                chips(r.synonyms, numbered: false)
            }
        }
        if !r.example.isEmpty {
            Text(r.example).font(.system(size: 11).italic()).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if let c = model.copied {
                Label("Copied \(c.prefix(30))", systemImage: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(.green)
            } else {
                Text(model.editable ? "⇥ replace · ⌥1-3 alternative · esc" : "⇥ copy · click to copy · esc")
                    .font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
            }
            Spacer()
            if model.ms > 0 { Text("\(model.ms) ms").font(.system(size: 9, design: .rounded)).foregroundStyle(.quaternary) }
        }
    }

    private func chips(_ items: [String], numbered: Bool) -> some View {
        FlowLayout(spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                HStack(spacing: 4) {
                    if numbered { Text("⌥\(i + 1)").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(.tertiary) }
                    Text(s).font(.system(size: 12))
                }
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(.primary.opacity(0.07)))
                .contentShape(Capsule())
                .onTapGesture { onCopy(s) }
            }
        }
    }
}

/// Einfacher Zeilenumbruch für Chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            x += s.width + spacing
            maxX = max(maxX, x - spacing)
            line = max(line, s.height)
        }
        return CGSize(width: min(width, maxX), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            line = max(line, s.height)
        }
    }
}
