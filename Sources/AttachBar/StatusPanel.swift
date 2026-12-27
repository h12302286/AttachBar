import AppKit
import AttachBarCore
import SwiftUI

/// Das Panel unter dem Menüleisten-Symbol. Kein NSPopover: Der brauchte eine aktive App und blieb unsichtbar, sobald
/// AttachBar ein Fenster hatte (Dock-Symbol) und beim Aktivieren die Menüleiste wechselte. Dieses Panel nimmt Tasten
/// und Klicks an, ohne der vorderen App den Fokus zu nehmen.
@MainActor
final class StatusPanel {
    private final class Panel: NSPanel {
        var onEscape: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func cancelOperation(_ sender: Any?) { onEscape() }
    }

    private struct Root<V: View>: View {
        let content: V
        let resized: () -> Void
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            content.fixedSize()
                .background(Backdrop()).clipShape(shape)
                .overlay(shape.strokeBorder(Look.tint.opacity(0.22), lineWidth: 1))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in resized() }
        }
    }

    private let panel: Panel
    private var host: NSView!
    private var watchers: [Any] = []
    private var activation: NSObjectProtocol?
    /// Symbol in Bildschirmkoordinaten; nil, wenn macOS es gerade nicht zeigt.
    private var icon: () -> NSRect? = { nil }
    private var anchor = NSRect.zero
    var onClose: () -> Void = {}

    init<V: View>(_ content: V, icon: @escaping () -> NSRect?) {
        self.icon = icon
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let h = ClickableHostingView(rootView: Root(content: content) { [weak self] in DispatchQueue.main.async { self?.layout() } })
        host = h
        panel.contentView = h
        panel.onEscape = { [weak self] in self?.close() }
    }

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }

    func open() {
        // Symbol gerade verdeckt oder auf einem anderen Bildschirm: dort öffnen, wo geklickt wurde
        let mouse = NSEvent.mouseLocation
        anchor = icon() ?? NSRect(x: mouse.x, y: (NSScreen.screens.first { $0.frame.contains(mouse) } ?? .main)?.visibleFrame.maxY ?? mouse.y, width: 1, height: 1)
        layout()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        guard watchers.isEmpty else { return }
        watchers = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.clickedOutside() }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                MainActor.assumeIsolated { if e.window?.canBecomeMain == true { self?.close() } }
                return e
            },
        ].compactMap { $0 }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let own = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication) == .current
            MainActor.assumeIsolated { if !own { self?.close() } }
        }
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        watchers.forEach(NSEvent.removeMonitor)
        watchers = []
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        onClose()
    }

    /// Ein Klick aufs Symbol selbst kommt gleich als Aktion an: nicht vorher schließen, sonst ginge es sofort wieder auf.
    private func clickedOutside() {
        if anchor.insetBy(dx: -4, dy: -6).contains(NSEvent.mouseLocation) { return }
        close()
    }

    private func layout() {
        let size = host.fittingSize
        guard size.width > 10, let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: 0, dy: -2).contains(NSPoint(x: anchor.midX, y: anchor.midY)) }) ?? .main else { return }
        let f = PillPlacement.below(anchor, size: size, visible: screen.visibleFrame)
        if panel.frame != f { panel.setFrame(f, display: true); panel.invalidateShadow() }
    }
}
