#if DIAGNOSTICS
import AppKit
import AttachBarCore
import AVFoundation
import SwiftUI

/// Diagnose für Diktat und Mitschrift, nur mit erfundenen Texten und Tondateien:
/// `--voice-files a.aiff …`  Datei in Echtzeit wie vom Mikrofon einspeisen, dann glätten
/// `--voice-eval dictation.json`  Glätten nach Mitschrift messen
/// `--voice-meeting me.aiff others.aiff`  ganzes Gespräch: Mitschrift, Hinweise, Zusammenfassung
/// `--voice-preview [offer]`, `--voice-pill`  Karten zeigen
/// Mit `--apple` Apple Intelligence, mit `--raw` ohne Modell.
@MainActor
enum VoiceBench {
    static func run() -> Never {
        let args = CommandLine.arguments
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let assistant = AssistantController()
            let llm: AssistantLLM? = args.contains("--raw") ? nil : args.contains("--apple") ? AppleIntelligence.make() : assistant.makeLLM()
            print("model: \(llm?.name ?? "none")")
            func after(_ f: String) -> [String] { args.firstIndex(of: f).map { Array(args[($0 + 1)...].prefix { !$0.hasPrefix("--") }) } ?? [] }
            if args.contains("--voice-files"), #available(macOS 26.0, *) { for f in after("--voice-files") { await file(f, llm) } }
            if args.contains("--voice-eval"), let f = after("--voice-eval").first { await eval(f, llm) }
            if args.contains("--voice-meeting"), #available(macOS 26.0, *) {
                let f = after("--voice-meeting")
                await meeting(f[0], f[1], args.contains("--apple") ? llm : assistant.makeSmartLLM() ?? llm)
            }
            if args.contains("--voice-preview") { preview(assistant, offer: after("--voice-preview").first == "offer"); await picture(after("--png").first); return }
            if args.contains("--voice-pill") { pill(assistant); await picture(after("--png").first); return }
            if let i = args.firstIndex(of: "--voice-look"), i + 1 < args.count { await look(assistant, args[i + 1]); exit(0) }
            if args.contains("--voice-switch") { await switchTest(assistant); exit(0) }
            if args.contains("--voice-tabs") { await tabsTest(assistant); exit(0) }
            if args.contains("--voice-drag") { await dragTest(assistant); exit(0) }
            if args.contains("--voice-window") { window(assistant, after("--voice-window").first ?? "notes"); await picture(after("--png").first); return }
            if args.contains("--voice-notes") { notes(assistant); await picture(after("--png").first); return }
            if args.contains("--voice-settings") {
                show(Form { VoiceSettingsView(settings: AppSettings.shared) }.formStyle(.grouped), CGSize(width: 600, height: 1250)); await picture(after("--png").first); return
            }
            exit(0)
        }
        app.run()
        exit(0)
    }

    @available(macOS 26.0, *)
    private static func play(_ path: String, into s: SpeechSession, speed: Double) async {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { print("can't read \(path)"); return }
        let step = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        var t = 0.0
        while file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: step) {
            guard (try? file.read(into: b, frameCount: step)) != nil else { return }
            s.feed(b, at: t)
            t += 0.1
            try? await Task.sleep(for: .seconds(0.1 / speed))
        }
    }

    @available(macOS 26.0, *)
    private static func file(_ path: String, _ llm: AssistantLLM?) async {
        let words = Dictation.Words("Cap Table\nNordlicht Robotics\nInvestment Committee")
        let t0 = Date()
        let s = SpeechSession(languages: ["de", "en"], both: true, words: SpeechVocabulary.hints(own: words.names)) { _ in }
        let starting = Task { try await s.start(); return Int(Date().timeIntervalSince(t0) * 1000) }
        await play(path, into: s, speed: 1)
        let released = Date()
        do { print("\(URL(fileURLWithPath: path).lastPathComponent): models ready after \(try await starting.value) ms") } catch { print("ERROR \(error)"); return }
        let updates = await s.finish()
        if CommandLine.arguments.contains("--words") {
            for k in ["de|true", "de|false"] {
                let w = updates.filter { "\($0.piece.language)|\($0.main)" == k }.flatMap(\.words)
                print("  \(k): " + w.map { "\($0.text.trimmingCharacters(in: .whitespaces))·\(Int($0.confidence * 100))" }.joined(separator: " "))
            }
        }
        let heard = SpeechSession.heard(updates)
        let t1 = Date()
        if let e = s.error { print("  ERROR \(e)") }
        guard let (language, texts, unsure) = Dictation.pick(heard, hints: SpeechVocabulary.hints(own: words.names)) else { print("  nothing heard"); return }
        let out = await DictationController.polish(texts, unsure: unsure, language: language, words: words, names: [], app: "Mail", before: "", llm: llm)
        print("  language \(language) · recognized \(Int(t1.timeIntervalSince(released) * 1000)) ms after release · cleaned \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
        for t in texts { print("  heard: \(t.replacingOccurrences(of: "\n", with: " ⏎ "))") }
        if !unsure.isEmpty { print("  unsure: \(unsure.joined(separator: ", "))") }
        print("  text:  \(out)")
    }

    private struct Case: Decodable {
        let name: String, texts: [String]
        var language: String?, app: String?, before: String?, words: String?
        var must: [String]?, mustNot: [String]?
    }

    private static func eval(_ path: String, _ llm: AssistantLLM?) async {
        guard let d = FileManager.default.contents(atPath: path), let cases = try? JSONDecoder().decode([Case].self, from: d) else { print("can't read \(path)"); return }
        var ok = 0, ms: [Int] = []
        for c in cases {
            let t = Date()
            var out = await DictationController.polish(c.texts, language: c.language ?? "de", words: Dictation.Words(c.words ?? ""), names: [], app: c.app ?? "Mail",
                                                       before: c.before ?? "", llm: llm)
            out = Dictation.joined(out, before: c.before ?? "")
            ms.append(Int(Date().timeIntervalSince(t) * 1000))
            let missing = (c.must ?? []).filter { !out.contains($0) }, bad = (c.mustNot ?? []).filter { out.localizedCaseInsensitiveContains($0) }
            let good = missing.isEmpty && bad.isEmpty
            if good { ok += 1 }
            print("\(good ? "ok  " : "FAIL") \(c.name): \(out.replacingOccurrences(of: "\n", with: " ⏎ "))" + (good ? "" : "   missing \(missing) forbidden \(bad)"))
        }
        print("\(ok)/\(cases.count), median \(ms.sorted()[ms.count / 2]) ms")
    }

    static let info: MeetingInfo = {
        var m = MeetingInfo(id: "demo", title: "Nordlicht Robotics x Demo Capital", start: Date().addingTimeInterval(-14 * 60), end: Date().addingTimeInterval(16 * 60),
                            attendees: [.init(name: "Lena Brandt", email: "lena@nordlicht.example")])
        m.organizedByMe = true
        return m
    }()
    static let brief = MeetingBrief(summary: "Zweites Gespräch zur Finanzierungsrunde.", status: [], open: [
        .init(text: "Cap Table fehlt noch, Lena wollte sie bis Freitag schicken", source: "Mail Unterlagen (von Lena Brandt)"),
    ], topics: [.init(text: "Pilotkunde: läuft der Test im Lager noch?", source: "Notes Nordlicht Robotics"),
                .init(text: "Wie lange reicht das Geld", source: "Mail Pitch Deck (von Lena Brandt)")],
       questions: ["Wer führt die Runde an?", "Was kostet ein Roboter in der Herstellung?"])
    static let found = [AssistantSnippet(id: "c1", kind: .mail, title: "Mail Angebot (von ich)", text: "Unser Vorschlag: 400.000 Euro als Wandeldarlehen, Cap 5 Millionen.", date: Date())]

    @available(macOS 26.0, *)
    private static func meeting(_ me: String, _ others: String, _ llm: AssistantLLM?) async {
        let a = SpeechSession(languages: ["de", "en"], both: false) { _ in }, b = SpeechSession(languages: ["de", "en"], both: false) { _ in }
        var before = rusage(), after = rusage()
        do { async let x: Void = a.start(), y: Void = b.start(); _ = try await (x, y) } catch { print("ERROR \(error)"); return }
        getrusage(RUSAGE_SELF, &before)
        let t = Date()
        async let p: Void = play(me, into: a, speed: 2), q: Void = play(others, into: b, speed: 2)
        _ = await (p, q)
        async let r1 = a.finish(), r2 = b.finish()
        let (x, y) = await (r1, r2)
        getrusage(RUSAGE_SELF, &after)
        for e in [a.error, b.error].compactMap({ $0 }) { print("ERROR \(e)") }
        let cpu = Double(after.ru_utime.tv_sec - before.ru_utime.tv_sec) + Double(after.ru_utime.tv_usec - before.ru_utime.tv_usec) / 1e6
        print(String(format: "listening: %.1f s at double speed, %.0f %% CPU", Date().timeIntervalSince(t), cpu / Date().timeIntervalSince(t) * 100))
        let lines = Transcript.merge(me: x.map(\.piece), others: y.map(\.piece))
        print(Transcript.text(lines))
        guard !lines.isEmpty, let llm else { return }
        let notes = "- Vesting der Gründer klären\nLena klingt sicher bei den Zahlen"
        let points = TalkingPoint.list(brief: brief, notes: notes)
        for cut in [lines.count / 2, lines.count] where cut > 0 && !llm.isSmall {
            let t = Date()
            let user = LiveHintPrompt.user(title: info.title, me: "Kim", points: points, notes: notes, snippets: found, given: [], transcript: Transcript.text(Array(lines.prefix(cut))), minutesLeft: 10)
            let raw = (try? await llm.complete(system: LiveHintPrompt.system, user: user, schema: LiveHintPrompt.schema, maxTokens: 500)) ?? ""
            let r = LiveHintPrompt.parse(raw, points: points, snippets: found, hasNotes: true, given: [])
            print("\nHINTS after \(cut) lines (\(Int(Date().timeIntervalSince(t) * 1000)) ms)")
            print("  covered: " + points.filter { r?.covered.contains($0.id) == true }.map(\.text).joined(separator: " | "))
            for h in r?.hints ?? [] { print("  \(h.kind.rawValue): \(h.text) [\(h.source)]") }
        }
        let t2 = Date()
        let rec = MeetingRecord(title: info.title, start: Date(), end: Date(), people: ["Lena Brandt"], notes: notes)
        do {
            let s = try await MeetingRecorder.summary(rec, lines: lines, prep: points.map(\.text), llm: llm)
            print("\nSUMMARY (\(Int(Date().timeIntervalSince(t2) * 1000)) ms)\n" + (s?.plainText(title: s?.title ?? "", date: "") ?? "unreadable"))
        } catch { print("ERROR \(error)") }
    }

    private static var keep: [AnyObject] = []
    private static func preview(_ assistant: AssistantController, offer: Bool) {
        let r = MeetingRecorder(assistant: assistant)
        var points = TalkingPoint.list(brief: brief, notes: "- Vesting der Gründer klären")
        points[2].covered = true
        r.preview(info, lines: [TranscriptLine(speaker: .others, start: 820, end: 830, text: "Das Vesting haben wir noch nicht final, da wollte ich euch fragen, was üblich ist.")],
                  points: offer ? [] : points,
                  hints: offer ? [] : [LiveHint(kind: .answer, text: "Euer Vorschlag war 400.000 € Wandeldarlehen mit Cap 5 Mio.", source: "Mail Angebot (von ich)")],
                  notes: offer ? "" : "- Vesting der Gründer klären", state: offer ? .offer : .running)
        keep.append(r)
    }

    /// Bild des Fensters aus dem eigenen Programm heraus (die Karte ist für Bildschirmaufnahmen unsichtbar).
    private static func picture(_ path: String?) async {
        guard let path else { return }
        try? await Task.sleep(for: .seconds(1.5))
        guard let v = NSApp.windows.filter(\.isVisible).max(by: { $0.frame.height < $1.frame.height })?.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { print("no window"); exit(1) }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        if !CommandLine.arguments.contains("--stay") { exit(0) }
    }

    private static func show<V: View>(_ view: V, _ size: CGSize) {
        let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: 200, y: 100), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view)
        w.orderBack(nil)
        keep.append(w)
    }

    private static func notes(_ assistant: AssistantController) {
        let s = MeetingSummary(title: "Finanzierungsrunde", overview: "Der Pilot läuft mit zwölf Robotern, der Kunde will im Februar verlängern. Demo Capital beteiligt sich auch ohne Lead, das Geld reicht noch bis September.",
                               topics: [.init(title: "Pilotkunde", points: ["Zwölf Roboter im Einsatz", "Verlängerung im Februar geplant"])],
                               decisions: ["Beteiligung auch ohne Lead"],
                               tasks: [.init(who: "Ich", what: "Vertragsentwurf schicken", due: "bis Freitag", mine: true), .init(who: "Lena", what: "Cap Table schicken", due: "heute Abend")],
                               open: ["Wer führt die Runde an? Entscheidung bis Mitte Januar"])
        let r = MeetingRecord(title: info.title, start: Date().addingTimeInterval(-3000), end: Date(), people: ["Lena Brandt"], notes: "- Vesting der Gründer klären", summary: s)
        show(MeetingRecordView(record: r, recorder: MeetingRecorder(assistant: assistant), addReminder: { _ in nil }, onDelete: {}).background(Color(nsColor: .windowBackgroundColor)), CGSize(width: 680, height: 1050))
    }

    /// Ganzes Meetings-Fenster mit erfundenen Notizen: `notes`, `record`, `live`.
    private static func window(_ assistant: AssistantController, _ what: String) {
        let prep = MeetingPrepController(assistant: assistant), rec = MeetingRecorder(assistant: assistant)
        for (i, t) in ["Nordlicht Robotics x Demo Capital", "Weekly Demo Team", "Kennenlernen Kim und Tom", "Planung Messe"].enumerated() {
            MeetingArchive.shared.upsert(MeetingRecord(id: "r\(i)", title: t, start: Date().addingTimeInterval(-86400 * Double(4 - i)), end: Date().addingTimeInterval(-86400 * Double(4 - i) + 2700), people: ["Lena Brandt"],
                                                       summary: MeetingSummary(title: t, overview: "Der Pilot läuft mit zwölf Robotern, der Kunde will im Februar verlängern.", tasks: [.init(who: "Ich", what: "Vertragsentwurf schicken", due: "bis Freitag", mine: true)])))
        }
        prep.tab = .notes
        if what == "record" { prep.openRecord = "r0" }
        if what == "live" {
            rec.preview(info, lines: [TranscriptLine(speaker: .me, start: 2, end: 6, text: "Hallo Lena, wie läuft der Pilot?"), TranscriptLine(speaker: .others, start: 7, end: 14, text: "Gut, wir haben jetzt zwölf Roboter im Einsatz.")],
                        points: [], hints: [], notes: "- Vesting klären", state: .running)
            rec.hidePanel()
        }
        show(MeetingPrepView(model: prep, recorder: rec), CGSize(width: 980, height: 680))
        keep += [prep, rec]
    }

    /// Stellt App-Wechsel nach (Meldungen wie von macOS) und prüft Dock-Symbol, Verstecken und Zurückholen.
    private static func switchTest(_ assistant: AssistantController) async {
        guard let other = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0 != .current }),
              let dialog = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy != .regular && $0 != .current }) else { return }
        let c = MeetingPrepWindowController(controller: MeetingPrepController(assistant: assistant), recorder: MeetingRecorder(assistant: assistant))
        let inbox = InboxWindowController(assistant: assistant)
        func w(_ t: String) -> NSWindow? { NSApp.windows.first { $0.title == t } }
        var ok = 0, all = 0
        func check(_ s: String, meetings: Bool, inbox: Bool, dock: Bool) {
            let good = (w("Meetings")?.isVisible == true) == meetings && (w("Message Center")?.isVisible == true) == inbox && (NSApp.activationPolicy() == .regular) == dock
            all += 1; if good { ok += 1 }
            print("\(good ? "ok  " : "FAIL") \(s)")
        }
        func pause(_ t: Double = 0.7) async { try? await Task.sleep(for: .seconds(t)) }
        func to(_ a: NSRunningApplication) { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: a]) }
        func back() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
        c.show(); await pause(); check("opened, icon in the Dock", meetings: true, inbox: false, dock: true)
        to(dialog); check("system dialog changes nothing", meetings: true, inbox: false, dock: true)
        to(other); check("other app: steps aside, icon stays", meetings: false, inbox: false, dock: true)
        back(); check("Cmd-Tab brings it back", meetings: true, inbox: false, dock: true)
        to(other); AppWindows.shared.quiet(); back(); check("menu bar panel does not bring it back", meetings: false, inbox: false, dock: true)
        AppWindows.shared.reopen(); check("Dock click brings it back", meetings: true, inbox: false, dock: true)
        inbox.show(); await pause(); to(other); check("both step aside", meetings: false, inbox: false, dock: true)
        c.show(); check("shortcut brings back only its own window", meetings: true, inbox: false, dock: true)
        await pause(); AppWindows.shared.reopen(); check("Dock click brings the rest", meetings: true, inbox: true, dock: true)
        AppWindows.shared.hold = true; to(other); check("while sending, windows stay", meetings: true, inbox: true, dock: true); AppWindows.shared.hold = false
        w("Meetings")?.close(); await pause(0.3); check("one closed, icon stays", meetings: false, inbox: true, dock: true)
        AppWindows.shared.closeAll(); await pause(0.4); check("all closed, icon gone", meetings: false, inbox: false, dock: false)
        c.show(); await pause(0.3); check("opens again", meetings: true, inbox: false, dock: true)
        print("\(ok)/\(all)")
        keep += [c, inbox]
    }

    /// Klickt mit künstlichen Mausereignissen im eigenen Fenster auf die beiden Kacheln und auf „New“.
    private static func tabsTest(_ assistant: AssistantController) async {
        let prep = MeetingPrepController(assistant: assistant), rec = MeetingRecorder(assistant: assistant)
        show(MeetingPrepView(model: prep, recorder: rec), CGSize(width: 980, height: 680))
        guard let w = keep.last as? NSWindow, let v = w.contentView else { return }
        try? await Task.sleep(for: .seconds(0.8))
        func click(_ x: CGFloat, _ y: CGFloat) async {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: v.bounds.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
                try? await Task.sleep(for: .milliseconds(80))
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        await click(300, 60); print("Notes, edge of tile: \(prep.tab == .notes)")
        await click(30, 130); print("Meetings, edge of tile: \(prep.tab == .meetings)")
        await click(283, 165); print("New: \(prep.composing)")
        await click(300, 60); print("Notes closes the form: \(prep.tab == .notes && !prep.composing)")
    }

    /// Bilder aller Fenster, hell und dunkel, nur mit erfundenen Daten (mit --demo starten).
    private static func look(_ assistant: AssistantController, _ dir: String) async {
        guard DemoData.isOn else { print("start with --demo"); return }
        let inbox = InboxController(assistant: assistant), prep = MeetingPrepController(assistant: assistant), rec = MeetingRecorder(assistant: assistant)
        inbox.start()
        try? await Task.sleep(for: .seconds(1.5))
        if let c = inbox.conversations.first { inbox.select(c.id) }
        try? await Task.sleep(for: .seconds(1))
        let empty = MeetingPrepController(assistant: assistant)
        empty.tab = .notes
        let later = MeetingInfo(id: "d2", title: "Weekly Demo Team", start: info.start + 7200, end: info.end + 7200, attendees: info.attendees)
        let next = MeetingInfo(id: "d3", title: "Planung Messe", start: info.start + 90000, end: info.end + 90000, attendees: info.attendees)
        prep.show([info, later, next], brief: brief)
        let nav = SettingsNavigation(), noop = {}
        nav.page = .voice
        let setup = SetupController(), menu = MenuModel()
        let all: [(String, AnyView, CGSize)] = [
            ("notes", AnyView(MeetingPrepView(model: empty, recorder: rec)), CGSize(width: 980, height: 760)),
            ("meetings", AnyView(MeetingPrepView(model: prep, recorder: rec)), CGSize(width: 980, height: 760)),
            ("inbox", AnyView(InboxView(model: inbox)), CGSize(width: 1120, height: 740)),
            ("settings", AnyView(SettingsView(indexer: ImageIndexer(), assistant: assistant, assistantState: assistant.state, nav: nav)), CGSize(width: 780, height: 620)),
            ("setup", AnyView(SetupView(model: setup)), CGSize(width: 620, height: 600)),
            ("menu", AnyView(MenuPanel(model: menu, settings: assistant.settings, act: MenuActions(settings: noop, setup: noop, picker: noop, inbox: noop, meetings: noop, notes: noop, grant: noop, quit: noop))), CGSize(width: 340, height: 560)),
        ]
        for dark in [true, false] {
            for (name, view, size) in all { show(view, size); keep.last?.setValue(NSAppearance(named: dark ? .darkAqua : .aqua), forKey: "appearance"); (keep.last as? NSWindow)?.title = "\(name)-\(dark ? "dark" : "light")" }
        }
        try? await Task.sleep(for: .seconds(2))
        for w in keep.compactMap({ $0 as? NSWindow }) {
            guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(w.title + ".png"))
        }
        print("saved \(keep.count)")
        keep += [inbox, prep, empty, rec]
    }

    /// Zieht die Leiste mit künstlichen Mausereignissen im eigenen Fenster (die echte Maus bleibt, wo sie ist).
    private static func dragTest(_ assistant: AssistantController) async {
        let d = DictationController(assistant: assistant)
        d.preview(.listening, handsFree: true)
        try? await Task.sleep(for: .seconds(0.5))
        let a = d.barFrame
        var p = NSPoint(x: a.midX, y: a.midY)
        DictationController.mouse = { p }
        func send(_ t: NSEvent.EventType) {
            let f = d.barWindow.frame
            let l = NSPoint(x: p.x - f.minX, y: p.y - f.minY)
            if let e = NSEvent.mouseEvent(with: t, location: l, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: d.barWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { d.barWindow.sendEvent(e) }
        }
        send(.leftMouseDown)
        for _ in 0..<20 { p.x -= 15; p.y += 10; send(.leftMouseDragged); try? await Task.sleep(for: .milliseconds(15)) }
        send(.leftMouseUp)
        try? await Task.sleep(for: .seconds(0.3))
        let b = d.barFrame
        print("moved by \(Int(b.midX - a.midX)), \(Int(b.minY - a.minY)) (expected -300, 200)")
        d.preview(.message("Copied. Allow Accessibility to insert text directly."))
        try? await Task.sleep(for: .seconds(0.3))
        print("with message: bar moved by \(Int(d.barFrame.midX - b.midX)), \(Int(d.barFrame.minY - b.minY)) (expected 0, 0), size \(Int(d.barFrame.width))x\(Int(d.barFrame.height))")
        d.resetPosition()
        for k in ["dictationBarX", "dictationBarY"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    private static func pill(_ assistant: AssistantController) {
        let d = DictationController(assistant: assistant)
        d.preview(.listening, handsFree: true)
        keep.append(d)
    }
}
#endif
