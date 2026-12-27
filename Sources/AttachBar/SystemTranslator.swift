import AttachBarCore
import Foundation
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

/// Apples Übersetzer auf dem Mac (macOS 26): offline, meist unter einer halben Sekunde. Braucht die geladenen
/// Sprachen (Systemeinstellungen > Allgemein > Sprache & Region > Übersetzungssprachen).
@MainActor
final class SystemTranslator {
    static let shared = SystemTranslator()

    enum State { case ready, needsDownload, unavailable }

    #if canImport(Translation)
    private var sessions: [String: Any] = [:]
    #endif

    func state(from: String, to: String) async -> State {
        #if canImport(Translation)
        if #available(macOS 26.0, *) {
            let a = Locale.Language(identifier: from), b = Locale.Language(identifier: to)
            if await usesIntelligence(from: from, to: to) { return .ready }
            switch await LanguageAvailability().status(from: a, to: b) {
            case .installed: return .ready
            case .supported: return .needsDownload
            default: return .unavailable
            }
        }
        #endif
        return .unavailable
    }

    /// Ab macOS 26.4 übersetzt auf Wunsch das Übersetzungsmodell von Apple Intelligence: besser im Satz, und es braucht
    /// keine geladenen Sprachen. Ohne ausdrücklichen Wunsch bekämen Apps für ältere macOS-Versionen den alten Weg.
    private func usesIntelligence(from: String, to: String) async -> Bool {
        #if canImport(Translation) && compiler(>=6.3)
        if #available(macOS 26.4, *) {
            return await LanguageAvailability(preferredStrategy: .highFidelity)
                .status(from: .init(identifier: from), to: .init(identifier: to)) == .installed
        }
        #endif
        return false
    }

    #if canImport(Translation)
    @available(macOS 26.0, *)
    private func open(from: String, to: String) async -> TranslationSession {
        let a = Locale.Language(identifier: from), b = Locale.Language(identifier: to)
        #if compiler(>=6.3)
        if #available(macOS 26.4, *), await usesIntelligence(from: from, to: to) {
            return TranslationSession(installedSource: a, target: b, preferredStrategy: .highFidelity)
        }
        #endif
        return TranslationSession(installedSource: a, target: b)
    }
    #endif

    /// Beide Richtungen vorladen (die erste Übersetzung dauert sonst etwa 2 s).
    func warm(native: String, fallback: String) {
        Task {
            for (a, b, word) in [(fallback, native, "Hello"), (native, fallback, "Hallo")] { _ = await run(word, from: a, to: b) }
        }
    }

    func translate(_ text: String, context: String, from: String?, to: String) async -> TranslationResult? {
        guard let from, let main = await run(text, from: from, to: to) else { return nil }
        guard TranslatePrompt.isShort(text) else { return TranslationResult(source: from, target: to, translation: main) }
        // Einzelne Wörter ohne Zusammenhang sind mehrdeutig: der übersetzte Satz zeigt, was hier gemeint ist
        let sentence = context.trimmingCharacters(in: .whitespacesAndNewlines)
        let inContext = sentence.isEmpty || sentence == text || sentence.count > 300 ? nil : await run(sentence, from: from, to: to)
        return TranslationResult(source: from, target: to, translation: TranslatePrompt.casing(main, like: text, context: context, from: from, to: to,
                                                                               isGerman: { Translator.isSpelled($0, "de") }),
                                 meaning: inContext ?? "")
    }

    private func run(_ text: String, from: String, to: String) async -> String? {
        #if canImport(Translation)
        guard #available(macOS 26.0, *), from != to else { return nil }
        let key = from + ">" + to
        let session: TranslationSession
        if let s = sessions[key] as? TranslationSession { session = s } else {
            guard await state(from: from, to: to) == .ready else { return nil }
            session = await open(from: from, to: to)
        }
        sessions[key] = session
        do {
            return try await session.translate(text).targetText
        } catch {
            NSLog("AttachBar system translation failed: %@", "\(error)")
            sessions[key] = nil
            return nil
        }
        #else
        return nil
        #endif
    }
}
