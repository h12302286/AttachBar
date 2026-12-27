import AppKit
import SwiftUI
import AttachBarCore

/// Farben des Leuchtens (wie die Kante von Apple Intelligence: Lila, Rosa, Blau, Rot, Orange).
enum Glow {
    static let colors: [Color] = [
        Color(red: 0.74, green: 0.51, blue: 0.95), Color(red: 0.96, green: 0.73, blue: 0.92),
        Color(red: 0.55, green: 0.62, blue: 1.00), Color(red: 1.00, green: 0.40, blue: 0.47),
        Color(red: 1.00, green: 0.73, blue: 0.44), Color(red: 0.74, green: 0.51, blue: 0.95),
    ]
    static func gradient(_ angle: Double) -> AngularGradient {
        AngularGradient(colors: colors, center: .center, angle: .degrees(angle))
    }
}

/// Beim Einsetzen: ein weicher Lichtstreif zieht einmal durch das Eingabefeld, eine feine Kante blendet mit aus.
/// Kurz (0,7 s) und dezent, damit man sofort weiterschreiben kann.
@MainActor
final class GlowOverlay {
    private let model = GlowModel()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: GlowView(model: model))
        return p
    }()
    private var hideTask: Task<Void, Never>?
    static let pad: CGFloat = 6

    /// Rahmen in Cocoa-Koordinaten (wie das Feld).
    func flash(around field: CGRect, duration: Double = 0.7) {
        guard field.width > 10, field.height > 6 else { return }
        panel.setFrame(field.insetBy(dx: -Self.pad, dy: -Self.pad), display: false)
        model.cornerRadius = min(18, max(6, field.height / 2.5))
        model.duration = duration
        model.start = Date()
        model.running = true
        panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration + 0.05))
            guard let self, !Task.isCancelled else { return }
            self.model.running = false
            self.panel.orderOut(nil)
        }
    }
}

@MainActor
final class GlowModel: ObservableObject {
    @Published var cornerRadius: CGFloat = 10
    /// Nur während das Panel zu sehen ist: sonst rechnet die Animation unsichtbar weiter.
    @Published var running = false
    var duration = 0.7
    var start = Date()
}

struct GlowView: View {
    @ObservedObject var model: GlowModel

    var body: some View {
        TimelineView(.animation(paused: !model.running)) { t in
            let p = min(1, max(0, t.date.timeIntervalSince(model.start) / model.duration))
            GlowSweep(progress: p, cornerRadius: model.cornerRadius)
                .padding(GlowOverlay.pad)
        }
    }
}

/// Ein Bild der Animation bei Fortschritt 0…1 (eigene Ansicht, damit sie sich auch ohne Bildschirm prüfen lässt).
struct GlowSweep: View {
    let progress: Double
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // Ein- und Ausblenden: schnell rein (15 %), sanft raus (ab 55 %)
        let fade = progress < 0.15 ? progress / 0.15 : progress > 0.55 ? max(0, 1 - (progress - 0.55) / 0.45) : 1
        let eased = 1 - pow(1 - progress, 3)          // Streif bremst zum Ende ab
        GeometryReader { g in
            let band = max(60, g.size.width * 0.35)
            ZStack(alignment: .leading) {
                LinearGradient(colors: [.clear, Glow.colors[0].opacity(0.45), Glow.colors[1].opacity(0.55),
                                        Glow.colors[2].opacity(0.45), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .blur(radius: 10)
                    .offset(x: -band + (g.size.width + band) * eased)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .leading)
            .clipShape(shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: Array(Glow.colors.prefix(5)), startPoint: .leading,
                                                       endPoint: .trailing), lineWidth: 1.2).opacity(0.8))
        }
        .opacity(fade)
    }
}

// MARK: Drei Antworten zur Auswahl (WhatsApp, Nachrichten)

@MainActor
final class ReplyOptionsModel: ObservableObject {
    @Published var items: [InboxPrompt.Suggestion] = []
    @Published var selected = 0
    @Published var name = ""
    @Published var width: CGFloat = 420
    @Published var appeared = false
    @Published var loading = false
    /// Der Schlüssel fürs gewählte Modell ist nicht lesbar: Das kleine Modell auf dem Mac hat geschrieben.
    @Published var locked = false
    /// Mail (Briefstil, blau, mehrzeilige Vorschau) oder Chat (Sprechblasen, grün).
    @Published var mail = false
    /// Mail: zweite Zeile im Kopf (Tipp mit den Stichworten); leer: "Full drafts in your tone". `rows`: Platzhalter beim Laden.
    @Published var note = ""
    var rows = 3
    /// Antwort unter der Maus (nil: keine) und die gerade per Doppelklick gewählte (kurzes Aufleuchten).
    @Published var hovered: Int?
    @Published var pressed: Int?
    /// Rahmen der Antworten in der Karte (oben links = 0,0), für Maus-Treffer.
    var rowFrames: [Int: CGRect] = [:]
    let start = Date()
    /// Klick wählt eine Antwort aus, Doppelklick setzt sie ein.
    var onSelect: (Int) -> Void = { _ in }
    var onPick: (Int) -> Void = { _ in }
    /// Nach dem Ziehen mit der Maus und nach Doppelklick (zurück an den Standardplatz).
    var onDrag: () -> Void = {}
    var onReset: () -> Void = {}
}

@MainActor
final class ReplyOptionsController {
    let model = ReplyOptionsModel()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = false   // verschiebbar; das Panel wird nie Hauptfenster, der Fokus bleibt im Chat
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        let view = FirstMouseHostingView(rootView: ReplyOptionsView(model: model))
        view.onMoved = { [weak self] in self?.model.onDrag() }
        view.onDoubleClick = { [weak self] in self?.model.onReset() }
        view.rowAt = { [weak self] p in
            guard let self else { return nil }
            return self.model.rowFrames.first { $0.value.contains(p) }?.key
        }
        view.onHover = { [weak self] i in
            guard let self, self.model.hovered != i else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.75)) { self.model.hovered = i }
        }
        view.onRowClick = { [weak self] i, count in
            guard let self else { return }
            if i == ReplyOptionsView.unlockRow { Keychain.unlock(asked: true); return }
            guard self.model.items.indices.contains(i) else { return }
            if count >= 2 {
                withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { self.model.pressed = i }
                // Kurz aufleuchten lassen, dann einsetzen
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { self.model.onPick(i); self.model.pressed = nil }
            } else {
                self.model.onSelect(i)
            }
        }
        p.contentView = view
        // Jede Bewegung, die nicht von layout() kommt, hat die Person selbst gemacht: Platz merken
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isLayingOut else { return }
                self.model.onDrag()
            }
        }
        return p
    }()

    var isVisible: Bool { panel.isVisible }
    var isLocked: () -> Bool = { false }
    private var lastField: CGRect?
    private var lastCaret: CGRect?
    /// Platz ohne Verschieben (rechtsbündig über dem Feld) und Beginn des aktuellen Ziehens.
    private var defaultOrigin: NSPoint = .zero
    private static let offsetKey = "replyCardOffset"
    private var isLayingOut = false
    private var moveObserver: Any?

    /// Wohin die Karte zuletzt geschoben wurde, relativ zum Standardplatz. Gilt für alle Chats und Apps.
    private var offset: CGSize {
        get {
            let a = UserDefaults.standard.array(forKey: Self.offsetKey) as? [Double] ?? []
            return a.count == 2 ? CGSize(width: a[0], height: a[1]) : .zero
        }
        set { UserDefaults.standard.set([Double(newValue.width), Double(newValue.height)], forKey: Self.offsetKey) }
    }

    init() {
        model.onDrag = { [weak self] in
            guard let self else { return }
            let o = self.panel.frame.origin
            self.offset = CGSize(width: o.x - self.defaultOrigin.x, height: o.y - self.defaultOrigin.y)
        }
        model.onReset = { [weak self] in
            guard let self else { return }
            self.offset = .zero
            self.layout(field: self.lastField, caret: self.lastCaret)
        }
    }


    /// Etwa halb so breit wie das Eingabefeld: Die Karte sitzt rechts (eigene Seite des Chats), links bleiben die
    /// eingehenden Nachrichten lesbar, auf die man antwortet.
    static func width(for field: CGRect?) -> CGFloat {
        min(440, max(320, (field?.width ?? 640) * 0.5))
    }

    /// Sofort zeigen, während die Antworten noch geschrieben werden.
    func showLoading(name: String, field: CGRect?, caret: CGRect?, mail: Bool = false) {
        model.mail = mail
        model.items = []
        model.loading = true
        model.selected = 0
        model.hovered = nil
        model.name = name
        model.locked = isLocked()
        model.width = Self.width(for: field)
        model.appeared = false
        layout(field: field, caret: caret)
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { model.appeared = true }
    }

    /// Antworten in die schon sichtbare Karte einsetzen.
    func fill(_ items: [InboxPrompt.Suggestion], field: CGRect?, caret: CGRect?) {
        withAnimation(.easeOut(duration: 0.25)) {
            model.items = Array(items.prefix(3))
            model.loading = false
            model.selected = 0
        }
        layout(field: field, caret: caret)
    }

    func show(_ items: [InboxPrompt.Suggestion], name: String, field: CGRect?, caret: CGRect?, mail: Bool = false) {
        model.mail = mail
        model.loading = false
        model.items = Array(items.prefix(3))
        model.selected = 0
        model.hovered = nil
        model.name = name
        model.locked = isLocked()
        model.width = Self.width(for: field)
        model.appeared = false
        layout(field: field, caret: caret)
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { model.appeared = true }
    }

    func select(_ i: Int) {
        withAnimation(.easeOut(duration: 0.15)) { model.selected = i }
        // Die gewählte Antwort zeigt mehr Zeilen: Größe anpassen, Unterkante bleibt am Feld
        layout(field: lastField, caret: lastCaret)
    }

    func layout(field: CGRect?, caret: CGRect?) {
        guard let view = panel.contentView else { return }
        lastField = field
        lastCaret = caret
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        let anchor = field ?? caret ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        // Über dem Feld, rechtsbündig (Chat-Eingaben liegen unten, eingehende Nachrichten links); passt es nicht,
        // darunter. Die Ansicht hat 14 pt Rand für den Leuchtschein: so sitzt die Karte selbst bündig am Feld.
        let inset: CGFloat = 14
        var origin = NSPoint(x: field != nil ? anchor.maxX - size.width + inset : anchor.minX - inset,
                             y: anchor.maxY + 6 - inset)
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        if let s = screen?.frame {
            if origin.y + size.height > s.maxY { origin.y = anchor.minY - size.height - 6 }
            origin.x = min(max(s.minX + 4, origin.x), s.maxX - size.width - 4)
            origin.y = max(s.minY + 4, origin.y)
        }
        defaultOrigin = origin
        // Selbst verschoben: dort bleiben (aber nie ganz vom Bildschirm)
        let off = offset
        if off != .zero, let s = screen?.frame {
            origin.x = min(max(s.minX - inset, origin.x + off.width), s.maxX - size.width + inset)
            origin.y = min(max(s.minY - inset, origin.y + off.height), s.maxY - size.height + inset)
        }
        isLayingOut = true
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        isLayingOut = false
    }

    /// Selbsttest fürs Ziehen (nur --options-preview --drag-selftest): echte Mausereignisse an das eigene Panel,
    /// ohne den Cursor zu bewegen. Liefert die Verschiebung des Fensters.
    func selfTestDrag(dx: CGFloat, dy: CGFloat) -> CGSize {
        let before = panel.frame.origin
        let at = NSPoint(x: panel.frame.width / 2, y: panel.frame.height - 40)
        func ev(_ type: NSEvent.EventType, _ k: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: at.x + dx * k, y: at.y + dy * k), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(ev(.leftMouseDragged, 0.5), atStart: false)
        NSApp.postEvent(ev(.leftMouseDragged, 1), atStart: false)
        NSApp.postEvent(ev(.leftMouseUp, 1), atStart: false)
        panel.sendEvent(ev(.leftMouseDown, 0))
        return CGSize(width: panel.frame.origin.x - before.x, height: panel.frame.origin.y - before.y)
    }

    /// Selbsttest für Maus (nur --options-preview --mouse-selftest): Überfahren und Doppelklick auf Antwort 2
    /// als Ereignisse an das eigene Panel. Liefert (getroffene Antwort beim Überfahren, eingesetzte Antwort).
    func selfTestMouse() async -> (hovered: Int?, picked: Int?) {
        guard let frame = model.rowFrames[1], let view = panel.contentView else { return (nil, nil) }
        let flipped = view.isFlipped
        let inView = NSPoint(x: frame.midX, y: flipped ? frame.midY : view.bounds.height - frame.midY)
        let inWindow = view.convert(inView, to: nil)
        func ev(_ type: NSEvent.EventType, clicks: Int) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        view.mouseMoved(with: ev(.mouseMoved, clicks: 0))
        try? await Task.sleep(for: .milliseconds(300))
        let hovered = model.hovered
        var picked: Int?
        let old = model.onPick
        model.onPick = { picked = $0 }
        panel.sendEvent(ev(.leftMouseDown, clicks: 2))
        try? await Task.sleep(for: .milliseconds(400))
        model.onPick = old
        return (hovered, picked)
    }

    func hide() {
        model.appeared = false
        panel.orderOut(nil)
    }
}

struct ReplyOptionsView: View {
    @ObservedObject var model: ReplyOptionsModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.appeared)) { t in
            let angle = t.date.timeIntervalSince(model.start) * 40
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: model.mail ? "envelope.fill" : "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(LinearGradient(colors: accent, startPoint: .topLeading, endPoint: .bottomTrailing)))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.mail ? (model.name.isEmpty ? "Mail reply" : "Reply to \(model.name)")
                                        : (model.name.isEmpty ? "Chat replies" : "Reply to \(model.name)"))
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text(model.mail ? (model.note.isEmpty ? "Full drafts in your tone" : model.note) : "Short replies in your tone")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        .help("Drag to move, double-click to reset")
                    Text("↑↓  ↩  esc").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 4)
                if model.locked { unlockNote }
                if model.loading {
                    ForEach(0..<(model.mail ? model.rows : 3), id: \.self) { i in
                        VStack(alignment: .leading, spacing: 5) {
                            RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.10)).frame(width: 70, height: 9)
                            RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.07)).frame(width: [240, 180, 210][i], height: 12)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .opacity(0.55 + 0.45 * abs(sin(angle / 30 + Double(i) * 0.6)))
                    }
                }
                ForEach(Array(model.items.enumerated()), id: \.offset) { i, s in
                    row(i, s, angle: angle)
                        .opacity(model.appeared ? 1 : 0)
                        .offset(y: model.appeared ? 0 : 8)
                        .animation(.spring(response: 0.4, dampingFraction: 0.8).delay(0.05 * Double(i)), value: model.appeared)
                }
            }
            .padding(10)
            .frame(width: model.width, alignment: .leading)
            .background(VisualEffectBackground(cornerRadius: 16))
            // Die Unschärfe gilt für macOS als durchsichtig: Klicks gingen durch die Karte an den Chat dahinter.
            // Eine unsichtbare Fläche (2 % Deckkraft) macht die Karte anfassbar, damit man sie ziehen kann.
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.02)))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(border(angle), lineWidth: 1.5)
                    .opacity(0.9)
            )
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(border(angle), lineWidth: 8).blur(radius: 12).opacity(0.4)
            )
            .padding(14)
            .scaleEffect(model.appeared ? 1 : 0.96, anchor: .bottom)
            .opacity(model.appeared ? 1 : 0)
        }
        .fixedSize()
        .coordinateSpace(name: "card")
        .onPreferenceChange(RowFramesKey.self) { frames in
            MainActor.assumeIsolated { model.rowFrames = frames }
        }
    }

    static let unlockRow = 99

    private var unlockNote: some View {
        HStack(spacing: 7) {
            Image(systemName: "key.fill").font(.system(size: 10)).foregroundStyle(.orange)
            Text("Simple replies: your AI key is locked").font(.system(size: 11)).lineLimit(1)
            Spacer(minLength: 4)
            Text("Unlock").font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(model.hovered == Self.unlockRow ? 0.22 : 0.12)))
        .background(GeometryReader { g in Color.clear.preference(key: RowFramesKey.self, value: [Self.unlockRow: g.frame(in: .named("card"))]) })
        .help("Click, enter your Mac password and choose Always Allow. Then your own AI model writes again.")
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }

    /// Mail: Blau bis Violett. Chat: Grün bis Türkis.
    private var accent: [Color] {
        model.mail ? [Color(red: 0.25, green: 0.52, blue: 1.0), Color(red: 0.50, green: 0.38, blue: 0.98)]
                   : [Color(red: 0.15, green: 0.78, blue: 0.45), Color(red: 0.10, green: 0.65, blue: 0.75)]
    }

    private func border(_ angle: Double) -> AngularGradient {
        let c = accent
        return AngularGradient(colors: [c[0], c[1], c[0].opacity(0.5), c[1], c[0]], center: .center,
                               angle: .degrees(angle))
    }

    @ViewBuilder
    private func row(_ i: Int, _ s: InboxPrompt.Suggestion, angle: Double) -> some View {
        let on = i == model.selected
        let hover = model.hovered == i
        let pressed = model.pressed == i
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("⌥\(i + 1)").font(.system(size: 9, weight: .bold, design: .rounded))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)
                Text(s.label.isEmpty ? "Option \(i + 1)" : s.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(on || hover ? AnyShapeStyle(LinearGradient(colors: accent, startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(.secondary))
                Spacer(minLength: 4)
                // Beim Überfahren: Hinweis, dass ein Doppelklick einsetzt
                HStack(spacing: 3) {
                    Image(systemName: "cursorarrow.click.2").font(.system(size: 9, weight: .semibold))
                    Text("Insert").font(.system(size: 9.5, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(LinearGradient(colors: accent, startPoint: .leading, endPoint: .trailing))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Look.tint.opacity(0.07)))
                .opacity(hover ? 1 : 0)
                .offset(x: hover ? 0 : 6)
            }
            // Vorschau ohne Zeilenumbrüche ("Hallo Silvia,\n…" kostet sonst eine Zeile); eingefügt wird der Originaltext.
            // Nur die gewählte Antwort ganz, die anderen einzeilig: Die Karte bleibt klein.
            if model.mail {
                // Mail: wie ein Brief, Absätze bleiben; die gewählte Antwort fast ganz, die anderen zwei Zeilen
                Text(on ? s.text : s.text.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .foregroundStyle(on ? .primary : .secondary)
                    .lineLimit(on ? 12 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, on ? 10 : 0).padding(.vertical, on ? 8 : 0)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Look.tint.opacity(on ? 0.05 : 0)))
                    .overlay(alignment: .leading) {
                        if on {
                            RoundedRectangle(cornerRadius: 1.5).fill(LinearGradient(colors: accent, startPoint: .top, endPoint: .bottom))
                                .frame(width: 3).padding(.vertical, 6)
                        }
                    }
                    .padding(.top, 2)
            } else {
                // Chat: als Sprechblase, so wie sie im Chat aussähe
                Text(s.text.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 13))
                    .foregroundStyle(on ? .primary : .secondary)
                    .lineLimit(on ? 4 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(
                        UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, bottomTrailingRadius: 3,
                                               topTrailingRadius: 12, style: .continuous)
                            .fill(on ? AnyShapeStyle(LinearGradient(colors: accent.map { $0.opacity(0.28) }, startPoint: .leading, endPoint: .trailing))
                                     : AnyShapeStyle(Look.tint.opacity(0.06)))
                    )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Look.tint.opacity(on ? 0.08 : hover ? 0.05 : 0))
                // Beim Überfahren ein weicher farbiger Schein von links
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [accent[0].opacity(0.18), accent[1].opacity(0.08), .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .opacity(hover || pressed ? 1 : 0)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(on || hover ? AnyShapeStyle(border(angle * 3)) : AnyShapeStyle(Color.clear),
                              lineWidth: pressed ? 2 : 1)
                .opacity(on ? 1 : hover ? 0.6 : 0)
        )
        .shadow(color: accent[0].opacity(hover ? 0.25 : 0), radius: hover ? 8 : 0)
        .scaleEffect(pressed ? 0.97 : hover ? 1.012 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: hover)
        .animation(.spring(response: 0.2, dampingFraction: 0.6), value: pressed)
        .background(GeometryReader { g in
            Color.clear.preference(key: RowFramesKey.self, value: [i: g.frame(in: .named("card"))])
        })
    }
}

struct RowFramesKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Das Panel wird nie aktiv (der Fokus bleibt im Chat): Es nimmt den ersten Klick an und lässt sich mit der Maus
/// verschieben. Doppelklick setzt den Platz zurück. Gezogen wird mit eigener Mausverfolgung (globale Position des
/// Ereignisses), das funktioniert auch für ein Fenster, das nie aktiv wird.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    var onMoved: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    /// Antwort an einem Punkt der Karte (oben links = 0,0), Überfahren und Klicks darauf.
    var rowAt: (CGPoint) -> Int? = { _ in nil }
    var onHover: (Int?) -> Void = { _ in }
    var onRowClick: (Int, Int) -> Void = { _, _ in }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        // activeAlways: das Panel wird nie aktiv, soll aber trotzdem aufs Überfahren reagieren
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    private func cardPoint(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return isFlipped ? p : CGPoint(x: p.x, y: bounds.height - p.y)
    }
    override func mouseMoved(with event: NSEvent) { onHover(rowAt(cardPoint(event))) }
    override func mouseEntered(with event: NSEvent) { onHover(rowAt(cardPoint(event))) }
    override func mouseExited(with event: NSEvent) { onHover(nil) }
    /// Alle Klicks landen hier (SwiftUI würde sie sonst an eigene Unteransichten geben).
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) != nil ? self : nil }

    private static func screenPoint(_ e: NSEvent) -> NSPoint {
        guard let g = e.cgEvent?.location else { return NSEvent.mouseLocation }
        let top = NSScreen.screens.first?.frame.maxY ?? 0           // globale Koordinaten: oben links, Cocoa: unten links
        return NSPoint(x: g.x, y: top - g.y)
    }

    override func mouseDown(with event: NSEvent) {
        let row = rowAt(cardPoint(event))
        if event.clickCount >= 2 {
            if let row { onRowClick(row, 2) } else { onDoubleClick() }
            return
        }
        guard let window else { return }
        let start = Self.screenPoint(event)
        let origin = window.frame.origin
        var moved = false
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = Self.screenPoint(e)
            let o = NSPoint(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y)
            if o != window.frame.origin { window.setFrameOrigin(o); moved = true }
            if e.type == .leftMouseUp { break }
        }
        if moved { onMoved() } else if let row { onRowClick(row, 1) }
    }
}


/// Diagnose: AttachBar --glow-frames <Ordner> speichert Einzelbilder der Einsetz-Animation über einem Musterfeld.
enum GlowFrames {
    @MainActor static func render(to dir: URL) {
        for (i, p) in [0.08, 0.25, 0.45, 0.65, 0.85].enumerated() {
            let view = ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.17))
                Text("Hab eins").font(.system(size: 15)).foregroundStyle(.white).padding(.leading, 16)
                GlowSweep(progress: p, cornerRadius: 14)
            }
            .frame(width: 560, height: 44)
            .padding(14)
            .background(Color(white: 0.08))
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("glow\(i).png"))
            }
        }
    }
}
