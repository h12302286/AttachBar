import Foundation
import ServiceManagement
import AttachBarCore

/// Persistente Einstellungen (UserDefaults) und die editierbare rules.json.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @Published var pinnedFolder: URL? {
        didSet { defaults.set(pinnedFolder?.path, forKey: "pinnedFolder") }
    }
    /// Bilder zusätzlich als PNG-Daten in die Zwischenablage legen (falls das Ziel keine Datei-URLs annimmt).
    @Published var pasteImagesAsData: Bool {
        didSet { defaults.set(pasteImagesAsData, forKey: "pasteImagesAsData") }
    }
    @Published var isPaused: Bool {
        didSet { defaults.set(isPaused, forKey: "isPaused") }
    }
    /// Bilder lokal mit Apple Vision analysieren (Objekte, Text, Sticker).
    @Published var visionEnabled: Bool {
        didSet { defaults.set(visionEnabled, forKey: "visionEnabled") }
    }
    /// Zusätzlich Beschreibungen von Claude holen (Bilder gehen dafür an Anthropic).
    @Published var claudeEnabled: Bool {
        didSet { defaults.set(claudeEnabled, forKey: "claudeEnabled") }
    }
    @Published var claudeModel: String {
        didSet { defaults.set(claudeModel, forKey: "claudeModel") }
    }
    /// Öffnen-Dialoge (jede App, jeder Browser) erkennen und Vorschläge daneben zeigen.
    @Published var dialogAssist: Bool {
        didSet { defaults.set(dialogAssist, forKey: "dialogAssist") }
    }
    // MARK: Schreibassistent
    /// Beim Schreiben in allen Apps Vorschläge aus eigenen Daten machen.
    @Published var assistantEnabled: Bool {
        didSet { defaults.set(assistantEnabled, forKey: "assistantEnabled") }
    }
    /// "gemini", "claude" oder "local".
    @Published var assistantProvider: String {
        didSet { defaults.set(assistantProvider, forKey: "assistantProvider") }
    }
    @Published var geminiModel: String {
        didSet { defaults.set(geminiModel, forKey: "geminiModel") }
    }
    @Published var assistantUseFiles: Bool { didSet { defaults.set(assistantUseFiles, forKey: "assistantUseFiles") } }
    @Published var assistantUseCalendar: Bool { didSet { defaults.set(assistantUseCalendar, forKey: "assistantUseCalendar") } }
    @Published var assistantUseMail: Bool { didSet { defaults.set(assistantUseMail, forKey: "assistantUseMail") } }
    @Published var assistantUseContacts: Bool { didSet { defaults.set(assistantUseContacts, forKey: "assistantUseContacts") } }
    /// Sichtbarer Text im aktuellen Fenster (Chatverlauf, offene Mail, Webseite).
    @Published var assistantUseScreen: Bool { didSet { defaults.set(assistantUseScreen, forKey: "assistantUseScreen") } }
    @Published var assistantUseReminders: Bool { didSet { defaults.set(assistantUseReminders, forKey: "assistantUseReminders") } }
    /// Kurzzeitgedächtnis: zuletzt gesehene Fenster und eigene gesendete Nachrichten (20 Min., nur im Speicher).
    @Published var assistantUseHistory: Bool { didSet { defaults.set(assistantUseHistory, forKey: "assistantUseHistory") } }
    /// Antwort-Vorschläge bei leerem Chatfeld.
    @Published var assistantReplies: Bool { didSet { defaults.set(assistantReplies, forKey: "assistantReplies") } }
    /// Beim Tippen einer echten Frage in einen Chat erst auf dem Mac nachsehen, ob die Antwort schon da ist.
    @Published var questionCheck: Bool { didSet { defaults.set(questionCheck, forKey: "questionCheck") } }
    /// Ausgemachte Termine in Chats und Mails erkennen und zum Eintragen vorschlagen.
    @Published var appointmentDetect: Bool { didSet { defaults.set(appointmentDetect, forKey: "appointmentDetect") } }
    /// Write replies to new mails in the background, so a reply in Outlook or Apple Mail starts with a draft at once.
    @Published var prepareReplies: Bool { didSet { defaults.set(prepareReplies, forKey: "prepareReplies") } }
    /// ⌥T übersetzt den markierten Text; Zielsprache "auto" oder ein Sprachcode.
    @Published var translateEnabled: Bool { didSet { defaults.set(translateEnabled, forKey: "translateEnabled") } }
    @Published var translateTarget: String { didSet { defaults.set(translateTarget, forKey: "translateTarget") } }
    @Published var rewriteEnabled: Bool { didSet { defaults.set(rewriteEnabled, forKey: "rewriteEnabled") } }
    /// Titel und Adressen aller offenen Browser-Tabs (AppleScript, fragt einmal nach Erlaubnis).
    @Published var assistantUseTabs: Bool { didSet { defaults.set(assistantUseTabs, forKey: "assistantUseTabs") } }
    /// Langzeitgedächtnis (lokal, verschlüsselt).
    @Published var assistantUseMemory: Bool { didSet { defaults.set(assistantUseMemory, forKey: "assistantUseMemory") } }
    /// Vorschlag als grauer Text direkt im Feld (sonst als Kästchen neben dem Cursor).
    /// Claude-Connector: die Claude-App darf über AttachBar offene Nachrichten lesen und (mit 5 s Frist) senden.
    @Published var claudeConnector: Bool { didSet { defaults.set(claudeConnector, forKey: "claudeConnector") } }
    @Published var assistantInlineGhost: Bool { didSet { defaults.set(assistantInlineGhost, forKey: "assistantInlineGhost") } }
    /// Wie lange Einträge ohne erneute Nutzung bleiben (Tage).
    @Published var memoryRetentionDays: Int { didSet { defaults.set(memoryRetentionDays, forKey: "memoryRetentionDays") } }
    /// Fakten aus gelesenen Seiten mit Apples Modell auf dem Gerät erkennen.
    @Published var memoryFacts: Bool { didSet { defaults.set(memoryFacts, forKey: "memoryFacts") } }
    /// Stärkeres Modell für Antworten und knifflige Sätze.
    @Published var assistantSmart: Bool { didSet { defaults.set(assistantSmart, forKey: "assistantSmart") } }
    /// Bundle-IDs, in denen der Assistent nie mitliest (Passwortmanager, Terminal …).
    @Published var assistantExcluded: [String] {
        didSet { defaults.set(assistantExcluded, forKey: "assistantExcluded") }
    }
    var assistantExcludedSet: Set<String> { Set(assistantExcluded) }

    static let defaultExcluded = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.apple.keychainaccess",
        "com.apple.Passwords", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
    ]

    var googleAPIKey: String? {
        get { Keychain.get("google-api-key") }
        set { objectWillChange.send(); Keychain.set(newValue, account: "google-api-key") }
    }

    /// Tastenkürzel für die Schnellauswahl (siehe HotKeyPreset).
    @Published var pickerHotkey: String {
        didSet { defaults.set(pickerHotkey, forKey: "pickerHotkey") }
    }
    /// Gesetzt, wenn das Kürzel schon von einer anderen App belegt ist.
    @Published var hotkeyError: String?
    @Published private(set) var rules: RulesConfig = .defaults
    @Published private(set) var rulesError: String?
    @Published private(set) var rulesNotice: String?

    /// Einrichtung beim ersten Start abgeschlossen
    var setupDone: Bool {
        get { defaults.bool(forKey: "setupDone") }
        set { defaults.set(newValue, forKey: "setupDone") }
    }

    var hasSeenOnboarding: Bool {
        get { defaults.bool(forKey: "hasSeenOnboarding") }
        set { defaults.set(newValue, forKey: "hasSeenOnboarding") }
    }

    nonisolated static let supportDir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AttachBar", isDirectory: true)
    let rulesURL = AppSettings.supportDir.appendingPathComponent("rules.json")
    private var rulesModDate: Date?

    private init() {
        defaults.register(defaults: [
            "visionEnabled": true, "dialogAssist": true, "claudeModel": "claude-haiku-5-5"
        ])
        pinnedFolder = defaults.string(forKey: "pinnedFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        pasteImagesAsData = defaults.bool(forKey: "pasteImagesAsData")
        isPaused = defaults.bool(forKey: "isPaused")
        visionEnabled = defaults.bool(forKey: "visionEnabled")
        claudeEnabled = defaults.bool(forKey: "claudeEnabled")
        claudeModel = defaults.string(forKey: "claudeModel") ?? "claude-haiku-5-5"
        dialogAssist = defaults.bool(forKey: "dialogAssist")
        pickerHotkey = defaults.string(forKey: "pickerHotkey") ?? HotKeyPreset.default.id
        defaults.register(defaults: [
            "assistantEnabled": true, "assistantUseFiles": true, "assistantUseCalendar": true,
            "assistantUseMail": true, "assistantUseContacts": true, "assistantUseScreen": true,
            "assistantUseReminders": true, "assistantUseHistory": true,
            "assistantReplies": true, "questionCheck": true, "appointmentDetect": true, "prepareReplies": true, "translateEnabled": true, "translateTarget": "auto", "rewriteEnabled": true, "assistantSmart": true, "assistantUseTabs": true,
            "assistantUseMemory": true, "assistantInlineGhost": true, "claudeConnector": true, "memoryRetentionDays": 90, "memoryFacts": true,
        ])
        assistantEnabled = defaults.bool(forKey: "assistantEnabled")
        // Neu installiert: Apple Intelligence, wenn es da ist (kostenlos, ohne Schlüssel), sonst Gemini
        assistantProvider = defaults.string(forKey: "assistantProvider") ?? (AppleIntelligence.isAvailable ? "apple" : "gemini")
        let storedModel = defaults.string(forKey: "geminiModel")
        let oldDefaults: Set<String?> = [nil, "gemini-3.5-flash-lite", "gemini-3-flash-preview"]
        geminiModel = oldDefaults.contains(storedModel) ? GeminiClient.defaultModel : storedModel!
        assistantUseFiles = defaults.bool(forKey: "assistantUseFiles")
        assistantUseCalendar = defaults.bool(forKey: "assistantUseCalendar")
        assistantUseMail = defaults.bool(forKey: "assistantUseMail")
        assistantUseContacts = defaults.bool(forKey: "assistantUseContacts")
        assistantUseScreen = defaults.bool(forKey: "assistantUseScreen")
        assistantUseReminders = defaults.bool(forKey: "assistantUseReminders")
        assistantUseHistory = defaults.bool(forKey: "assistantUseHistory")
        assistantReplies = defaults.bool(forKey: "assistantReplies")
        questionCheck = defaults.bool(forKey: "questionCheck")
        appointmentDetect = defaults.bool(forKey: "appointmentDetect")
        prepareReplies = defaults.bool(forKey: "prepareReplies")
        translateEnabled = defaults.bool(forKey: "translateEnabled")
        translateTarget = defaults.string(forKey: "translateTarget") ?? "auto"
        rewriteEnabled = defaults.bool(forKey: "rewriteEnabled")
        assistantSmart = defaults.bool(forKey: "assistantSmart")
        assistantUseTabs = defaults.bool(forKey: "assistantUseTabs")
        assistantUseMemory = defaults.bool(forKey: "assistantUseMemory")
        assistantInlineGhost = defaults.bool(forKey: "assistantInlineGhost")
        claudeConnector = defaults.bool(forKey: "claudeConnector")
        memoryRetentionDays = defaults.integer(forKey: "memoryRetentionDays")
        memoryFacts = defaults.bool(forKey: "memoryFacts")
        assistantExcluded = defaults.stringArray(forKey: "assistantExcluded") ?? AppSettings.defaultExcluded
        ensureRulesFile()
        reloadRulesIfChanged(force: true)
        migrateRulesIfOld()
    }

    // MARK: rules.json

    private func ensureRulesFile() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: rulesURL.path) else { return }
        try? fm.createDirectory(at: rulesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(RulesConfig.defaultJSON.utf8).write(to: rulesURL)
    }

    /// Ältere rules.json (v1) wird gesichert und durch die neuen Standardregeln ersetzt.
    private func migrateRulesIfOld() {
        guard rulesError == nil, rules.version < RulesConfig.currentVersion else { return }
        let backup = rulesURL.deletingLastPathComponent().appendingPathComponent("rules.v\(rules.version).json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: rulesURL, to: backup)
        try? resetRules()
        rulesNotice = "Rules updated to version \(RulesConfig.currentVersion). The old file was backed up as \(backup.lastPathComponent)."
    }

    /// Liest die JSON neu, wenn sie sich auf der Platte geändert hat (z. B. im Texteditor bearbeitet).
    func reloadRulesIfChanged(force: Bool = false) {
        let mod = (try? rulesURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard force || mod != rulesModDate else { return }
        rulesModDate = mod
        do {
            rules = try RulesConfig.decode(Data(contentsOf: rulesURL))
            rulesError = nil
        } catch {
            rulesError = "rules.json is invalid, using default rules: \(error.localizedDescription)"
            rules = .defaults
        }
    }

    func saveRules(_ new: RulesConfig) throws {
        try new.encoded().write(to: rulesURL, options: .atomic)
        reloadRulesIfChanged(force: true)
    }

    func resetRules() throws {
        try Data(RulesConfig.defaultJSON.utf8).write(to: rulesURL, options: .atomic)
        reloadRulesIfChanged(force: true)
    }

    var spotlightEnabled: Bool {
        get { rules.spotlight.enabled }
        set {
            var r = rules
            r.spotlight.enabled = newValue
            try? saveRules(r)
        }
    }

    // MARK: Claude API-Schlüssel (im Schlüsselbund)

    var claudeAPIKey: String? {
        get { Keychain.get("anthropic-api-key") }
        set { objectWillChange.send(); Keychain.set(newValue, account: "anthropic-api-key") }
    }

    // MARK: Autostart

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("AttachBar: Autostart konnte nicht geändert werden: %@", error.localizedDescription)
            }
        }
    }

    var folders: FolderSet { FolderSet.standard(pinned: pinnedFolder) }
}
