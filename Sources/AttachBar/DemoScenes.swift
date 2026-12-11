import AppKit
import SwiftUI
import AttachBarCore

// Weitere Szenen für die Produktvideos (siehe DemoVideo). Alle Namen, Adressen, Texte und Dateien sind erfunden.

private let ink = Color.white
private let dim = Color.white.opacity(0.5)
private let fieldLine = Color.white.opacity(0.07)

/// Kopfzeilen einer Mail (An, Betreff).
private struct MailHeader: View {
    let to: String
    let subject: String
    var body: some View {
        VStack(spacing: 0) {
            row("To:", to)
            row("Subject:", subject)
        }
    }
    private func row(_ k: String, _ v: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(k).font(.system(size: 14)).foregroundStyle(dim).frame(width: 64, alignment: .trailing)
                Text(v).font(.system(size: 14, weight: .medium)).foregroundStyle(ink)
                Spacer()
            }
            .padding(.horizontal, 18).frame(height: 40)
            Rectangle().fill(fieldLine).frame(height: 1)
        }
    }
}

// MARK: Vervollständigen (grauer Text, ⇥)

@MainActor
final class CompleteDemo: DemoBase {
    @Published var typed = ""
    @Published var ghost = ""
    @Published var freeSlot = false

    override init() {
        super.init()
        endLine = "Gray suggestions after the cursor, grounded in your calendar and contacts. Tab to accept."
    }

    private func accept() async {
        await press("⇥")
        withAnimation(.easeOut(duration: 0.15)) {
            typed += ghost
            ghost = ""
        }
    }

    override func play() async {
        await wait(0.5)
        say("Just type, in any app")
        await type("Hi Priya,\n\nthanks for the call yesterday! Happy to meet your partners. I'm free on Thursday at ") { typed += $0 }
        await wait(0.5)
        withAnimation(.easeIn(duration: 0.2)) { ghost = "3 pm or Friday morning, whichever suits them better." }
        withAnimation(.easeInOut(duration: 0.5)) { freeSlot = true }
        say("It checks your calendar, so the times are really free")
        zoom(to: 1.1, at: UnitPoint(x: 0.5, y: 0.3))
        await wait(2.8)
        await accept()
        await wait(0.6)
        say("… and knows the right address")
        await type(" I'll loop in Jordan as well, you can reach him at ") { typed += $0 }
        await wait(0.45)
        withAnimation(.easeIn(duration: 0.2)) { ghost = "jordan@brightlabs.example" }
        await wait(2.0)
        await accept()
        await wait(0.4)
        zoom(to: 1, duration: 0.8)
        say("Tab to accept. In Mail, Slack, Notion, everywhere.")
        await type("\n\nBest,\nAlex") { typed += $0 }
        await wait(2.2)
    }
}

struct CompleteScene: View {
    @ObservedObject var state: CompleteDemo

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            DemoWindow(title: "New Message") {
                VStack(alignment: .leading, spacing: 0) {
                    MailHeader(to: "Priya Nair <priya@northwind.example>", subject: "Partner meeting")
                    body(text: state.typed, ghost: state.ghost)
                        .padding(.horizontal, 22).padding(.vertical, 18)
                }
            }
            .frame(width: 780, height: 600)
            calendar.frame(width: 290)
        }
        .padding(.top, 110)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func body(text: String, ghost: String) -> some View {
        var t = Text(text).foregroundColor(ink)
        t = t + Text("|").foregroundColor(Color(red: 0.45, green: 0.6, blue: 1))
        if !ghost.isEmpty {
            t = t + Text(ghost).foregroundColor(.white.opacity(0.38))
            t = t + Text("  ⇥").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundColor(.white.opacity(0.3))
        }
        return t.font(.system(size: 17)).lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var calendar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "calendar").foregroundStyle(Color(red: 1, green: 0.45, blue: 0.4))
                Text("Your calendar").font(.system(size: 14, weight: .semibold)).foregroundStyle(ink)
            }
            day("Thursday", [("9:00", "Team sync", false), ("10:30", "Design review", false), ("12:30", "Lunch with Ben", false),
                             ("15:00", "Free until 18:00", true)])
            day("Friday", [("9:00", "Free until 12:00", true), ("13:00", "Board prep", false)])
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(red: 0.11, green: 0.11, blue: 0.13)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
    }

    private func day(_ name: String, _ items: [(String, String, Bool)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(dim)
            ForEach(items, id: \.1) { time, title, free in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(free ? Color.green : Color(red: 0.45, green: 0.55, blue: 0.95)).frame(width: 4, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(time).font(.system(size: 11)).foregroundStyle(dim)
                        Text(title).font(.system(size: 13, weight: free ? .semibold : .regular)).foregroundStyle(free ? Color.green : ink)
                    }
                    Spacer()
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(free && state.freeSlot ? Color.green.opacity(0.16) : Color.clear))
            }
        }
    }
}

// MARK: ⌥R Verbessern

@MainActor
final class ImproveDemo: DemoBase {
    static let original = "hey, i wanted to folow up on the proposal did you had a chance to look at it? happy to jump on a call this week if thats easier for you"
    @Published var text = ImproveDemo.original
    @Published var selected = false
    @Published var cardVisible = false
    @Published var glowStart: Date?
    let model = RewriteModel()

    override init() {
        super.init()
        endLine = "Select any text in any app. ⌥R improves it, ⌥T translates it."
    }

    override func play() async {
        let result = RewriteResult(language: "en",
            improved: "Hi, I wanted to follow up on the proposal. Did you have a chance to look at it? Happy to jump on a call this week if that's easier for you.",
            corrected: "Hey, I wanted to follow up on the proposal. Did you have a chance to look at it? Happy to jump on a call this week if that's easier for you.",
            variants: [.init(label: "Shorter", text: "Quick follow-up on the proposal: have you had a chance to look? Happy to talk this week."),
                       .init(label: "More formal", text: "I wanted to follow up on the proposal. Have you had an opportunity to review it? I would be glad to arrange a call this week.")],
            notes: ["\"folow\" → \"follow\"", "\"did you had\" → \"did you have\"", "Split the run-on sentence"])
        await wait(0.6)
        say("Select any text …")
        await wait(0.8)
        withAnimation(.easeOut(duration: 0.3)) { selected = true }
        await wait(0.9)
        say("… and press ⌥R")
        await press("⌥R")
        model.reset(text: text, editable: true)
        cardVisible = true
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { model.appeared = true }
        zoom(to: 1.3, at: UnitPoint(x: 0.12, y: 0.62))
        await wait(1.4)
        withAnimation(.easeOut(duration: 0.25)) { model.set(result) }
        say("Better wording, every change highlighted")
        await wait(3.0)
        say("Or just the typos fixed, shorter, more formal")
        await press("↓")
        withAnimation(.easeOut(duration: 0.15)) { model.selected = 1 }
        await wait(1.2)
        await press("↓")
        withAnimation(.easeOut(duration: 0.15)) { model.selected = 2 }
        await wait(1.4)
        await press("↑")
        withAnimation(.easeOut(duration: 0.15)) { model.selected = 1 }
        await wait(0.6)
        await press("↑")
        withAnimation(.easeOut(duration: 0.15)) { model.selected = 0 }
        await wait(0.9)
        say("↩ replaces it, right where you wrote it")
        await press("↩")
        let chosen = model.selectedText(result)
        withAnimation(.easeOut(duration: 0.18)) { model.appeared = false }
        await wait(0.2)
        cardVisible = false
        selected = false
        text = chosen
        glowStart = Date()
        zoom(to: 1, duration: 0.8)
        await wait(2.6)
    }
}

struct ImproveScene: View {
    @ObservedObject var state: ImproveDemo

    var body: some View {
        DemoWindow(title: "Re: Proposal") {
            VStack(alignment: .leading, spacing: 0) {
                MailHeader(to: "Sam Okafor <sam@brightlabs.example>", subject: "Re: Proposal")
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        Text(attributed).font(.system(size: 17)).lineSpacing(5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let g = state.glowStart {
                            TimelineView(.animation) { t in
                                GlowSweep(progress: min(1, t.date.timeIntervalSince(g) / 0.9), cornerRadius: 8)
                            }
                            .padding(-8)
                        }
                    }
                    if state.cardVisible {
                        RewriteView(model: state.model) { _ in }
                            .padding(.leading, -14)
                            .padding(.top, -4)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
        }
        .frame(width: 940, height: 640)
        .padding(.top, 110)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var attributed: AttributedString {
        var a = AttributedString(state.text)
        a.foregroundColor = .white
        if state.selected { a.backgroundColor = Color(red: 0.25, green: 0.4, blue: 0.85).opacity(0.75) }
        return a
    }
}

// MARK: ⌥T Übersetzen

@MainActor
final class TranslateDemo: DemoBase {
    static let word = "Verhältnismäßigkeit"
    @Published var selected = false
    @Published var cardVisible = false
    let model = TranslateModel()

    override init() {
        super.init()
        endLine = "Select any text in any app. ⌥T translates it, ⌥R improves it."
    }

    override func play() async {
        let result = TranslationResult(source: "de", target: "en", translation: "proportionality",
            alternatives: ["reasonableness", "appropriateness"],
            synonyms: ["balance", "fairness", "adequacy"],
            meaning: "whether a measure is suitable and goes no further than needed to reach its goal",
            example: "The court is now reviewing the proportionality of the measure.")
        await wait(0.6)
        say("Reading something in another language?")
        await wait(1.4)
        withAnimation(.easeOut(duration: 0.25)) { selected = true }
        await wait(0.6)
        say("Select a word and press ⌥T")
        await press("⌥T")
        model.reset(text: Self.word, editable: false)
        cardVisible = true
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { model.appeared = true }
        zoom(to: 1.35, at: UnitPoint(x: 0.42, y: 0.66))
        await wait(1.2)
        withAnimation(.easeOut(duration: 0.25)) { model.set(result) }
        say("The meaning in this context, not word for word")
        await wait(3.2)
        say("Alternatives, synonyms and an example")
        await wait(2.6)
        say("⇥ copies it, or replaces it in a text field")
        await press("⇥")
        withAnimation { model.copied = result.translation }
        await wait(1.6)
        withAnimation(.easeOut(duration: 0.2)) { model.appeared = false }
        await wait(0.2)
        cardVisible = false
        selected = false
        zoom(to: 1, duration: 0.8)
        await wait(1.2)
    }
}

struct TranslateScene: View {
    @ObservedObject var state: TranslateDemo

    var body: some View {
        DemoWindow(title: "") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left").foregroundStyle(dim)
                    Image(systemName: "chevron.right").foregroundStyle(dim.opacity(0.5))
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(dim)
                        Text("zeitung.example/politik/mietrecht").font(.system(size: 13)).foregroundStyle(dim)
                    }
                    .padding(.horizontal, 12).frame(height: 30)
                    .frame(maxWidth: 460)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                    Spacer()
                }
                .padding(.horizontal, 18).frame(height: 48)
                Rectangle().fill(fieldLine).frame(height: 1)
                VStack(alignment: .leading, spacing: 14) {
                    Text("POLITIK").font(.system(size: 12, weight: .bold)).foregroundStyle(Color(red: 1, green: 0.5, blue: 0.4))
                    Text("Mietrecht: Gericht prüft neue Regeln für Großstädte")
                        .font(.system(size: 30, weight: .bold, design: .serif)).foregroundStyle(ink)
                    Text("Die Stadt hatte die Mieten in mehreren Vierteln begrenzt. Vermieter klagten dagegen.")
                        .font(.system(size: 18, design: .serif)).foregroundStyle(ink.opacity(0.75))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(paragraph).font(.system(size: 18, design: .serif)).lineSpacing(6)
                        if state.cardVisible {
                            TranslateView(model: state.model) { _ in }
                                .padding(.leading, 150)
                                .padding(.top, -6)
                        }
                    }
                }
                .padding(.horizontal, 48).padding(.vertical, 28)
            }
        }
        .frame(width: 980, height: 640)
        .padding(.top, 110)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var paragraph: AttributedString {
        var a = AttributedString("Das Gericht prüft nun die \(TranslateDemo.word) der Maßnahme. Entscheidend sei, ob mildere Mittel zur Verfügung gestanden hätten.")
        a.foregroundColor = .white.opacity(0.88)
        if state.selected, let r = a.range(of: TranslateDemo.word) {
            a[r].backgroundColor = Color(red: 0.25, green: 0.4, blue: 0.85).opacity(0.8)
            a[r].foregroundColor = .white
        }
        return a
    }
}

// MARK: ⌥ Space Schnellauswahl

@MainActor
final class PickerDemo: DemoBase {
    let model = PickerModel()
    @Published var pickerVisible = false
    @Published var attached: [URL] = []
    private var recent: [Candidate] = []
    private var all: [Candidate] = []

    override init() {
        super.init()
        endLine = "⌥ Space finds the right file and drops it into any app or upload field."
        let files = Self.makeFiles()
        all = files
        recent = Array(files.suffix(6).reversed())
        model.title = "Recent"
        model.target = "Insert into: Mail"
        model.setItems(recent)
    }

    /// Erfundene Dateien im Schein-Benutzerordner (CFFIXED_USER_HOME), PDFs mit Titelseite für die Vorschau.
    private static func makeFiles() -> [Candidate] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let specs: [(String, String, Double)] = [
            ("Documents/Board/Board minutes September.docx", "", 60 * 24 * 20),
            ("Documents/Finance/Board numbers Q3.xlsx", "", 60 * 24 * 2),
            ("Documents/Board/Board deck v7.key", "", 60 * 26),
            ("Documents/Board/Q3 Board Update.pdf", "Q3 Board Update", 60 * 3),
            ("Downloads/Invoice 2026-118.pdf", "Invoice 2026-118", 60 * 5),
            ("Desktop/Team offsite.jpg", "", 60 * 7),
            ("Documents/Product roadmap 2027.pdf", "Product roadmap 2027", 60 * 9),
            ("Downloads/Customer interviews.md", "", 60 * 12),
            ("Documents/Contracts/NDA Brightlabs.pdf", "NDA Brightlabs", 60 * 30),
        ]
        var out: [Candidate] = []
        for (path, title, minutesAgo) in specs {
            let url = home.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                if url.pathExtension == "pdf" { makePDF(url, title: title) }
                else if url.pathExtension == "jpg" { makeJPEG(url) }
                else { FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0x20, count: 48_000)) }
            }
            let date = Date().addingTimeInterval(-minutesAgo * 60)
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            out.append(Candidate(url: url, modified: date, source: .spotlight))
        }
        return out
    }

    private static func makePDF(_ url: URL, title: String) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.24, blue: 0.55, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 640, width: 612, height: 152))
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        (title as NSString).draw(at: CGPoint(x: 48, y: 690), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.white])
        for i in 0..<12 {
            NSColor(white: 0.82, alpha: 1).setFill()
            NSRect(x: 48, y: 580 - CGFloat(i) * 34, width: CGFloat(380 + (i * 37) % 140), height: 12).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
    }

    private static func makeJPEG(_ url: URL) {
        let img = NSImage(size: NSSize(width: 800, height: 520), flipped: false) { r in
            NSGradient(colors: [NSColor(red: 0.95, green: 0.6, blue: 0.4, alpha: 1), NSColor(red: 0.35, green: 0.3, blue: 0.7, alpha: 1)])?
                .draw(in: r, angle: -60)
            NSColor(white: 0.1, alpha: 0.6).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 800, height: 150)).fill()
            return true
        }
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
            try? jpg.write(to: url)
        }
    }

    override func play() async {
        await wait(0.6)
        say("Need a file? Press ⌥ Space, in any app")
        await wait(1.2)
        await press("⌥ Space")
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { pickerVisible = true }
        zoom(to: 1.16, at: UnitPoint(x: 0.5, y: 0.42))
        await wait(1.6)
        say("Search by name or by what's inside")
        for ch in "board" {
            model.query += String(ch)
            let q = model.query.lowercased()
            model.setItems(all.filter { $0.name.lowercased().contains(q) }.sorted { $0.modified > $1.modified })
            await wait(0.16)
        }
        await wait(1.2)
        say("⇧↓ to pick several files at once")
        await press("⇧↓")
        model.extendMarks(1)
        await wait(0.9)
        await press("⇧↓")
        model.extendMarks(1)
        await wait(1.6)
        say("↩ attaches them all")
        await press("↩")
        let urls = model.marked.map(\.url)
        withAnimation(.easeOut(duration: 0.2)) { pickerVisible = false }
        zoom(to: 1, duration: 0.7)
        await wait(0.3)
        for u in urls {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { attached.append(u) }
            await wait(0.25)
        }
        say("Works in Mail, Slack, WhatsApp and web upload fields")
        await wait(2.6)
    }
}

struct PickerScene: View {
    @ObservedObject var state: PickerDemo

    var body: some View {
        ZStack(alignment: .top) {
            DemoWindow(title: "Deck + intro") {
                VStack(alignment: .leading, spacing: 0) {
                    MailHeader(to: "Sam Okafor <sam@brightlabs.example>", subject: "Deck + intro")
                    Text("Hey Sam,\n\nhere are the board update, the deck and the numbers, as promised:")
                        .font(.system(size: 17)).lineSpacing(5).foregroundStyle(ink)
                        .padding(.horizontal, 22).padding(.top, 18)
                    if !state.attached.isEmpty {
                        HStack(spacing: 12) {
                            ForEach(state.attached, id: \.self) { u in
                                HStack(spacing: 10) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 40, height: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(u.lastPathComponent).font(.system(size: 13, weight: .medium)).foregroundStyle(ink)
                                        Text(PickerFormat.size(u)).font(.system(size: 11)).foregroundStyle(dim)
                                    }
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 22).padding(.top, 18)
                    }
                }
            }
            .frame(width: 940, height: 600)
            .padding(.top, 110)

            if state.pickerVisible {
                PickerView(model: state.model)
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
                    .padding(.top, 150)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: ⌥⌘M Nachrichten-Zentrale (Demo-Daten aus DemoData, nichts wird gesendet)

@MainActor
final class InboxDemo: DemoBase {
    let assistant = AssistantController()
    lazy var controller = InboxController(assistant: assistant)

    override init() {
        super.init()
        endLine = "Every chat and mail that waits for you, with replies in the tone you use with each person."
        // Nur mit erfundenen Gesprächen: ohne --demo zeigt diese Szene nichts
        if DemoData.isOn { controller.start() }
    }

    override func play() async {
        guard DemoData.isOn else { say("Start with --demo"); return }
        await wait(0.6)
        say("⌥⌘M: every chat and mail waiting for your reply")
        if let priya = controller.conversations.first(where: { $0.chatID == "demo|mail|priya" }) { controller.select(priya.id) }
        await wait(2.6)
        say("Three replies, in the tone you use with Priya")
        zoom(to: 1.15, at: UnitPoint(x: 0.7, y: 1.0))
        await wait(2.6)
        await press("⌘2")
        controller.use(1)
        await wait(1.8)
        say("Edit it or send it with ⌘↩, with five seconds to undo")
        await wait(1.0)
        await press("⌘↩")
        controller.send()
        await wait(2.6)
        zoom(to: 1, duration: 0.7)
        say("Each person gets their own tone. With Lena: German and casual")
        if let lena = controller.conversations.first(where: { $0.chatID == "demo|wa|lena" }) { controller.select(lena.id) }
        await wait(3.4)
    }
}

struct InboxScene: View {
    @ObservedObject var state: InboxDemo

    var body: some View {
        InboxView(model: state.controller)
            .frame(width: 1120, height: 660)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topLeading) {
                HStack(spacing: 8) {
                    ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                             Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { c in
                        Circle().fill(c).frame(width: 12, height: 12)
                    }
                }
                .padding(.leading, 18).padding(.top, 18)
            }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 30, y: 14)
            .padding(.top, 108)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}
