import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Ein Tastenkürzel: Carbon-Tastencode, Carbon-Modifier und die angezeigte Taste.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var mods: UInt32
    var key: String

    var label: String {
        var s = ""
        if mods & UInt32(controlKey) != 0 { s += "⌃" }
        if mods & UInt32(optionKey) != 0 { s += "⌥" }
        if mods & UInt32(shiftKey) != 0 { s += "⇧" }
        if mods & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + key
    }

    private static let named: [UInt16: String] = [
        UInt16(kVK_Space): "Space", UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥",
        UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→", UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5",
        UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10",
        UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
    ]

    /// Aus einem Tastendruck. Nil, wenn es kein brauchbares globales Kürzel ist (z. B. nur ein Buchstabe).
    static func from(_ e: NSEvent) -> Shortcut? {
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if f.contains(.command) { mods |= UInt32(cmdKey) }
        if f.contains(.option) { mods |= UInt32(optionKey) }
        if f.contains(.control) { mods |= UInt32(controlKey) }
        if f.contains(.shift) { mods |= UInt32(shiftKey) }
        let isF = (named[e.keyCode] ?? "").hasPrefix("F")
        // Ohne ⌘, ⌥ oder ⌃ würde das Kürzel normales Tippen stören (Funktionstasten ausgenommen)
        guard isF || mods & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        let key = named[e.keyCode] ?? (e.charactersIgnoringModifiers ?? "").uppercased()
        guard !key.isEmpty, !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return Shortcut(keyCode: UInt32(e.keyCode), mods: mods, key: key)
    }
}

/// Werkzeuge mit eigenem Kürzel. Die Zahl ist die Carbon-Hotkey-ID.
enum ShortcutTool: String, CaseIterable, Identifiable {
    case inbox, meetings, notes, picker, translate, rewrite, dictate
    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: "Message Center"
        case .meetings: "Meeting prep"
        case .notes: "Meeting notes"
        case .dictate: "Dictate hands-free"
        case .picker: "Quick picker"
        case .translate: "Translate selection"
        case .rewrite: "Improve selection"
        }
    }
    var symbol: String {
        switch self {
        case .inbox: "tray.full"
        case .meetings: "calendar.badge.clock"
        case .notes: "waveform"
        case .dictate: "mic"
        case .picker: "magnifyingglass"
        case .translate: "character.bubble"
        case .rewrite: "wand.and.stars"
        }
    }
    var hotKeyID: UInt32 {
        switch self {
        case .picker: 1
        case .inbox: 2
        case .translate: 3
        case .rewrite: 4
        case .meetings: 5
        case .notes: 6
        case .dictate: 7
        }
    }
    var defaultShortcut: Shortcut? {
        switch self {
        case .inbox: return Shortcut(keyCode: UInt32(kVK_ANSI_M), mods: UInt32(optionKey | cmdKey), key: "M")
        case .notes: return Shortcut(keyCode: UInt32(kVK_ANSI_N), mods: UInt32(controlKey | optionKey), key: "N")
        case .dictate: return nil
        case .meetings: return Shortcut(keyCode: UInt32(kVK_ANSI_K), mods: UInt32(optionKey | cmdKey), key: "K")
        case .picker:
            // Bisherige Auswahl aus den Einstellungen übernehmen
            let p = HotKeyPreset.find(UserDefaults.standard.string(forKey: "pickerHotkey") ?? HotKeyPreset.default.id)
            return Shortcut(keyCode: p.keyCode, mods: p.modifiers, key: p.keyCode == UInt32(kVK_Space) ? "Space" : "A")
        case .translate: return Shortcut(keyCode: UInt32(kVK_ANSI_T), mods: UInt32(optionKey), key: "T")
        case .rewrite: return Shortcut(keyCode: UInt32(kVK_ANSI_R), mods: UInt32(optionKey), key: "R")
        }
    }
}

/// Kürzel je Werkzeug, frei wählbar (Klick auf das Kürzel, dann die neuen Tasten drücken).
@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    @Published private(set) var keys: [ShortcutTool: Shortcut] = [:]
    /// Werkzeug, dessen Kürzel gerade aufgenommen wird (alle Kürzel sind solange aus).
    @Published private(set) var recording: ShortcutTool?
    /// Kürzel, die eine andere App schon belegt.
    @Published var errors: [ShortcutTool: String] = [:]
    /// Wird nach jeder Änderung aufgerufen (AppDelegate registriert dann neu).
    var onChange: () -> Void = {}

    private var monitor: Any?
    private let defaults = UserDefaults.standard

    private init() {
        for t in ShortcutTool.allCases {
            if let d = defaults.data(forKey: "shortcut.\(t.rawValue)") {
                if let s = try? JSONDecoder().decode(Shortcut.self, from: d) { keys[t] = s }
            } else if defaults.bool(forKey: "shortcut.\(t.rawValue).off") {
                continue
            } else if let s = t.defaultShortcut {
                keys[t] = s
            }
        }
    }

    func label(_ t: ShortcutTool) -> String { keys[t]?.label ?? "" }

    func set(_ t: ShortcutTool, _ s: Shortcut?) {
        if let s {
            // Dasselbe Kürzel kann nur ein Werkzeug haben
            for other in ShortcutTool.allCases where other != t && keys[other] == s { store(other, nil) }
        }
        store(t, s)
        onChange()
    }

    private func store(_ t: ShortcutTool, _ s: Shortcut?) {
        keys[t] = s
        errors[t] = nil
        if let s, let d = try? JSONEncoder().encode(s) {
            defaults.set(d, forKey: "shortcut.\(t.rawValue)")
            defaults.removeObject(forKey: "shortcut.\(t.rawValue).off")
        } else {
            defaults.removeObject(forKey: "shortcut.\(t.rawValue)")
            defaults.set(true, forKey: "shortcut.\(t.rawValue).off")
        }
    }

    func resetAll() {
        for t in ShortcutTool.allCases {
            defaults.removeObject(forKey: "shortcut.\(t.rawValue)")
            defaults.removeObject(forKey: "shortcut.\(t.rawValue).off")
            keys[t] = t.defaultShortcut
            errors[t] = nil
        }
        onChange()
    }

    /// Aufnahme starten: der nächste Tastendruck wird das Kürzel. esc bricht ab, ⌫ entfernt das Kürzel.
    func record(_ t: ShortcutTool) {
        if recording == t { stopRecording(); return }
        stopRecording()
        recording = t
        onChange()   // laufende Kürzel aus, damit sie die Aufnahme nicht abfangen
        // Im Menüleisten-Panel kommen die Tasten schon an, ohne dass AttachBar nach vorne muss
        if !NSApp.windows.contains(where: { $0.isKeyWindow }) { AppWindows.shared.quiet(); NSApp.activate(ignoringOtherApps: true) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let code = Int(e.keyCode)
            let s = Shortcut.from(e)
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let tool = self.recording else { return false }
                switch code {
                case kVK_Escape:
                    self.stopRecording()
                case kVK_Delete, kVK_ForwardDelete:
                    self.stopRecording(); self.set(tool, nil)
                default:
                    guard let s else { NSSound.beep(); return true }
                    self.stopRecording(); self.set(tool, s)
                }
                return true
            }
            return handled ? nil : e
        }
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording != nil else { return }
        recording = nil
        onChange()
    }
}

/// Anklickbares Kürzel-Feld: zeigt das Kürzel, nimmt per Klick ein neues auf.
struct ShortcutField: View {
    let tool: ShortcutTool
    @ObservedObject var store = ShortcutStore.shared
    var compact = false
    @State private var hover = false

    var body: some View {
        let rec = store.recording == tool
        let label = store.label(tool)
        Button { store.record(tool) } label: {
            HStack(spacing: 4) {
                if rec {
                    Circle().fill(Color.red).frame(width: 6, height: 6)
                    Text("Type keys…")
                } else if label.isEmpty {
                    Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                    Text(compact ? "Set" : "Set shortcut")
                } else {
                    Text(label)
                    if hover { Image(systemName: "pencil").font(.system(size: 9, weight: .semibold)) }
                }
            }
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(rec ? Color.primary : store.errors[tool] != nil ? Color.orange : Color.secondary)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Look.tint.opacity(rec ? 0.12 : hover ? 0.12 : 0.07)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(rec ? Look.violet : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(store.errors[tool] ?? (rec ? "Press the new shortcut. esc cancels, ⌫ removes it."
                                         : "Click to change the shortcut"))
    }
}
