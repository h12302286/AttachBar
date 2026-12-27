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
    /// In der Karte gewählt, gilt nur für diese Markierung. Leer heißt: automatisch.
    private var pickedFrom: String?
    private var pickedTo: String?
    private var menu: NSMenu?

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
        p.contentView = NSHostingView(rootView: TranslateView(model: model, onCopy: { [weak self] s in self?.copy(s) },
                                                              onLanguage: { [weak self] target in self?.chooseLanguage(target: target) }))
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
            cache["\(languages.native)|\(text)|\(context.prefix(300))"] = canned
        }
        show(Selection(text: text, context: context, rect: rect, editable: true, app: "Preview"))
    }

    private func show(_ sel: Selection) {
        selection = sel
        placement.anchor = sel.rect ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        pickedFrom = nil
        pickedTo = nil
        model.reset(text: sel.text, editable: sel.editable)
        layout()
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.appeared = true }
        keys.start()
        watch()
        run(sel)
    }

    private var languages: (native: String, fallback: String, likely: [String]) {
        let (n, f) = TranslatePrompt.languages(setting: AppSettings.shared.translateTarget, preferred: Locale.preferredLanguages)
        return (n, f, TranslatePrompt.likely(native: n, fallback: f, preferred: Locale.preferredLanguages))
    }

    private func run(_ sel: Selection) {
        let (native, fallback, likely) = languages
        let chosen = pickedFrom != nil || pickedTo != nil
        let from = pickedFrom ?? TranslatePrompt.source(of: sel.text, context: sel.context, likely: likely, isWord: Self.isWord)
        var to = pickedTo ?? (from == native ? fallback : native)
        // Von Deutsch nach Deutsch ergibt keinen Sinn: dann in die andere eigene Sprache
        if to == from { to = from == native ? fallback : native }
        model.from = from ?? ""
        model.to = to

        let key = "\(chosen ? "\(from ?? "")>\(to)" : native)|\(sel.text)|\(sel.context.prefix(300))"
        task?.cancel()
        if let hit = cache[key] { model.set(hit); layout(); return }
        // Stärkeres Modell: trifft die Bedeutung im Kontext deutlich besser und ist kaum langsamer
        let llm = assistant.makeSmartLLM() ?? assistant.makeLLM()
        task = Task {
            let started = Date()
            func translate(_ from: String?, _ to: String) async throws -> TranslationResult? {
                guard let llm else { return await SystemTranslator.shared.translate(sel.text, context: sel.context, from: from, to: to) }
                return try await llm.translate(sel.text, context: sel.context, app: sel.app, from: from, to: to,
                                               native: native, fallback: fallback, chosen: chosen)
            }
            do {
                var found = try await translate(from, to)
                // Dasselbe Wort als Übersetzung ("Termin" → "Termin"): die Sprache war falsch geraten, andere Richtung nehmen
                if !chosen, TranslatePrompt.isShort(sel.text), let r = found, r.translation.lowercased() == sel.text.lowercased(),
                   let other = likely.first(where: { $0 != from && Self.isWord(sel.text, $0) }) {
                    let back = other == native ? fallback : native
                    if back != other, let t = try await translate(other, back), t.translation.lowercased() != sel.text.lowercased() { found = t }
                }
                guard !Task.isCancelled else { return }
                guard let t = found else {
                    model.fail(llm == nil ? Self.withoutModel(sel.text) : "No translation received.")
                    layout()
                    return
                }
                if cache.count > 200 { cache.removeAll() }
                cache[key] = t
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

    /// Ohne Modell: Definition aus dem macOS-Lexikon, wenn es eine gibt.
    private static func withoutModel(_ text: String) -> String {
        dictionaryDefinition(text).map { "No language model set up (Settings). Dictionary: \($0)" }
            ?? "Set up a language model in Settings → Writing assistant to translate."
    }

    /// Steht das Wort im Wörterbuch dieser Sprache? Auch großgeschrieben, weil "termin" sonst kein deutsches Wort wäre.
    static func isWord(_ word: String, _ language: String) -> Bool {
        ([word, word.lowercased()] + (language == "de" ? [word.capitalized] : [])).contains { isSpelled($0, language) }
    }

    /// Genau so geschrieben richtig?
    static func isSpelled(_ word: String, _ language: String) -> Bool {
        let checker = NSSpellChecker.shared
        guard let l = checker.availableLanguages.first(where: { $0 == language }) ?? checker.availableLanguages.first(where: { $0.hasPrefix(language + "_") })
        else { return false }
        return checker.checkSpelling(of: word, startingAt: 0, language: l, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    // MARK: Sprache wählen

    /// Menü an der Sprachanzeige oben rechts: Ausgangs- oder Zielsprache nur für diese Markierung.
    private func chooseLanguage(target: Bool) {
        guard selection != nil else { return }
        let m = NSMenu()
        m.autoenablesItems = false
        func add(_ title: String, _ code: String?, on: Bool) {
            let i = LanguageItem(title: title) { [weak self] in self?.pick(code, target: target) }
            i.state = on ? .on : .off
            m.addItem(i)
        }
        let codes = TranslatePrompt.choices(first: languages.likely)
        if !target {
            add("Detect automatically", nil, on: pickedFrom == nil)
            m.addItem(.separator())
        }
        for c in codes { add(TranslatePrompt.names[c] ?? c, c, on: target ? model.to == c : pickedFrom == c) }
        if target, AppSettings.shared.translateTarget != model.to, !model.to.isEmpty {
            let to = model.to
            m.addItem(.separator())
            m.addItem(LanguageItem(title: "Always translate into \(TranslatePrompt.names[to] ?? to)") {
                AppSettings.shared.translateTarget = to
            })
        }
        menu = m
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        menu = nil
    }

    func pick(_ code: String?, target: Bool) {
        guard let sel = selection else { return }
        if target { pickedTo = code } else { pickedFrom = code }
        model.restart()
        run(sel)
        layout()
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
        menu?.cancelTracking()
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

    private lazy var placement = AnchoredPanel(panel)

    /// An die Markierung setzen und im sichtbaren Bereich halten, auch wenn die Karte danach noch wächst.
    private func layout() {
        placement.place()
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
        // Webseiten und Electron-Apps kennen keine Zeichenbereiche, sondern Textmarken
        if !text.isEmpty, let e = el, context.isEmpty || rect == nil {
            let (around, box) = webSelection(e, text: text)
            if context.isEmpty { context = around }
            if rect == nil { rect = box }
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

    /// Satz um die Markierung und ihre Lage in Webinhalten (Safari, Chrome, Electron), über die Textmarken.
    private static func webSelection(_ start: AXUIElement, text: String) -> (String, CGRect?) {
        var el: AXUIElement? = start
        for _ in 0..<8 {
            guard let e = el else { break }
            var out: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, "AXSelectedTextMarkerRange" as CFString, &out) == .success, let range = out {
                func ask(_ name: String, _ arg: CFTypeRef) -> CFTypeRef? {
                    var v: CFTypeRef?
                    return AXUIElementCopyParameterizedAttributeValue(e, name as CFString, arg, &v) == .success ? v : nil
                }
                var box: CGRect?
                if let v = ask("AXBoundsForTextMarkerRange", range), CFGetTypeID(v) == AXValueGetTypeID() {
                    var r = CGRect.zero
                    if AXValueGetValue(v as! AXValue, .cgRect, &r), r.width > 1, r.height > 4, r.height < 4000 { box = r.flippedToCocoa }
                }
                var around = ""
                if CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() {
                    let first = AXTextMarkerRangeCopyStartMarker(range as! AXTextMarkerRange)
                    for name in ["AXParagraphTextMarkerRangeForTextMarker", "AXSentenceTextMarkerRangeForTextMarker", "AXLineTextMarkerRangeForTextMarker"] {
                        guard let r = ask(name, first), let s = ask("AXStringForTextMarkerRange", r) as? String, s.contains(text), s != text else { continue }
                        around = TranslatePrompt.sentence(around: (s as NSString).range(of: text), in: s)
                        break
                    }
                }
                return (around, box)
            }
            el = e.parent
        }
        return ("", nil)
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
    /// Richtung für die Anzeige oben rechts, schon während übersetzt wird
    @Published var from = ""
    @Published var to = ""
    let start = Date()

    func reset(text: String, editable: Bool) {
        self.text = text; self.editable = editable
        copied = nil; appeared = false
        restart()
    }
    func restart() { result = nil; error = nil; ms = 0 }
    func set(_ t: TranslationResult) {
        result = t; error = nil
        if !t.source.isEmpty { from = t.source }
        if !t.target.isEmpty { to = t.target }
    }
    func fail(_ msg: String) { error = msg }
}

struct TranslateView: View {
    @ObservedObject var model: TranslateModel
    let onCopy: (String) -> Void
    var onLanguage: (_ target: Bool) -> Void = { _ in }

    private var short: Bool { TranslatePrompt.isShort(model.text) }

    var body: some View {
        // Nur der Rand bewegt sich: der Inhalt wird nicht 30-mal je Sekunde neu gebaut
        content
            .padding(14)
            .frame(width: short ? 340 : 460, alignment: .leading)
            .background(VisualEffectBackground(cornerRadius: 16))
            .background {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.appeared)) { t in
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Glow.gradient(angle(t.date)), lineWidth: 8).blur(radius: 12).opacity(0.4)
                }
            }
            .overlay {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.appeared)) { t in
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Glow.gradient(angle(t.date)), lineWidth: 1.5)
                }
                .allowsHitTesting(false)
            }
            .padding(14)
            .scaleEffect(model.appeared ? 1 : 0.95, anchor: .top)
            .opacity(model.appeared ? 1 : 0)
        .fixedSize()
    }

    private func angle(_ now: Date) -> Double {
        now.timeIntervalSince(model.start) * (model.result == nil && model.error == nil ? 220 : 40)
    }

    /// Eine Sprache oben rechts: Klick öffnet die Auswahl.
    private func language(_ code: String, target: Bool) -> some View {
        HStack(spacing: 2) {
            Text(code.isEmpty ? "?" : code.prefix(2).uppercased()).font(.system(size: 10, weight: .bold, design: .rounded))
            Image(systemName: "chevron.down").font(.system(size: 6, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(.primary.opacity(0.08)))
        .contentShape(Capsule())
        .onTapGesture { onLanguage(target) }
        .help(target ? "Choose the language to translate into" : "Choose the language of the selected text")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(target ? "Translate into" : "Translate from") \(TranslatePrompt.names[code] ?? code)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onLanguage(target) }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AppLogo(size: 16)
                Text(short ? model.text : String(model.text.prefix(60)) + (model.text.count > 60 ? "…" : ""))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                if !model.to.isEmpty {
                    HStack(spacing: 3) {
                        language(model.from, target: false)
                        Image(systemName: "arrow.right").font(.system(size: 7, weight: .bold)).foregroundStyle(.tertiary)
                        language(model.to, target: true)
                    }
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
                Text((model.editable ? "⇥ replace" : "⇥ copy · click to copy") + (r.alternatives.isEmpty ? "" : " · ⌥1-3 alternative") + " · esc")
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

/// Menüeintrag mit Aktion.
@MainActor
final class LanguageItem: NSMenuItem {
    private var act: () -> Void = {}
    convenience init(title: String, act: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.act = act
        target = self
    }
    @objc private func fire() { act() }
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
