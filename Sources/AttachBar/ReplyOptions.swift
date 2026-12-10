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
        panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration + 0.05))
            guard let self, !Task.isCancelled else { return }
            self.panel.orderOut(nil)
        }
    }
}

@MainActor
final class GlowModel: ObservableObject {
    @Published var cornerRadius: CGFloat = 10
    var duration = 0.7
    var start = Date()
}

struct GlowView: View {
    @ObservedObject var model: GlowModel

    var body: some View {
        TimelineView(.animation) { t in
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
    let start = Date()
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
    func showLoading(name: String, field: CGRect?, caret: CGRect?) {
        model.items = []
        model.loading = true
        model.selected = 0
        model.name = name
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

    func show(_ items: [InboxPrompt.Suggestion], name: String, field: CGRect?, caret: CGRect?) {
        model.loading = false
        model.items = Array(items.prefix(3))
        model.selected = 0
        model.name = name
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

    func hide() {
        model.appeared = false
        panel.orderOut(nil)
    }
}

struct ReplyOptionsView: View {
    @ObservedObject var model: ReplyOptionsModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { t in
            let angle = t.date.timeIntervalSince(model.start) * 40
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: Array(Glow.colors.prefix(3)), startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text("Replies").font(.system(size: 12, weight: .semibold))
                    if !model.name.isEmpty {
                        Text("in your tone with \(model.name)").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        .help("Drag to move, double-click to reset")
                    Text("↑↓  ↩  esc").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 4)
                if model.loading {
                    ForEach(0..<3, id: \.self) { i in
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
                    .strokeBorder(Glow.gradient(angle), lineWidth: 1.5)
                    .opacity(0.9)
            )
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Glow.gradient(angle), lineWidth: 8).blur(radius: 12).opacity(0.45)
            )
            .padding(14)
            .scaleEffect(model.appeared ? 1 : 0.96, anchor: .bottom)
            .opacity(model.appeared ? 1 : 0)
        }
        .fixedSize()
    }

    @ViewBuilder
    private func row(_ i: Int, _ s: InboxPrompt.Suggestion, angle: Double) -> some View {
        let on = i == model.selected
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("⌥\(i + 1)").font(.system(size: 9, weight: .bold, design: .rounded))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)
                Text(s.label.isEmpty ? "Option \(i + 1)" : s.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(on ? AnyShapeStyle(LinearGradient(colors: [Glow.colors[0], Glow.colors[2]], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(.secondary))
            }
            // Vorschau ohne Zeilenumbrüche ("Hallo Silvia,\n…" kostet sonst eine Zeile); eingefügt wird der Originaltext.
            // Nur die gewählte Antwort ganz, die anderen einzeilig: Die Karte bleibt klein.
            Text(s.text.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 13))
                .foregroundStyle(on ? .primary : .secondary)
                .lineLimit(on ? 4 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(on ? Color.primary.opacity(0.08) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(on ? AnyShapeStyle(Glow.gradient(angle * 3)) : AnyShapeStyle(Color.clear), lineWidth: 1)
        )
    }
}

/// Das Panel wird nie aktiv (der Fokus bleibt im Chat): Es nimmt den ersten Klick an und lässt sich mit der Maus
/// verschieben. Doppelklick setzt den Platz zurück. Gezogen wird mit eigener Mausverfolgung (globale Position des
/// Ereignisses), das funktioniert auch für ein Fenster, das nie aktiv wird.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    var onMoved: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Alle Klicks landen hier (SwiftUI würde sie sonst an eigene Unteransichten geben).
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) != nil ? self : nil }

    private static func screenPoint(_ e: NSEvent) -> NSPoint {
        guard let g = e.cgEvent?.location else { return NSEvent.mouseLocation }
        let top = NSScreen.screens.first?.frame.maxY ?? 0           // globale Koordinaten: oben links, Cocoa: unten links
        return NSPoint(x: g.x, y: top - g.y)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick(); return }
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
        if moved { onMoved() }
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
