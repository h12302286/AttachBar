import Foundation

/// Wofür eine Anfrage an das Modell auf dem Gerät ist. Es kann immer nur eine Sache gleichzeitig.
public enum ModelPriority: Int, Comparable, Sendable {
    /// Vorbereitete Antworten, Terminsuche: niemand wartet darauf.
    case background
    /// Jemand hat etwas ausgelöst und schaut auf das Ergebnis.
    case waiting
    /// Vervollständigen beim Tippen: nach einer Sekunde nutzlos.
    case typing

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    @TaskLocal public static var current = ModelPriority.waiting
    /// Kennung, unter der ein Auftrag später vorgezogen werden kann.
    @TaskLocal public static var tag: String?
}

/// Eine Anfrage nach der anderen, die wichtigste zuerst. Eine laufende Hintergrundanfrage wird abgebrochen, sobald
/// jemand wartet, und danach von vorn gestartet. (Gemessen: Tippen wartete sonst 12 s hinter vier Hintergrundantworten.)
public actor ModelQueue {
    final class Job {
        var priority: ModelPriority
        let tag: String?
        var turn: CheckedContinuation<Void, Never>?
        var cancelRun: (() -> Void)?
        var preempted = false
        init(priority: ModelPriority, tag: String?) { self.priority = priority; self.tag = tag }
    }

    private var running: Job?
    private var waiting: [Job] = []
    private var lastForeground = Date.distantPast
    private var idleTimer: Task<Void, Never>?
    /// So lange nach der letzten wichtigen Anfrage bleibt es ruhig, damit Hintergrundarbeit nicht bei jedem Wort neu beginnt.
    private let idle: TimeInterval

    public init(idle: TimeInterval = 1) { self.idle = idle }

    public func run<T: Sendable>(_ op: @escaping @Sendable () async throws -> T) async throws -> T {
        let job = Job(priority: ModelPriority.current, tag: ModelPriority.tag)
        while true {
            await turn(job)
            if Task.isCancelled { finish(job); throw CancellationError() }
            if job.preempted { job.preempted = false; finish(job); continue }
            let task = Task { try await op() }
            job.cancelRun = { task.cancel() }
            let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
            job.cancelRun = nil
            let again = job.preempted && !Task.isCancelled
            job.preempted = false
            finish(job)
            if again, case .failure = result { continue }
            return try result.get()
        }
    }

    /// Auf einen Hintergrundauftrag wartet jetzt doch jemand (der Chat wurde geöffnet).
    public func raise(_ tag: String, to priority: ModelPriority = .waiting) {
        for j in waiting + [running].compactMap({ $0 }) where j.tag == tag && j.priority < priority { j.priority = priority }
        next()
    }

    private func turn(_ job: Job) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                job.turn = c
                waiting.append(job)
                if let r = running, r.priority == .background, job.priority > .background, !r.preempted {
                    r.preempted = true
                    r.cancelRun?()
                }
                next()
            }
        } onCancel: { Task { await self.wake(job) } }
    }

    /// Abgebrochen, während der Auftrag noch wartet: sofort weiterlaufen lassen, `run` beendet ihn dann.
    private func wake(_ job: Job) {
        guard let i = waiting.firstIndex(where: { $0 === job }) else { return }
        waiting.remove(at: i)
        let t = job.turn
        job.turn = nil
        t?.resume()
    }

    private func finish(_ job: Job) {
        if job.priority > .background { lastForeground = Date() }
        if running === job { running = nil }
        next()
    }

    private func next() {
        guard running == nil, let top = waiting.map(\.priority).max(),
              let i = waiting.firstIndex(where: { $0.priority == top }) else { return }
        if top == .background {
            let rest = idle - Date().timeIntervalSince(lastForeground)
            if rest > 0 {
                guard idleTimer == nil else { return }
                idleTimer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(rest))
                    await self?.idleOver()
                }
                return
            }
        }
        let job = waiting.remove(at: i)
        running = job
        let t = job.turn
        job.turn = nil
        t?.resume()
    }

    private func idleOver() { idleTimer = nil; next() }
}
