import AppKit
import SwiftUI

/// Meldet, ob das Fenster gerade zu sehen ist (nicht geschlossen, minimiert oder ganz verdeckt). Animationen halten
/// damit an, statt unsichtbar weiterzurechnen.
struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onChange = { now in if visible != now { visible = now } }
        return v
    }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            // Nicht mitten im Aufbau der Ansicht ändern
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private func report() {
            guard let window else { return }
            onChange(window.occlusionState.contains(.visible))
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}
