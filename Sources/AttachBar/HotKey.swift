import Carbon.HIToolbox

/// Globaler Hotkey über die Carbon-API (braucht kein zusätzliches Recht und liest keine anderen Tasten).
final class HotKey {
    nonisolated(unsafe) private static var actions: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var handler: EventHandlerRef?
    private var ref: EventHotKeyRef?
    private let id: UInt32

    /// Standard: ⌥ Leertaste. `id` trennt mehrere Kürzel (1: Schnellauswahl, 2: Nachrichten-Zentrale).
    init?(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(optionKey), id: UInt32 = 1, action: @escaping () -> Void) {
        self.id = id
        HotKey.actions[id] = action
        if HotKey.handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let which = hk.id
                DispatchQueue.main.async { HotKey.actions[which]?() }
                return noErr
            }, 1, &spec, nil, &HotKey.handler)
        }
        let hkID = EventHotKeyID(signature: OSType(0x4154_4252), id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { HotKey.actions[id] = nil; return nil }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
    }
}

/// Wählbare Tastenkürzel für die Schnellauswahl.
struct HotKeyPreset: Identifiable, Hashable {
    let id: String
    let label: String
    let keyCode: UInt32
    let modifiers: UInt32

    static let all: [HotKeyPreset] = [
        HotKeyPreset(id: "opt-space", label: "⌥ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        HotKeyPreset(id: "ctrl-opt-space", label: "⌃⌥ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | controlKey)),
        HotKeyPreset(id: "shift-cmd-space", label: "⇧⌘ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey)),
        HotKeyPreset(id: "ctrl-opt-a", label: "⌃⌥ A", keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey | controlKey)),
    ]
    static let `default` = all[0]
    static func find(_ id: String) -> HotKeyPreset { all.first { $0.id == id } ?? .default }
}
