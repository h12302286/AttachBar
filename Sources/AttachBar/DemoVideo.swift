import AppKit
import SwiftUI
import AttachBarCore

/// Produktvideos: AttachBar --demo-video [reply|complete|improve|translate|picker|inbox] zeigt eine Szene mit erfundenen
/// Daten und den echten Bauteilen der App, hinter allen Fenstern und ohne Fokus. SIGUSR1 startet den Ablauf;
/// aufgenommen wird nur dieses Fenster (ScreenCaptureKit). Die Szene ist undurchsichtig, die Unschärfe bleibt im Fenster,
/// und direkt dahinter liegt ein zweites undurchsichtiges Fenster: So kommt nichts vom echten Bildschirm ins Bild.
/// Am besten mit CFFIXED_USER_HOME auf einen leeren Ordner starten, dann sieht der Prozess keine echten Daten.
enum DemoVideo {
    static let size = CGSize(width: 1280, height: 800)
    @MainActor private static var keep: [AnyObject] = []

    static func run() -> Never {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let args = CommandLine.arguments
            let i = args.firstIndex(of: "--demo-video") ?? 0
            let scene = i + 1 < args.count && !args[i + 1].hasPrefix("--") ? args[i + 1] : "reply"

            let state: DemoBase
            let root: AnyView
            switch scene {
            case "complete": let s = CompleteDemo(); state = s; root = AnyView(DemoFrame(base: s) { CompleteScene(state: s) })
            case "improve": let s = ImproveDemo(); state = s; root = AnyView(DemoFrame(base: s) { ImproveScene(state: s) })
            case "translate": let s = TranslateDemo(); state = s; root = AnyView(DemoFrame(base: s) { TranslateScene(state: s) })
            case "picker": let s = PickerDemo(); state = s; root = AnyView(DemoFrame(base: s) { PickerScene(state: s) })
            case "inbox": let s = InboxDemo(); state = s; root = AnyView(DemoFrame(base: s) { InboxScene(state: s) })
            default: let s = DemoState(); state = s; root = AnyView(DemoFrame(base: s) { ReplyScene(state: s) })
            }

            let vf = NSScreen.main?.visibleFrame ?? CGRect(origin: .zero, size: size)
            let frame = NSRect(x: vf.minX + 8, y: vf.minY + 8, width: size.width, height: size.height)
            func makeWindow() -> NSWindow {
                let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.isOpaque = true
                w.backgroundColor = .black
                w.hasShadow = false
                w.isReleasedWhenClosed = false
                w.collectionBehavior = [.canJoinAllSpaces, .stationary]
                w.appearance = NSAppearance(named: .darkAqua)
                return w
            }
            // Undurchsichtiger Hintergrund direkt hinter der Szene: Glas-Effekte sehen nur ihn
            let shield = makeWindow()
            shield.contentView = NSHostingView(rootView: DemoBackdrop())
            shield.orderBack(nil)
            let w = makeWindow()
            w.contentView = NSHostingView(rootView: root
                .environment(\.blurWithinWindow, true)
                .environment(\.colorScheme, .dark))
            w.order(.above, relativeTo: shield.windowNumber)
            print("WINDOW \(w.windowNumber)")

            signal(SIGUSR1, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
            src.setEventHandler {
                Task { @MainActor in
                    await state.play()
                    withAnimation(.easeInOut(duration: 0.6)) { state.showEnd = true }
                    try? await Task.sleep(for: .seconds(10))
                    exit(0)
                }
            }
            src.resume()
            keep = [w, shield, state, src as AnyObject]
            app.run()
        }
        exit(0)
    }
}

/// Gemeinsamer Ablauf aller Szenen: Untertitel, eingeblendete Tasten, Zoom, Schlusskarte.
@MainActor
class DemoBase: ObservableObject {
    @Published var caption = ""
    @Published var key: String?
    @Published var showEnd = false
    @Published var zoom: CGFloat = 1
    @Published var zoomAnchor = UnitPoint.center
    var endLine = "Replies in your tone. Completions, rewrite and translate in every Mac app."

    func wait(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

    func say(_ text: String) {
        withAnimation(.easeInOut(duration: 0.35)) { caption = text }
    }

    func press(_ k: String) async {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { key = k }
        await wait(0.45)
        withAnimation(.easeOut(duration: 0.25)) { key = nil }
    }

    func zoom(to z: CGFloat, at anchor: UnitPoint? = nil, duration: Double = 0.9) {
        if let anchor { zoomAnchor = anchor }
        withAnimation(.easeInOut(duration: duration)) { zoom = z }
    }

    /// Tippt Zeichen für Zeichen (über `apply`, z. B. `{ typed += $0 }`).
    func type(_ text: String, speed: Double = 0.028, _ apply: (String) -> Void) async {
        for ch in text {
            apply(String(ch))
            await wait(ch == " " ? speed * 0.6 : ch == "\n" ? speed * 6 : speed)
        }
    }

    func play() async {}
}

struct DemoBackdrop: View {
    static let gradient = LinearGradient(
        colors: [Color(red: 0.13, green: 0.12, blue: 0.27), Color(red: 0.10, green: 0.14, blue: 0.30),
                 Color(red: 0.24, green: 0.12, blue: 0.26)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    var body: some View { Self.gradient.frame(width: DemoVideo.size.width, height: DemoVideo.size.height) }
}

/// Bühne: Hintergrund, Inhalt (mit Zoom), Untertitel, Taste oben rechts, Schlusskarte.
struct DemoFrame<Content: View>: View {
    @ObservedObject var base: DemoBase
    let content: Content

    init(base: DemoBase, @ViewBuilder content: () -> Content) {
        self.base = base
        self.content = content()
    }

    var body: some View {
        ZStack {
            DemoBackdrop.gradient
            content
                .frame(width: DemoVideo.size.width, height: DemoVideo.size.height)
                .scaleEffect(base.zoom, anchor: base.zoomAnchor)

            if !base.caption.isEmpty, !base.showEnd {
                Text(base.caption)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22).padding(.vertical, 11)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                    .id(base.caption)
                    .transition(.opacity.combined(with: .offset(y: 6)))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 30)
            }

            if let k = base.key {
                Text(k)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 64, minHeight: 56)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.22)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, 48)
                    .padding(.top, 26)
            }

            if base.showEnd {
                DemoEndCard(line: base.endLine)
                    .transition(.opacity)
            }
        }
        .frame(width: DemoVideo.size.width, height: DemoVideo.size.height)
        .clipped()
    }
}

/// Wie ein Mac-Fenster: Ampel, Titel, dunkler Inhalt.
struct DemoWindow<Content: View>: View {
    var title = ""
    let content: Content

    init(title: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 8) {
                    ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                             Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { c in
                        Circle().fill(c).frame(width: 12, height: 12)
                    }
                    Spacer()
                }
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 16).frame(height: 44)
            .background(Color(red: 0.14, green: 0.14, blue: 0.16))
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(red: 0.11, green: 0.11, blue: 0.13))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 14)
    }
}

struct DemoMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let own: Bool
    let time: String
}

// MARK: Antworten im Chat

@MainActor
final class DemoState: DemoBase {
    @Published var messages: [DemoMessage] = [
        .init(text: "good luck today!! you've got this 💪", own: true, time: "09:12"),
        .init(text: "thank youuu, so nervous", own: false, time: "09:15"),
        .init(text: "exam's done. no idea how it went 🫠", own: false, time: "12:31"),
        .init(text: "I'm sure it went fine. let me know when you hear", own: true, time: "12:40"),
        .init(text: "ok I have news", own: false, time: "18:02"),
        .init(text: "??? tell me right now", own: true, time: "18:02"),
    ]
    @Published var input = ""
    @Published var glowStart: Date?
    @Published var cardVisible = false
    @Published var typing = false
    let card = ReplyOptionsModel()

    private func add(_ m: DemoMessage) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { messages.append(m) }
    }

    override func play() async {
        let replies: [InboxPrompt.Suggestion] = [
            .init(label: "Celebrate", text: "Lena!! you passed stats 🎉 so proud of you, drinks tonight are on me"),
            .init(label: "Ask how", text: "omg congrats! how was the second question, as bad as everyone said?"),
            .init(label: "Plan", text: "we're celebrating tonight, 8pm at the usual place?"),
        ]
        await wait(0.6)
        say("A new message comes in …")
        withAnimation { typing = true }
        await wait(1.2)
        withAnimation { typing = false }
        add(.init(text: "I PASSED STATS 😭🎉", own: false, time: "18:04"))
        await wait(1.0)

        // Karte: erst laden, dann drei Antworten
        say("AttachBar writes three replies, the way you write with Lena")
        card.name = "Lena"
        card.width = 430
        card.items = []
        card.loading = true
        card.selected = 0
        card.appeared = false
        cardVisible = true
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { card.appeared = true }
        zoom(to: 1.55, at: UnitPoint(x: 0.80, y: 0.86))
        await wait(1.3)
        withAnimation(.easeOut(duration: 0.25)) {
            card.items = replies
            card.loading = false
        }
        await wait(2.0)

        say("↑↓ to choose, ↩ to insert")
        await wait(0.6)
        await press("↓")
        withAnimation(.easeOut(duration: 0.15)) { card.selected = 1 }
        await wait(0.8)
        await press("↓")
        withAnimation(.easeOut(duration: 0.15)) { card.selected = 2 }
        await wait(1.2)
        await press("↩")
        withAnimation(.easeOut(duration: 0.18)) { card.appeared = false }
        await wait(0.18)
        cardVisible = false
        input = replies[2].text
        glowStart = Date()
        await wait(1.3)

        zoom(to: 1, duration: 0.8)
        say("Sent. In your words, with one keystroke.")
        await press("↩")
        let sent = input
        input = ""
        add(.init(text: sent, own: true, time: "18:04"))
        await wait(1.4)
        withAnimation { typing = true }
        await wait(1.0)
        withAnimation { typing = false }
        add(.init(text: "YESSS see you there 🥂", own: false, time: "18:05"))
        await wait(1.8)
    }
}

struct ReplyScene: View {
    @ObservedObject var state: DemoState
    var body: some View {
        DemoChatWindow(state: state)
            .frame(width: 1040, height: 640)
            .padding(.top, 104)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct DemoChatWindow: View {
    @ObservedObject var state: DemoState
    private let inputHeight: CGFloat = 44

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 270)
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
            conversation
        }
        .background(Color(red: 0.11, green: 0.11, blue: 0.13))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 14)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                         Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { c in
                    Circle().fill(c).frame(width: 12, height: 12)
                }
            }
            .padding(.leading, 16).padding(.top, 16).padding(.bottom, 18)
            Text("Chats").font(.system(size: 20, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 16).padding(.bottom, 10)
            chatRow("Lena", state.messages.last?.text ?? "", "18:04", selected: true)
            chatRow("Climbing crew", "Tom: who's in for Saturday?", "17:40")
            chatRow("Jonas", "sent the slides, have a look", "16:12")
            chatRow("Mom", "call me when you're home", "14:55")
            chatRow("Studio team", "Mia: new version is up", "Yesterday")
            Spacer()
        }
        .background(Color(red: 0.09, green: 0.09, blue: 0.11))
    }

    private func chatRow(_ name: String, _ last: String, _ time: String, selected: Bool = false) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(LinearGradient(colors: avatar(name), startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 40, height: 40)
                .overlay(Text(String(name.prefix(1))).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    Spacer()
                    Text(time).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                Text(last).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.white.opacity(0.09) : .clear))
        .padding(.horizontal, 6)
    }

    private func avatar(_ name: String) -> [Color] {
        switch name {
        case "Lena": return [Color(red: 0.95, green: 0.55, blue: 0.45), Color(red: 0.85, green: 0.35, blue: 0.55)]
        case "Climbing crew": return [Color(red: 0.3, green: 0.7, blue: 0.6), Color(red: 0.2, green: 0.5, blue: 0.7)]
        case "Jonas": return [Color(red: 0.45, green: 0.55, blue: 0.95), Color(red: 0.35, green: 0.35, blue: 0.8)]
        case "Mom": return [Color(red: 0.95, green: 0.75, blue: 0.35), Color(red: 0.9, green: 0.5, blue: 0.3)]
        default: return [Color(red: 0.6, green: 0.6, blue: 0.65), Color(red: 0.4, green: 0.4, blue: 0.45)]
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(LinearGradient(colors: avatar("Lena"), startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 34, height: 34)
                    .overlay(Text("L").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Lena").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text(state.typing ? "typing …" : "online").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
            }
            .padding(.horizontal, 20).frame(height: 62)
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)

            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 10) {
                    Spacer(minLength: 0)
                    ForEach(state.messages) { m in bubble(m).transition(.move(edge: .bottom).combined(with: .opacity)) }
                    if state.typing {
                        HStack {
                            Text("• • •").font(.system(size: 16, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.09)))
                            Spacer()
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if state.cardVisible {
                    ReplyOptionsView(model: state.card)
                        .padding(.trailing, 20 - 14)
                        .padding(.bottom, 6 - 14)
                }
            }

            inputBar
        }
    }

    private func bubble(_ m: DemoMessage) -> some View {
        HStack {
            if m.own { Spacer(minLength: 160) }
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(m.text).font(.system(size: 15)).foregroundStyle(.white)
                Text(m.time).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(m.own ? Color(red: 0.33, green: 0.36, blue: 0.85) : Color.white.opacity(0.09)))
            if !m.own { Spacer(minLength: 160) }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.55))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.08))
                Text(state.input.isEmpty ? "Message" : state.input)
                    .font(.system(size: 15))
                    .foregroundStyle(state.input.isEmpty ? .white.opacity(0.35) : .white)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                if let g = state.glowStart {
                    TimelineView(.animation) { t in
                        GlowSweep(progress: min(1, t.date.timeIntervalSince(g) / 0.9), cornerRadius: 20)
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(height: inputHeight)
            Image(systemName: "paperplane.fill").font(.system(size: 16)).foregroundStyle(.white.opacity(state.input.isEmpty ? 0.3 : 0.85))
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11))
    }
}

struct DemoEndCard: View {
    var line = "Replies in your tone. Completions, rewrite and translate in every Mac app."
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.16), Color(red: 0.06, green: 0.08, blue: 0.18),
                                    Color(red: 0.14, green: 0.07, blue: 0.15)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(0.97)
            VStack(spacing: 16) {
                Image(systemName: "sparkles")
                    .font(.system(size: 58, weight: .medium))
                    .foregroundStyle(LinearGradient(colors: Array(Glow.colors.prefix(4)), startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("AttachBar").font(.system(size: 56, weight: .bold)).foregroundStyle(.white)
                Text(line)
                    .font(.system(size: 22)).foregroundStyle(.white.opacity(0.8))
                Text("Free and open source  ·  github.com/h12302286/AttachBar")
                    .font(.system(size: 19, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                    .padding(.top, 6)
            }
        }
    }
}
