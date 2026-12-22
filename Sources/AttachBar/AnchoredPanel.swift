import AppKit
import AttachBarCore

/// Hält ein Fenster mit SwiftUI-Inhalt an einer Markierung und im sichtbaren Bereich (ohne Dock und Menüleiste).
/// SwiftUI kennt die neue Größe erst nach dem nächsten Zeichnen und vergrößert das Fenster dann selbst, meist nach
/// unten über den Bildschirmrand. Darum wird nach jeder Größenänderung und einen Durchlauf später neu gesetzt.
@MainActor
final class AnchoredPanel {
    var anchor: CGRect = .zero
    private weak var panel: NSPanel?
    private var observer: Any?

    init(_ panel: NSPanel) {
        self.panel = panel
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeNow() }
        }
    }

    func place() {
        placeNow()
        DispatchQueue.main.async { [weak self] in self?.placeNow() }
    }

    private func placeNow() {
        guard let panel, let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }
            ?? NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        let target = screen.map { PanelPlacement.frame(size: size, anchor: anchor, visible: $0.visibleFrame) }
            ?? CGRect(origin: CGPoint(x: anchor.minX, y: anchor.minY - size.height), size: size)
        if panel.frame != target { panel.setFrame(target, display: true) }
    }
}
