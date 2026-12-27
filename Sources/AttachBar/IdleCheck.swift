#if DIAGNOSTICS
import AppKit
import AttachBarCore
import SwiftUI

/// Diagnose: AttachBar --idle-check zeigt jede Karte kurz (erfundene Texte), blendet sie aus und misst dann, wie viel
/// Rechenzeit die versteckten Karten noch kosten. Danach dasselbe für ein Fenster mit `WindowVisibility`.
/// Startet die übrige App nicht, damit nur die Animationen gemessen werden.
@MainActor
enum IdleCheck {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            await measure()
            exit(0)
        }
        app.run()
        exit(0)
    }

    private static func cpu() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    private static func load(_ label: String, seconds: Double) async {
        let a = cpu(), t = Date()
        try? await Task.sleep(for: .seconds(seconds))
        print(String(format: "%@: %.1f %% CPU", label, (cpu() - a) / Date().timeIntervalSince(t) * 100))
    }

    private static func measure() async {
        let s = NSScreen.main?.frame ?? .zero
        let rect = CGRect(x: s.midX - 200, y: s.midY, width: 400, height: 30)
        let assistant = AssistantController()
        let translator = Translator(assistant: assistant), rewriter = Rewriter(assistant: assistant)
        let options = ReplyOptionsController(), question = QuestionCardController(), glow = GlowOverlay()
        await load("before any card", seconds: 3)

        translator.preview(text: "burden", context: "", rect: rect, canned: TranslationResult(source: "en", target: "de", translation: "Last"))
        rewriter.preview(text: "hello", rect: rect, canned: RewriteResult(language: "en", improved: "Hello", corrected: "Hello"))
        options.show([.init(label: "Yes", text: "yes"), .init(label: "No", text: "no")], name: "Demo", field: rect, caret: nil)
        question.showSearching(question: "When?", steps: [], pid: 0, field: rect, caret: nil)
        glow.flash(around: rect)
        await load("cards visible", seconds: 3)

        translator.hide(); rewriter.hide(); options.hide(); question.hide()
        try? await Task.sleep(for: .seconds(1.5))
        await load("cards hidden", seconds: 10)

        // Wieder zeigen: die Animation muss weiterlaufen
        question.showSearching(question: "When?", steps: [], pid: 0, field: rect, caret: nil)
        await load("question card shown again", seconds: 3)
        question.hide()

        let w = NSWindow(contentRect: CGRect(x: s.midX, y: s.midY, width: 160, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: Spinner())
        w.level = .floating
        func ticks(_ label: String) async {
            try? await Task.sleep(for: .seconds(1))
            Spinner.count = 0
            try? await Task.sleep(for: .seconds(2))
            print("\(label): \(Spinner.count) frames in 2 s")
        }
        w.orderFrontRegardless()
        await ticks("window visible")
        w.orderOut(nil)
        await ticks("window closed")
        w.orderFrontRegardless()
        await ticks("window visible again")
        w.orderOut(nil)
    }

    private struct Spinner: View {
        @MainActor static var count = 0
        @State private var visible = true
        var body: some View {
            TimelineView(.animation(paused: !visible)) { t in frame(t.date) }
                .background(WindowVisibility(visible: $visible))
        }
        private func frame(_ d: Date) -> some View {
            Self.count += 1
            return Text("\(d.timeIntervalSinceReferenceDate)")
        }
    }
}
#endif
