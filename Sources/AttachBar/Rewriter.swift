import AppKit
import SwiftUI
import AttachBarCore

/// ⌥R: markierten Text besser formulieren und auf Rechtschreibung prüfen, in jeder App. Kleines Fenster an der
/// Markierung zeigt die verbesserte Fassung mit markierten Änderungen. ⇥ oder ↩ ersetzt die Markierung (in
/// Textfeldern, sonst kopieren), ⌥1 nur korrigiert, ⌥2/⌥3 kürzer oder anderer Ton, esc schließt.
/// ↩ wird nur abgefangen, solange das Fenster ein Ergebnis zeigt.
@MainActor
final class Rewriter {
    private let assistant: AssistantController
    private let model = RewriteModel()
    private let keys = KeyInterceptor()
    private let glow = GlowOverlay()
    private var cache: [String: RewriteResult] = [:]
    private var task: Task<Void, Never>?
    private var monitors: [Any] = []
    private var selection: Translator.Selection?
    private static let baseKeys: Set<KeyInterceptor.Key> = [.cancel, .confirm, .up, .down, .pick(0), .pick(1), .pick(2)]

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
        p.contentView = NSHostingView(rootView: RewriteView(model: model, onPick: { [weak self] s in self?.use(s) }))
        return p
    }()

    init(assistant: AssistantController) {
        self.assistant = assistant
        keys.allowed = Self.baseKeys
        keys.handler = { [weak self] key in self?.handle(key) }
    }

    func trigger() {
        if panel.isVisible { hide(); return }
        Task {
            guard let sel = await Translator.readSelection(maxLength: RewritePrompt.maxLength) else {
                NSSound.beep()
                return
            }
            show(sel)
        }
    }

    /// Vorschau ohne echte Markierung (Diagnose).
    func preview(text: String, rect: CGRect, canned: RewriteResult? = nil) {
        if let canned { cache[text] = canned }
        show(Translator.Selection(text: text, context: "", rect: rect, editable: true, app: "Preview"))
    }

    private func show(_ sel: Translator.Selection) {
        selection = sel
        model.reset(text: sel.text, editable: sel.editable)
        keys.allowed = Self.baseKeys
        layout()
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.appeared = true }
        keys.start()
        watch()

        if let hit = cache[sel.text] { set(hit); return }
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else {
            model.fail("Set up a language model in Settings → Writing assistant to improve text.")
            layout()
            return
        }
        let variants = sel.text.count <= RewritePrompt.variantLimit
        task?.cancel()
        task = Task {
            let started = Date()
            do {
                let raw = try await llm.complete(system: RewritePrompt.system(wantsVariants: variants),
                                                 user: RewritePrompt.user(text: sel.text, app: sel.app),
                                                 schema: RewritePrompt.schema,
                                                 maxTokens: RewritePrompt.maxTokens(for: sel.text))
                guard !Task.isCancelled else { return }
                guard let r = RewritePrompt.parse(raw, original: sel.text) else { model.fail("No result received."); layout(); return }
                cache[sel.text] = r
                if cache.count > 100 { cache.removeAll() }
                model.ms = Int(Date().timeIntervalSince(started) * 1000)
                set(r)
            } catch {
                if Task.isCancelled { return }
                model.fail(error.localizedDescription)
                layout()
            }
        }
    }

    private func set(_ r: RewriteResult) {
        withAnimation(.easeOut(duration: 0.2)) { model.set(r) }
        keys.allowed = Self.baseKeys.union([.enter])     // ↩ übernimmt erst, wenn es etwas zu übernehmen gibt
        layout()
    }

    private func handle(_ key: KeyInterceptor.Key) {
        switch key {
        case .cancel: hide()
        case .confirm, .enter: if let r = model.result { use(model.selectedText(r)) }
        case .up, .down:
            guard let r = model.result else { return }
            let count = 1 + r.choices.count
            withAnimation(.easeOut(duration: 0.12)) {
                model.selected = (model.selected + (key == .down ? 1 : count - 1)) % count
            }
        case .pick(let i):
            if let r = model.result, r.choices.indices.contains(i) { use(r.choices[i].text) }
        default: break
        }
    }

    /// In Textfeldern die Markierung ersetzen (mit Lichtstreif), sonst kopieren.
    private func use(_ text: String) {
        guard let sel = selection else { return }
        if sel.editable {
            hide()
            if let r = sel.rect { glow.flash(around: r.insetBy(dx: -6, dy: -3)) }
            Keys.insert(sel.lead + text + sel.trail)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            model.copied = true
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                if model.copied { hide() }
            }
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
                // ⌥R selbst löst das nicht aus; abgefangene Tasten kommen hier gar nicht an
                MainActor.assumeIsolated { if e.keyCode != 15 { self?.hide() } }
            },
        ].compactMap { $0 }
    }

    private func layout() {
        guard let view = panel.contentView else { return }
        let size = view.fittingSize
        let anchor = selection?.rect ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        var origin = NSPoint(x: anchor.minX - 14, y: anchor.minY - size.height + 6)   // unter der Markierung
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        if let s = screen?.visibleFrame {
            if origin.y < s.minY + 4 { origin.y = anchor.maxY - 6 }                   // sonst darüber
            if origin.y + size.height > s.maxY - 4 {                                   // passt beides nicht: rechts daneben
                origin = NSPoint(x: anchor.maxX + 4, y: s.maxY - size.height - 4)
                if origin.x + size.width > s.maxX - 4 { origin.x = s.maxX - size.width - 4 }
            }
            origin.x = min(max(s.minX + 4, origin.x), s.maxX - size.width - 4)
            origin.y = min(max(s.minY + 4, origin.y), s.maxY - size.height - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

// MARK: Ansicht

@MainActor
final class RewriteModel: ObservableObject {
    @Published var text = ""
    @Published var result: RewriteResult?
    @Published var error: String?
    @Published var editable = false
    @Published var appeared = false
    @Published var copied = false
    @Published var ms = 0
    /// 0: verbesserte Fassung, 1…3: die Alternativen (⌥1 bis ⌥3)
    @Published var selected = 0
    let start = Date()

    func reset(text: String, editable: Bool) {
        self.text = text; self.editable = editable
        result = nil; error = nil; copied = false; appeared = false; ms = 0; selected = 0
    }
    func selectedText(_ r: RewriteResult) -> String {
        selected > 0 && r.choices.indices.contains(selected - 1) ? r.choices[selected - 1].text : r.improved
    }
    func set(_ r: RewriteResult) { result = r; error = nil }
    func fail(_ msg: String) { error = msg }
}

struct RewriteView: View {
    @ObservedObject var model: RewriteModel
    let onPick: (String) -> Void

    private var width: CGFloat { model.text.count < 160 ? 380 : 500 }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { t in
            let angle = t.date.timeIntervalSince(model.start) * (model.result == nil && model.error == nil ? 220 : 40)
            content
                .padding(14)
                .frame(width: width, alignment: .leading)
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
        VStack(alignment: .leading, spacing: 9) {
            header
            if let err = model.error {
                Text(err).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let r = model.result {
                result(r)
            } else {
                Text(model.text)
                    .font(.system(size: 13.5)).foregroundStyle(.tertiary)
                    .lineLimit(8).fixedSize(horizontal: false, vertical: true)
                    .redacted(reason: .placeholder)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "wand.and.sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: Array(Glow.colors.prefix(3)), startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(model.result == nil && model.error == nil ? "Improving…" : "Improved")
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 6)
            if let r = model.result {
                let n = TextDiff.changedWords(old: model.text, new: r.improved)
                Text(n == 0 ? "already good" : "\(n) \(n == 1 ? "change" : "changes")")
                    .font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(.primary.opacity(0.08)))
            }
        }
    }

    @ViewBuilder private func result(_ r: RewriteResult) -> some View {
        Text(highlighted(old: model.text, new: r.improved))
            .font(.system(size: 13.5))
            .lineSpacing(2)
            .lineLimit(18)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.disabled)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selection(model.selected == 0))
            .padding(.horizontal, -7)
            .contentShape(Rectangle())
            .onTapGesture { onPick(r.improved) }
        if !r.notes.isEmpty {
            FlowLayout(spacing: 5) {
                ForEach(Array(r.notes.enumerated()), id: \.offset) { _, n in
                    Label(n, systemImage: "checkmark").font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(.primary.opacity(0.06)))
                }
            }
        }
        if !r.choices.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(r.choices.enumerated()), id: \.offset) { i, c in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("⌥\(i + 1)").font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.tertiary)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.08)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                            Text(c.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "))
                                .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.8)).lineLimit(2)
                        }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))
                    .background(selection(model.selected == i + 1))
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(c.text) }
                }
            }
        }
        HStack {
            if model.copied {
                Label("Copied", systemImage: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(.green)
            } else {
                Text(model.editable ? "↑↓ choose · ↩ replace · ⌥1-3 · esc" : "↑↓ choose · ↩ copy · click to copy · esc")
                    .font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
            }
            Spacer()
            if model.ms > 0 { Text("\(model.ms) ms").font(.system(size: 9, design: .rounded)).foregroundStyle(.quaternary) }
        }
    }

    /// Rahmen der gewählten Fassung (wie in der Antwortkarte).
    @ViewBuilder private func selection(_ on: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        if on {
            shape.fill(.primary.opacity(0.07))
                .overlay(shape.strokeBorder(LinearGradient(colors: Array(Glow.colors.prefix(5)), startPoint: .leading,
                                                           endPoint: .trailing), lineWidth: 1.3))
        } else {
            shape.fill(.clear)
        }
    }

    /// Verbesserte Fassung, geänderte Wörter farbig hinterlegt.
    private func highlighted(old: String, new: String) -> AttributedString {
        var out = AttributedString()
        for seg in TextDiff.segments(old: old, new: new) {
            var a = AttributedString(seg.text)
            if seg.changed {
                a.foregroundColor = Color(nsColor: .systemPurple)
                a.backgroundColor = Glow.colors[0].opacity(0.16)
            }
            out += a
        }
        return out
    }
}

/// Diagnose: AttachBar --rewrite-frames <Ordner> speichert das Fenster mit einem erfundenen Beispiel als Bild.
enum RewriteFrames {
    @MainActor static func render(to dir: URL) {
        let original = "hey, sorry das ich mich erst jetzt melde, war die letzte woche voll im stress. passt dir donnerstag um 3 noch? sonst geht auch freitag vormittag"
        let model = RewriteModel()
        model.reset(text: original, editable: true)
        model.appeared = true
        model.ms = 1656
        if CommandLine.arguments.contains("--select2") { model.selected = 2 }
        model.set(RewriteResult(language: "de",
            improved: "Hey, sorry, dass ich mich erst jetzt melde, war die letzte Woche voll im Stress. Passt dir Donnerstag um 3 noch? Sonst geht auch Freitagvormittag.",
            corrected: "Hey, sorry, dass ich mich erst jetzt melde, war die letzte Woche voll im Stress. Passt dir Donnerstag um 3 noch? Sonst geht auch Freitag Vormittag.",
            variants: [.init(label: "Kürzer", text: "Sorry für die späte Rückmeldung, war im Stress. Passt Donnerstag um 3 noch? Sonst Freitagvormittag."),
                       .init(label: "Förmlicher", text: "Bitte entschuldigen Sie die späte Rückmeldung. Passt es Ihnen am Donnerstag um 3 noch?")],
            notes: ["Komma vor dass ergänzt", "dass mit Doppel-s", "Freitagvormittag zusammen"]))
        for (name, scheme) in [("dark", ColorScheme.dark), ("light", ColorScheme.light)] {
            let view = RewriteView(model: model, onPick: { _ in })
                .background(RoundedRectangle(cornerRadius: 30).fill(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96)))
                .environment(\.colorScheme, scheme)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("rewrite-\(name).png"))
            }
        }
    }
}
