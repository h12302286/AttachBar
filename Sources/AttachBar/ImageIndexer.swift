import Foundation
import AttachBarCore

/// Analysiert im Hintergrund die neuesten Bilder (lokal mit Vision, optional mit Claude)
/// und hält den Index für die Suche bereit.
@MainActor
final class ImageIndexer: ObservableObject {
    let index = ImageIndex()
    /// Für die Suche: Kopie des Index im Speicher.
    private(set) var snapshot: [String: ImageInfo] = [:]
    @Published private(set) var status = "Not started yet"
    @Published private(set) var claudeStatus: String?

    private let settings = AppSettings.shared
    private var loop: Task<Void, Never>?
    private var claudeBlocked = false

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            if let snap = await self?.index.snapshot() { self?.snapshot = snap }
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                await self?.runPass()
                try? await Task.sleep(for: .seconds(90))
            }
        }
    }

    /// Nach Änderung des API-Schlüssels erneut versuchen.
    func resetClaude() { claudeBlocked = false; claudeStatus = nil }

    private func runPass() async {
        guard !settings.isPaused, settings.visionEnabled else {
            status = settings.visionEnabled ? "Paused" : "Image analysis is off"
            return
        }
        let rules = settings.rules
        let folders = settings.folders
        let images = await Task.detached(priority: .utility) { Self.recentImages(rules: rules, folders: folders) }.value

        var analyzed = 0
        for c in images {
            if Task.isCancelled || settings.isPaused { break }
            guard await index.needsAnalysis(c.url, modified: c.modified) else { continue }
            let url = c.url, modified = c.modified
            if let info = await Task.detached(priority: .utility, operation: { ImageAnalyzer.analyze(url, modified: modified) }).value {
                await index.set(info, for: url)
                analyzed += 1
                if analyzed % 20 == 0 { await index.save(); snapshot = await index.snapshot() }
            }
        }
        await describeWithClaude(images)
        await index.prune()
        await index.save()
        snapshot = await index.snapshot()
        status = "\(snapshot.count) images indexed"
    }

    private func describeWithClaude(_ images: [Candidate]) async {
        guard settings.claudeEnabled, !claudeBlocked, let key = settings.claudeAPIKey, !key.isEmpty else { return }
        let describer = ClaudeImageDescriber(apiKey: key, model: settings.claudeModel)
        var done = 0
        for c in images.prefix(40) {
            if Task.isCancelled || settings.isPaused || !settings.claudeEnabled { break }
            guard let info = await index.info(for: c.url), info.aiTags == nil else { continue }
            do {
                let r = try await describer.describe(c.url, isSticker: info.isSticker)
                await index.setAI(description: r.description, tags: r.tags, for: c.url)
                done += 1
            } catch let e as ClaudeImageDescriber.Failure where e.isFatal {
                claudeBlocked = true
                claudeStatus = e.localizedDescription
                return
            } catch {
                claudeStatus = error.localizedDescription
            }
        }
        if done > 0 { claudeStatus = "\(done) images described by Claude" }
    }

    /// Die neuesten Bilder aus Screenshots, Downloads, angepinntem Ordner und (per Spotlight) dem ganzen Benutzerordner.
    nonisolated static func recentImages(rules: RulesConfig, folders: FolderSet, limit: Int = 300) -> [Candidate] {
        let images = RulesConfig.Category(id: "index", title: "", keywords: [],
                                          sources: [.screenshots, .downloads, .pinned, .spotlight],
                                          fileTypes: ["public.image"])
        var r = rules
        r.alwaysIncludeLatestScreenshot = false
        return CandidateFinder.find(category: images, folders: folders,
                                    context: SearchContext(rules: r, stickerCheck: { _ in false }), limit: limit)
    }
}
