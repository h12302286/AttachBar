import AppKit
import AttachBarCore
import AVFoundation
import SwiftUI

/// Mitschreiben im Gespräch: Mikrofon (ich) und Ton des Macs (die anderen) werden auf dem Mac in Text umgewandelt.
/// Daneben läuft die Vorbereitung mit: was schon besprochen ist, was noch fehlt und was gerade hilft.
@MainActor
final class MeetingRecorder: ObservableObject {
    enum State: Equatable { case idle, offer, running, summarizing }

    @Published private(set) var state = State.idle
    @Published private(set) var title = ""
    @Published private(set) var meeting: MeetingInfo?
    @Published private(set) var started = Date()
    @Published private(set) var lines: [TranscriptLine] = []
    /// Was gerade gesagt wird (noch nicht endgültig).
    @Published private(set) var current = ""
    @Published private(set) var points: [TalkingPoint] = []
    @Published private(set) var hints: [LiveHint] = []
    @Published private(set) var preparing = false
    @Published private(set) var warning: String?
    @Published var notes = "" { didSet { if notes != oldValue { notesChanged() } } }
    @Published var collapsed = false
    @Published private(set) var visible = false

    let assistant: AssistantController
    weak var prep: MeetingPrepController?
    private let archive = MeetingArchive.shared
    var onFinished: (MeetingRecord) -> Void = { _ in }
    private var settings: AppSettings { assistant.settings }

    private var record: MeetingRecord?
    private var mic: MicCapture?
    private var system: SystemAudio?
    private var sessions: [AnyObject] = []
    private var mine: [SpeechPiece] = [], theirs: [SpeechPiece] = []
    private var loop: Task<Void, Never>?
    private var lastHintLength = 0
    private var heardOthers = false
    private var callApp: String?
    private var callGoneSince: Date?
    private var lastLine = Date()

    // Erkennen, dass ein Call läuft
    private var watch: Timer?
    private var micApp: (name: String, since: Date)?
    private var declined: String?

    init(assistant: AssistantController) { self.assistant = assistant }

    private lazy var panel: NSPanel = {
        let p = NotePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        // Beim Teilen des Bildschirms soll die Karte nicht zu sehen sein (nicht jede App hält sich daran)
        p.sharingType = .none
        p.contentView = NSHostingView(rootView: LiveNotesView(model: self))
        return p
    }()

    // MARK: Call erkennen

    func startWatching() {
        guard watch == nil else { return }
        watch = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        watch?.tolerance = 1
    }

    private func check() {
        guard DictationController.isSupported, settings.setupDone else { return }
        let app = AudioProcess.meetingAppUsingMic()
        if state == .running { callStillOn(app); return }
        guard let app else {
            micApp = nil; declined = nil
            if state == .offer { state = .idle; hidePanel() }
            return
        }
        if micApp?.name != app { micApp = (app, Date()) }
        guard settings.offerNotes, state == .idle, declined != app, !settings.isPaused, let since = micApp?.since,
              Date().timeIntervalSince(since) >= 10 else { return }
        let m = currentMeeting()
        meeting = m
        title = m?.title ?? "Call in \(app)"
        state = .offer
        showPanel()
    }

    /// Der Termin, der gerade läuft oder gleich beginnt.
    func currentMeeting(now: Date = Date()) -> MeetingInfo? {
        prep?.refresh()
        return prep?.meetings.filter { $0.start.addingTimeInterval(-10 * 60) <= now && $0.end > now }
            .min { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
    }

    func decline() {
        declined = micApp?.name
        state = .idle
        hidePanel()
    }

    /// Call vorbei: nach einer Minute ohne Mikrofon und ohne Gespräch selbst abschließen.
    private func callStillOn(_ app: String?) {
        if let app { callApp = app; callGoneSince = nil; return }
        guard callApp != nil else { return }
        let since = callGoneSince ?? Date()
        callGoneSince = since
        if Date().timeIntervalSince(since) > 60, Date().timeIntervalSince(lastLine) > 60 { Task { await finish() } }
    }

    // MARK: Mitschreiben

    /// Kürzel: Karte zeigen, starten oder die laufende Mitschrift ein- und ausblenden.
    func toggle() {
        switch state {
        case .running, .summarizing: visible ? hidePanel() : showPanel()
        case .offer: Task { await start(meeting) }
        case .idle: Task { await start(currentMeeting()) }
        }
    }

    func start(_ m: MeetingInfo?) async {
        guard state != .running, state != .summarizing else { showPanel(); return }
        guard #available(macOS 26.0, *) else { fail(SpeechError.unsupported.localizedDescription); return }
        guard await MicCapture.requestAccess() else { fail(SpeechError.denied.localizedDescription); return }
        guard state != .running else { return }
        meeting = m
        title = m?.title ?? (callAppTitle ?? "Conversation")
        started = Date()
        mine = []; theirs = []; lines = []; hints = []; current = ""; warning = nil
        heardOthers = false; callApp = micApp?.name; callGoneSince = nil; lastHintLength = 0; lastLine = Date(); collapsed = false
        let id = m?.id ?? ""
        notes = archive.notes(for: id)
        record = MeetingRecord(meetingID: id, title: title, start: started, end: started,
                               people: m?.attendees.map { $0.name.isEmpty ? $0.email : $0.name } ?? [], notes: notes)
        points = TalkingPoint.list(brief: prep?.briefs[id], notes: notes)
        state = .running
        showPanel()

        let t0 = started
        let languages = settings.speechLanguages
        let words = Dictation.Words(settings.dictationWords).names + (record?.people ?? [])
        let me = SpeechSession(languages: languages, both: false, words: words) { [weak self] u in Task { @MainActor in self?.take(u.piece, final: u.isFinal, me: true) } }
        let others = SpeechSession(languages: languages, both: false, words: words) { [weak self] u in Task { @MainActor in self?.take(u.piece, final: u.isFinal, me: false) } }
        sessions = [me, others]
        // Beide Tonspuren gegen dieselbe Uhr: Zeitpunkt, an dem der Puffer begann
        @Sendable func at(_ b: AVAudioPCMBuffer) -> Double {
            max(0, Date().timeIntervalSince(t0) - Double(b.frameLength) / b.format.sampleRate)
        }
        let m1 = MicCapture { b in me.feed(b, at: at(b)) }
        do { try m1.start() } catch { sessions = []; state = .idle; fail(error.localizedDescription); return }
        mic = m1
        let sys = SystemAudio { [weak self] b in
            others.feed(b, at: at(b))
            if MicCapture.level(b) > 0.05 { Task { @MainActor in self?.heardOthers = true } }
        }
        do { try sys.start(); system = sys } catch { warning = error.localizedDescription + " Only your microphone is noted." }
        Task {
            do {
                async let a: Void = me.start { Task { @MainActor [weak self] in self?.warning = "macOS is loading the language model once…" } }
                async let b: Void = others.start()
                _ = try await (a, b)
                if warning?.hasPrefix("macOS is loading") == true { warning = nil }
            } catch { warning = error.localizedDescription }
        }
        if let m, let prep, prep.briefs[id] == nil {
            // Nichts vorbereitet: nebenbei nachholen
            preparing = true
            Task {
                let b = await prep.prepare(m)
                preparing = false
                if let b, state == .running { points = TalkingPoint.list(brief: b, notes: notes, keeping: points) }
            }
        }
        runLoop()
    }

    private var callAppTitle: String? { micApp.map { "Call in \($0.name)" } }

    private func take(_ p: SpeechPiece, final: Bool, me: Bool) {
        guard state == .running else { return }
        guard final else {
            if p.confidence > 0.6 || current.isEmpty { current = String(p.text.suffix(160)) }
            return
        }
        if me { mine.append(p) } else { theirs.append(p) }
        lastLine = Date()
        lines = Transcript.merge(me: mine, others: theirs)
        current = ""
    }

    private func runLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, !Task.isCancelled, self.state == .running else { return }
                round += 1
                self.autosave()
                if #available(macOS 26.0, *), let e = self.sessions.compactMap({ ($0 as? SpeechSession)?.error }).first {
                    self.warning = "Listening stopped: \(e.localizedDescription) Finish and start again."
                }
                if !self.heardOthers, self.callApp != nil, Date().timeIntervalSince(self.started) > 40, self.warning == nil {
                    self.warning = "No sound from the others yet. Allow AttachBar in System Settings → Privacy & Security → Screen & System Audio Recording."
                }
                if self.heardOthers, self.warning?.hasPrefix("No sound") == true { self.warning = nil }
                if round % 3 == 0 { await self.updateHints() }
            }
        }
    }

    /// Beim Beenden: was bis hierhin gesagt wurde, bleibt (die Zusammenfassung lässt sich später nachholen).
    func autosave() {
        guard var r = record, !lines.isEmpty else { return }
        r.end = Date(); r.notes = notes
        record = r
        archive.saveTranscript(lines, id: r.id)
        archive.upsert(r)
    }

    private func notesChanged() {
        guard state == .running else { return }
        if let id = meeting?.id { archive.setNotes(notes, for: id) }
        points = TalkingPoint.list(brief: prep?.briefs[meeting?.id ?? ""], notes: notes, keeping: points)
    }

    func togglePoint(_ id: String) {
        guard let i = points.firstIndex(where: { $0.id == id }) else { return }
        points[i].covered.toggle()
        points[i].manual = true
    }

    func dismissHint(_ id: UUID) { hints.removeAll { $0.id == id }; if hints.isEmpty { refit() } }

    // MARK: Hinweise

    private var given: [LiveHint] = []

    private func updateHints() async {
        guard settings.liveHints else { return }
        let all = Transcript.text(lines)
        guard all.count - lastHintLength >= 120 else { return }
        lastHintLength = all.count
        let recent = Transcript.tail(all, 3500)
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM(), !llm.isSmall else {
            // Kleines Modell: nur abhaken, was wörtlich vorkam
            for i in points.indices where !points[i].covered && !points[i].manual && TalkingPoint.mentioned(points[i].text, in: all) { points[i].covered = true }
            return
        }
        let snippets = await findings(recent)
        let left = meeting.map { Int($0.end.timeIntervalSinceNow / 60) }
        let user = LiveHintPrompt.user(title: title, me: NSFullUserName(), points: points, notes: notes, snippets: snippets, given: given,
                                       transcript: recent, minutesLeft: left)
        guard let raw = try? await llm.complete(system: LiveHintPrompt.system, user: user, schema: LiveHintPrompt.schema, maxTokens: 500),
              state == .running,
              let r = LiveHintPrompt.parse(raw, points: points, snippets: snippets, hasNotes: !notes.isEmpty, given: given) else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            for i in points.indices where r.covered.contains(points[i].id) && !points[i].manual { points[i].covered = true }
            if !r.hints.isEmpty {
                given += r.hints
                hints = Array((r.hints + hints).prefix(3))
                if collapsed { collapsed = false }
            }
        }
        if !r.hints.isEmpty { showPanel() }
    }

    /// Passendes zum gerade Gesagten: frühere Notizen, Chats, Mails, Gedächtnis.
    private func findings(_ recent: String) async -> [AssistantSnippet] {
        let info = meeting ?? MeetingInfo(id: "live", title: title, start: started, end: Date().addingTimeInterval(3600))
        let own = prep?.ownEmails ?? []
        let earlier = MeetingRecord.earlier(archive.records.filter { $0.id != record?.id }, for: info, ownEmails: own)
        let terms = AssistantText.terms(recent, rules: settings.rules, max: 8)
        let convs = prep?.conversations() ?? []
        let related = await Task.detached(priority: .utility) {
            MeetingPrep.related(convs, meeting: info, terms: terms, ownEmails: own, max: 6)
        }.value
        let memory = MeetingPrompt.relevantMemory(assistant.longMemory.recall(for: String(recent.suffix(500)), app: "Calendar").text, terms: terms)
        return earlier + related + (memory.isEmpty ? [] : [AssistantSnippet(id: "mem", kind: .chat, title: "Memory", text: String(memory.prefix(1200)))])
    }

    // MARK: Abschließen

    func finish() async {
        guard state == .running, #available(macOS 26.0, *) else { return }
        state = .summarizing
        loop?.cancel()
        mic?.stop(); system?.stop()
        mic = nil; system = nil
        let s = sessions.compactMap { $0 as? SpeechSession }
        sessions = []
        if s.count == 2 {
            async let a = s[0].finish(), b = s[1].finish()
            let (x, y) = await (a, b)
            lines = Transcript.merge(me: x.map(\.piece), others: y.map(\.piece))
        }
        guard var r = record else { state = .idle; hidePanel(); return }
        record = nil
        r.end = Date(); r.notes = notes
        guard !lines.isEmpty || !notes.isEmpty else {
            archive.delete(r.id)
            state = .idle
            fail("Nothing was said, so there are no notes.")
            return
        }
        archive.saveTranscript(lines, id: r.id)
        archive.upsert(r)
        if !lines.isEmpty { r = await summarize(r, lines: lines) }
        state = .idle
        given = []
        hidePanel()
        onFinished(r)
    }

    /// Aufnahme verwerfen: nichts bleibt gespeichert.
    func discard() {
        loop?.cancel()
        mic?.stop(); system?.stop()
        mic = nil; system = nil
        if #available(macOS 26.0, *) { sessions.compactMap { $0 as? SpeechSession }.forEach { $0.cancel() } }
        sessions = []
        if let r = record { archive.delete(r.id) }
        record = nil
        lines = []; given = []
        declined = micApp?.name
        state = .idle
        hidePanel()
    }

    @Published private(set) var writing: Set<String> = []
    @Published private(set) var summaryError: String?

    @discardableResult
    func summarize(_ record: MeetingRecord, lines: [TranscriptLine]) async -> MeetingRecord {
        guard !writing.contains(record.id) else { return record }
        writing.insert(record.id)
        defer { writing.remove(record.id) }
        summaryError = nil
        var r = record
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else {
            summaryError = "Set up an AI model in Settings to get a summary. The transcript is saved."
            return r
        }
        let prepared = points.isEmpty ? TalkingPoint.list(brief: prep?.briefs[r.meetingID], notes: "") : points
        do {
            r.summary = try await Self.summary(r, lines: lines, prep: prepared.filter { $0.kind != .note }.map(\.text), llm: llm)
            if r.summary == nil { summaryError = "The model's answer couldn't be read. The transcript is saved." }
            if let t = r.summary?.title, !t.isEmpty, r.meetingID.isEmpty { r.title = t }
            archive.upsert(r)
        } catch { summaryError = error.localizedDescription }
        return r
    }

    nonisolated static func summary(_ r: MeetingRecord, lines: [TranscriptLine], prep: [String], llm: AssistantLLM) async throws -> MeetingSummary? {
        try await LLMInput.$patience.withValue(90) {
            var text = Transcript.text(lines)
            if let m = llm.maxText, text.count > m {
                // Auf dem Gerät: erst Stück für Stück, dann alles zusammen
                var parts: [String] = []
                for c in Transcript.chunks(text, max: m) {
                    parts.append(try await llm.complete(system: MeetingSummaryPrompt.chunkSystem, user: c, schema: [:], maxTokens: 400))
                }
                text = String(parts.joined(separator: "\n").prefix(m * 2))
            }
            // Das kleine Modell hält die Vorbereitung sonst für das Gespräch
            let user = MeetingSummaryPrompt.user(title: r.title, people: r.people, me: NSFullUserName(), notes: r.notes, prep: llm.isSmall ? [] : prep, transcript: text)
            let raw = try await llm.complete(system: MeetingSummaryPrompt.system, user: user, schema: MeetingSummaryPrompt.schema, maxTokens: 6000)
            return MeetingSummaryPrompt.parse(raw)
        }
    }

    // MARK: Karte

    private func fail(_ text: String) {
        warning = text
        showPanel()
        Task {
            try? await Task.sleep(for: .seconds(6))
            if state == .idle { hidePanel(); warning = nil }
        }
    }

    private var placed = false
    func showPanel() {
        if !placed, let s = NSScreen.main?.visibleFrame {
            panel.contentView?.layoutSubtreeIfNeeded()
            let size = panel.contentView?.fittingSize ?? CGSize(width: 340, height: 200)
            panel.setFrame(NSRect(x: s.maxX - size.width - 12, y: s.maxY - size.height - 12, width: size.width, height: size.height), display: true)
            placed = true
        }
        visible = true
        panel.orderFrontRegardless()
        refit()
    }

    func hidePanel() { visible = false; panel.orderOut(nil) }

    /// Größe an den Inhalt anpassen, die Oberkante bleibt stehen.
    func refit() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let view = self.panel.contentView else { return }
            view.layoutSubtreeIfNeeded()
            let size = view.fittingSize, f = self.panel.frame
            guard abs(size.height - f.height) > 1 || abs(size.width - f.width) > 1 else { return }
            var y = f.maxY - size.height
            if let s = (self.panel.screen ?? NSScreen.main)?.visibleFrame { y = max(s.minY + 4, y) }
            self.panel.setFrame(NSRect(x: f.minX, y: y, width: size.width, height: size.height), display: true)
        }
    }

    /// Erfundenes Gespräch für Bilder und Prüfungen.
    func preview(_ m: MeetingInfo, lines l: [TranscriptLine], points p: [TalkingPoint], hints h: [LiveHint], notes n: String, state s: State) {
        meeting = m; title = m.title; started = Date().addingTimeInterval(-14 * 60)
        notes = n; lines = l; points = p; hints = h; state = s
        showPanel()
    }
}

/// Karte, in die man tippen kann, ohne dass die Call-App den Vordergrund verliert.
final class NotePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct LiveNotesView: View {
    @ObservedObject var model: MeetingRecorder
    @State private var showAll = false


    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.state {
            case .offer: offer
            case .running: running
            case .summarizing:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Writing your notes…").font(.system(size: 13, weight: .semibold))
                }
            case .idle:
                if let w = model.warning { Label(w, systemImage: "info.circle").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .background(VisualEffectBackground(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Look.tint.opacity(0.12), lineWidth: 1))
        .onChange(of: layoutKey) { _, _ in model.refit() }
    }

    /// Alles, was die Höhe ändert.
    private var layoutKey: String {
        "\(model.state)|\(model.collapsed)|\(model.hints.count)|\(model.points.filter { !$0.covered }.count)|\(showAll)|\(model.warning ?? "")|\(model.preparing)"
    }

    private var offer: some View {
        Group {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 15, weight: .semibold)).foregroundStyle(Look.shine)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("Take notes? Tell the others first.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Not now") { model.decline() }.buttonStyle(SoftButton())
                Spacer()
                Button("Take notes") { Task { await model.start(model.meeting) } }.buttonStyle(AccentButton())
            }
            .controlSize(.regular)
        }
    }

    @ViewBuilder private var running: some View {
        HStack(spacing: 8) {
            Circle().fill(.red).frame(width: 8, height: 8)
            Text(model.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 6)
            TimelineView(.animation(minimumInterval: 1, paused: !model.visible)) { t in
                Text(Transcript.clock(t.date.timeIntervalSince(model.started))).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
            }
            icon(model.collapsed ? "chevron.down" : "chevron.up", model.collapsed ? "Show more" : "Show less") { model.collapsed.toggle() }
            icon("minus", "Hide (notes keep running)") { model.hidePanel() }
        }
        ForEach(model.hints) { hint($0) }
        if let w = model.warning {
            Label(w, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if !model.collapsed {
            checklist
            VStack(alignment: .leading, spacing: 5) {
                caption("YOUR NOTES")
                TextEditor(text: $model.notes)
                    .font(.system(size: 12.5)).scrollContentBackground(.hidden)
                    .frame(height: 74).padding(6)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Look.tint.opacity(0.06)))
                    .overlay(alignment: .topLeading) {
                        if model.notes.isEmpty {
                            Text("Jot things down, they shape the summary").font(.system(size: 12.5)).foregroundStyle(Look.faint)
                                .padding(.leading, 11).padding(.top, 6).allowsHitTesting(false)
                        }
                    }
            }
            Text(latest).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true).truncationMode(.head)
        }
        HStack {
            Menu {
                Button("Discard, keep nothing", role: .destructive) { model.discard() }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Spacer()
            Button { Task { await model.finish() } } label: { Label("Finish", systemImage: "stop.fill") }.buttonStyle(AccentButton())
        }
        .controlSize(.regular)
    }

    private var latest: String {
        if !model.current.isEmpty { return model.current }
        return model.lines.last.map { ($0.speaker == .me ? "You: " : "") + $0.text } ?? "Listening…"
    }

    private var open: [TalkingPoint] { model.points.filter { !$0.covered } }

    @ViewBuilder private var checklist: some View {
        if model.preparing {
            HStack(spacing: 8) { ProgressView().controlSize(.mini); Text("Looking up what matters for this meeting…").font(.system(size: 11.5)).foregroundStyle(.secondary) }
        } else if !model.points.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    caption(open.isEmpty ? "ALL COVERED" : "STILL TO RAISE")
                    Spacer()
                    Text("\(model.points.count - open.count) of \(model.points.count)").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                }
                ForEach(showAll ? model.points : Array(open.prefix(4))) { p in
                    Button { withAnimation(.easeOut(duration: 0.2)) { model.togglePoint(p.id) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: p.covered ? "checkmark.circle.fill" : "circle").font(.system(size: 12))
                                .foregroundStyle(p.covered ? AnyShapeStyle(Look.shine) : AnyShapeStyle(.secondary))
                            Text(p.text).font(.system(size: 12.5)).strikethrough(p.covered).foregroundStyle(p.covered ? .secondary : .primary)
                                .lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(p.source.isEmpty ? p.text : "\(p.text)\n\(p.source)")
                }
                if model.points.count > 4 {
                    Button(showAll ? "Show less" : "Show all") { showAll.toggle() }.buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func hint(_ h: LiveHint) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: h.kind == .answer ? "lightbulb.fill" : h.kind == .remind ? "arrow.uturn.left.circle.fill" : "questionmark.circle.fill")
                .font(.system(size: 14)).foregroundStyle(Look.shine)
            VStack(alignment: .leading, spacing: 2) {
                Text(h.text).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if !h.source.isEmpty { Text(h.source).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            icon("xmark", "Dismiss") { withAnimation { model.dismissHint(h.id) } }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Glow.colors[2].opacity(0.14)))
    }

    private func caption(_ t: String) -> some View { Text(t).font(.system(size: 10, weight: .semibold)).tracking(0.5).foregroundStyle(.secondary) }

    private func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).foregroundStyle(.secondary)
                .frame(width: 20, height: 20).background(Circle().fill(Look.tint.opacity(0.07))).contentShape(Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}
