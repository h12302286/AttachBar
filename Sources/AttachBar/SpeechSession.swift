import AttachBarCore
import AVFoundation
import Speech

enum SpeechError: LocalizedError {
    case unsupported, noLanguage, noMicrophone, denied
    var errorDescription: String? {
        switch self {
        case .unsupported: return "Dictation and meeting notes need macOS 26 or later."
        case .noLanguage: return "macOS can't recognize the chosen language."
        case .noMicrophone: return "No microphone found."
        case .denied: return "Microphone access is off. Turn on AttachBar in System Settings → Privacy & Security → Microphone."
        }
    }
}

/// Apples Spracherkennung auf dem Gerät: nichts verlässt den Mac, kein Kontingent. Erkennt mehrere Sprachen zugleich.
/// Ton darf sofort kommen, auch wenn die Modelle noch laden; er wird so lange aufgehoben.
@available(macOS 26.0, *)
final class SpeechSession: @unchecked Sendable {
    struct Update: Sendable {
        let piece: SpeechPiece
        /// SpeechTranscriber (schreibt sauber); sonst DictationTranscriber (kennt das Wörterbuch).
        let main: Bool
        let isFinal: Bool
        /// Einzelne Wörter mit Zeit und Sicherheit (nur im fertigen Text).
        var words: [HeardWord] = []
    }

    private let languages: [String]
    private let both: Bool
    private let words: [String]
    private let onUpdate: @Sendable (Update) -> Void
    private let lock = NSLock()
    private var waiting: [(AVAudioPCMBuffer, Double?)] = []
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    /// Ende des bisherigen Tons in Abtastwerten. Ganze Zahlen: gerundete Sekunden überlappen sich, und dann bricht die
    /// Erkennung ab.
    private var lastEnd: Int64 = 0
    /// Fehler der Erkennung (nil, solange alles läuft).
    private var failure: Error?
    private var closed = false
    private var finals: [Update] = []
    private var analyzer: SpeechAnalyzer?
    private var readers: [Task<Void, Never>] = []
    private let stream: AsyncStream<AnalyzerInput>
    private let input: AsyncStream<AnalyzerInput>.Continuation

    /// `both`: zusätzlich der zweite Erkenner je Sprache (fürs Diktieren).
    init(languages: [String], both: Bool, words: [String] = [], onUpdate: @escaping @Sendable (Update) -> Void) {
        self.languages = languages; self.both = both; self.words = words; self.onUpdate = onUpdate
        (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
    }

    /// Fehlende Sprachmodelle lädt macOS einmal nach (Apple, gemeinsam für alle Apps).
    func start(onDownload: @escaping @Sendable () -> Void = {}) async throws {
        var modules: [any SpeechModule] = []
        var starts: [() -> Task<Void, Never>] = []
        for l in languages {
            let wanted = Locale(identifier: l)
            if SpeechTranscriber.isAvailable, let loc = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
                let m = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [.volatileResults],
                                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
                modules.append(m)
                starts.append { [self] in Task { do { for try await r in m.results { take(l, r.text, r.isFinal, main: true) } } catch { failed(error) } } }
            }
            if both || modules.isEmpty, let loc = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
                let m = DictationTranscriber(locale: loc, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults],
                                             attributeOptions: [.audioTimeRange, .transcriptionConfidence])
                modules.append(m)
                starts.append { [self] in Task { do { for try await r in m.results { take(l, r.text, r.isFinal, main: false) } } catch { failed(error) } } }
            }
        }
        guard !modules.isEmpty else { throw SpeechError.noLanguage }
        if await AssetInventory.status(forModules: modules) != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            onDownload()
            try await request.downloadAndInstall()
        }
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else { throw SpeechError.noLanguage }
        let a = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .lingering))
        if !words.isEmpty {
            let c = AnalysisContext()
            c.contextualStrings[.general] = Array(words.prefix(100))
            try? await a.setContext(c)
        }
        try await a.prepareToAnalyze(in: fmt)
        try await a.start(inputSequence: stream)
        let tasks = starts.map { $0() }
        ready(a, fmt, tasks)
    }

    private func ready(_ a: SpeechAnalyzer, _ fmt: AVAudioFormat, _ tasks: [Task<Void, Never>]) {
        lock.lock(); defer { lock.unlock() }
        analyzer = a; readers = tasks; format = fmt
        for (b, at) in waiting { push(b, at) }
        waiting = []
    }

    private func take(_ language: String, _ text: AttributedString, _ isFinal: Bool, main: Bool) {
        var from = Double.infinity, to = 0.0, sum = 0.0, weight = 0.0
        var words: [HeardWord] = []
        for run in text.runs {
            if let r = run.audioTimeRange { from = min(from, r.start.seconds); to = max(to, r.end.seconds) }
            if let c = run.transcriptionConfidence {
                let n = Double(text[run.range].characters.count)
                sum += c * n; weight += n
            }
            if isFinal { words.append(HeardWord(text: String(text[run.range].characters), start: run.audioTimeRange?.start.seconds ?? to, end: run.audioTimeRange?.end.seconds ?? to, confidence: run.transcriptionConfidence ?? 0)) }
        }
        let u = Update(piece: SpeechPiece(language: language, start: from.isFinite ? from : 0, end: to, text: String(text.characters),
                                          confidence: weight > 0 ? sum / weight : 0), main: main, isFinal: isFinal, words: words)
        if isFinal { lock.lock(); finals.append(u); lock.unlock() }
        onUpdate(u)
    }

    /// Ton vom Audio-Thread. `at`: Sekunden seit Beginn, damit Mikrofon und Mac-Ton dieselbe Uhr haben.
    func feed(_ buffer: AVAudioPCMBuffer, at: Double? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        if format == nil { waiting.append((buffer, at)) } else { push(buffer, at) }
    }

    private func push(_ buffer: AVAudioPCMBuffer, _ at: Double?) {
        guard let format, buffer.frameLength > 0 else { return }
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
        let ratio = format.sampleRate / buffer.format.sampleRate
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 256) else { return }
        nonisolated(unsafe) var used = false
        nonisolated(unsafe) let source = buffer
        converter.convert(to: out, error: nil) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true
            status.pointee = .haveData
            return source
        }
        guard out.frameLength > 0 else { return }
        // Nur echte Lücken (Gerätewechsel, Pause) verschieben die Zeit
        var start = lastEnd
        if let at { let wanted = Int64(at * format.sampleRate); if wanted > lastEnd + Int64(format.sampleRate / 2) { start = wanted } }
        lastEnd = start + Int64(out.frameLength)
        input.yield(AnalyzerInput(buffer: out, bufferStartTime: CMTime(value: start, timescale: CMTimeScale(format.sampleRate))))
    }

    private func failed(_ e: Error) {
        guard !(e is CancellationError) else { return }
        lock.lock(); if failure == nil { failure = e }; lock.unlock()
    }
    var error: Error? { lock.lock(); defer { lock.unlock() }; return failure }

    /// Ende des Tons: wartet, bis alles erkannt ist.
    func finish() async -> [Update] {
        let (a, tasks) = close()
        do { try await a?.finalizeAndFinishThroughEndOfInput() } catch { failed(error) }
        for t in tasks { await t.value }
        return all()
    }

    func cancel() {
        let (a, tasks) = close()
        for t in tasks { t.cancel() }
        Task { await a?.cancelAndFinishNow() }
    }

    private func close() -> (SpeechAnalyzer?, [Task<Void, Never>]) {
        lock.lock(); defer { lock.unlock() }
        closed = true
        input.finish()
        return (analyzer, readers)
    }
    private func all() -> [Update] { lock.lock(); defer { lock.unlock() }; return finals }

    /// Was jeder Erkenner insgesamt gehört hat.
    static func heard(_ updates: [Update]) -> [Dictation.Heard] {
        let groups = Dictionary(grouping: updates) { "\($0.piece.language)|\($0.main)" }
        return groups.values.map { list in
            let weight = Double(list.map(\.piece.text.count).reduce(0, +))
            let conf = weight > 0 ? list.map { $0.piece.confidence * Double($0.piece.text.count) }.reduce(0, +) / weight : 0
            return .init(language: list[0].piece.language, text: list.map(\.piece.text).joined(), confidence: conf, main: list[0].main, words: list.flatMap(\.words))
        }
    }

    /// Sprachen, die macOS erkennt (Codes wie "de", "en").
    static func supportedLanguages() async -> [String] {
        var codes = Set<String>()
        for l in await SpeechTranscriber.supportedLocales { if let c = l.language.languageCode?.identifier { codes.insert(c) } }
        for l in await DictationTranscriber.supportedLocales { if let c = l.language.languageCode?.identifier { codes.insert(c) } }
        return codes.sorted()
    }
}
