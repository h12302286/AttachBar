import AppKit
import SwiftUI
import AttachBarCore

// MARK: Frage-Check: "Steht die Antwort schon auf deinem Mac?"

@MainActor
final class QuestionCardModel: ObservableObject {
    struct Step: Identifiable, Equatable {
        let id: String
        let label: String
        let symbol: String
        var done = false
        var found = 0
    }
    struct Answer: Equatable {
        let text: String
        let note: String
        let source: String
        let open: URL?
    }
    enum Phase: Equatable { case searching, answer(Answer), nothing }

    @Published var phase: Phase = .searching
    @Published var steps: [Step] = []
    @Published var question = ""
    @Published var appeared = false
    @Published var copied = false
    var onClose: () -> Void = {}
}

@MainActor
final class QuestionCardController {
    let model = QuestionCardModel()
    private(set) var question: String?
    private(set) var pid: pid_t = 0
    private var hideTask: Task<Void, Never>?
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = ClickableHostingView(rootView: QuestionCardView(model: model))
        return p
    }()

    var isVisible: Bool { panel.isVisible }
    var hasAnswer: Bool { if case .answer = model.phase { return true } else { return false } }

    init() { model.onClose = { [weak self] in self?.hide() } }

    func showSearching(question: String, steps: [QuestionCardModel.Step], pid: pid_t, field: CGRect?, caret: CGRect?) {
        hideTask?.cancel()
        self.question = question
        self.pid = pid
        model.question = question
        model.steps = steps
        model.phase = .searching
        model.copied = false
        model.appeared = false
        layout(field: field, caret: caret)
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { model.appeared = true }
    }

    func step(_ id: String, found: Int) {
        guard let i = model.steps.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
            model.steps[i].done = true
            model.steps[i].found = found
        }
    }

    func showAnswer(_ a: QuestionCardModel.Answer, field: CGRect?, caret: CGRect?) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.phase = .answer(a) }
        layout(field: field, caret: caret)
        // Bleibt stehen, bis man es schließt oder die Frage löscht; spätestens nach 45 s weg
        hideLater(45)
    }

    /// Nichts gefunden: kurz sagen, dann verschwinden (dann einfach fragen).
    func showNothing(field: CGRect?, caret: CGRect?) {
        withAnimation(.easeOut(duration: 0.25)) { model.phase = .nothing }
        layout(field: field, caret: caret)
        hideLater(2.2)
    }

    func hide() {
        hideTask?.cancel()
        question = nil
        model.appeared = false
        panel.orderOut(nil)
    }

    private func hideLater(_ seconds: Double) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// Über dem Feld, linksbündig (die Antwort-Auswahl sitzt rechts).
    func layout(field: CGRect?, caret: CGRect?) {
        guard let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        let anchor = field ?? caret ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        let inset: CGFloat = 14
        var origin = NSPoint(x: anchor.minX - inset, y: anchor.maxY + 6 - inset)
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        if let s = screen?.frame {
            if origin.y + size.height > s.maxY { origin.y = anchor.minY - size.height - 6 }
            origin.x = min(max(s.minX + 4, origin.x), s.maxX - size.width - 4)
            origin.y = max(s.minY + 4, origin.y)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Bild der Karte für den Selbsttest (--question-preview): Suchen, dann Antwort.
    func snapshot() -> NSImage? {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let img = NSImage(size: view.bounds.size)
        img.addRepresentation(rep)
        return img
    }
}

/// Klicks auf Knöpfe gehen sofort durch, obwohl das Panel nie aktiv wird (der Fokus bleibt im Chat).
final class ClickableHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct QuestionCardView: View {
    @ObservedObject var model: QuestionCardModel
    @State private var hoverClose = false

    var body: some View {
        TimelineView(.animation(paused: !model.appeared)) { t in
            let angle = t.date.timeIntervalSinceReferenceDate * 40
            card(angle: angle)
                .padding(14)
        }
        .fixedSize()
    }

    private var gradientText: LinearGradient {
        LinearGradient(colors: [Glow.colors[0], Glow.colors[2]], startPoint: .leading, endPoint: .trailing)
    }

    @ViewBuilder
    private func card(angle: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 9) {
            header(angle: angle)
            switch model.phase {
            case .searching:
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(model.steps) { s in stepRow(s, angle: angle) }
                }
                .transition(.opacity)
            case .answer(let a):
                answer(a, angle: angle)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            case .nothing:
                Text("Nothing on your Mac, so just ask.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(shape.fill(.regularMaterial))
        .overlay(shape.strokeBorder(Glow.gradient(angle), lineWidth: model.phase == .searching ? 1.5 : 1).opacity(0.85))
        .shadow(color: Glow.colors[0].opacity(0.25), radius: 12)
        .scaleEffect(model.appeared ? 1 : 0.96, anchor: .bottomLeading)
        .opacity(model.appeared ? 1 : 0)
    }

    private func header(angle: Double) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(gradientText)
                .rotationEffect(.degrees(model.phase == .searching ? sin(angle / 20) * 12 : 0))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(gradientText)
            Spacer(minLength: 4)
            Button { model.onClose() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Look.tint.opacity(hoverClose ? 0.12 : 0.05)))
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
        }
    }

    private var title: String {
        switch model.phase {
        case .searching: return "Checking your Mac first…"
        case .answer: return "You already have this"
        case .nothing: return "Checked your Mac"
        }
    }

    private func stepRow(_ s: QuestionCardModel.Step, angle: Double) -> some View {
        HStack(spacing: 7) {
            ZStack {
                if s.done {
                    Image(systemName: s.found > 0 ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(s.found > 0 ? AnyShapeStyle(gradientText) : AnyShapeStyle(.tertiary))
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Circle()
                        .trim(from: 0, to: 0.7)
                        .stroke(Glow.gradient(angle * 4), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        .frame(width: 10, height: 10)
                        .rotationEffect(.degrees(angle * 6))
                }
            }
            .frame(width: 14)
            Image(systemName: s.symbol).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
            Text(s.label).font(.system(size: 11.5)).foregroundStyle(s.done ? .secondary : .primary)
            Spacer()
            if s.done {
                Text(s.found > 0 ? "\(s.found) found" : "nothing")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private func answer(_ a: QuestionCardModel.Answer, angle: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(a.text)
                .font(.system(size: 13, weight: .medium))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(6)
            if !a.note.isEmpty || !a.source.isEmpty {
                Text(a.note.isEmpty ? a.source : a.note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                CardButton(title: model.copied ? "Copied" : "Copy", symbol: model.copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(a.open?.absoluteString ?? a.text, forType: .string)
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { model.copied = true }
                }
                if let url = a.open {
                    CardButton(title: "Open", symbol: url.isFileURL ? "doc" : "arrow.up.right") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Text("Ask anyway: just send")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Kleiner Knopf mit Hover: hebt sich leicht und leuchtet.
private struct CardButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(Look.tint.opacity(hover ? 0.13 : 0.07)))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Glow.colors[0], Glow.colors[2]], startPoint: .leading, endPoint: .trailing),
                                            lineWidth: 1).opacity(hover ? 0.9 : 0))
            .scaleEffect(hover ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hover = h } }
    }
}
