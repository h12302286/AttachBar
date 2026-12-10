import AppKit
import CoreGraphics

/// Fängt NUR während das Panel sichtbar ist ↑ ↓ ⇥ esc ab (ohne Modifier).
/// Alle anderen Tasten, insbesondere Enter/Return, werden unverändert durchgereicht.
/// Es wird nichts gespeichert; der Tap ist außerhalb des Panels komplett abgeschaltet.
final class KeyInterceptor {
    enum Key: Hashable { case up, down, confirm, cancel, pick(Int), wordRight, enter }

    /// Welche Tasten diese Instanz abfängt. Der Assistent nimmt nur ⇥, esc und ⌥1 bis ⌥3,
    /// damit Pfeiltasten beim Schreiben in anderen Apps nie verschluckt werden.
    var allowed: Set<Key> = [.up, .down, .confirm, .cancel]

    /// Markiert eigene synthetische Events (⌘V), damit sie nie abgefangen werden.
    static let syntheticMarker: Int64 = 0x4154_4252

    var handler: ((Key) -> Void)?
    fileprivate var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isRunning: Bool { tap != nil }

    func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: keyTapCallback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            NSLog("AttachBar: Event-Tap konnte nicht erstellt werden (Bedienungshilfen-Recht?)")
            return
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func stop() {
        guard let t = tap else { return }
        CGEvent.tapEnable(tap: t, enable: false)
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        CFMachPortInvalidate(t)
        tap = nil
        source = nil
    }

    static func key(for keyCode: Int64) -> Key? {
        switch keyCode {
        case 126: return .up       // ↑
        case 125: return .down     // ↓
        case 48:  return .confirm  // ⇥ Tab
        case 53:  return .cancel   // esc
        // ↩ Return / Enter: nur abgefangen, wenn `.enter` erlaubt ist, und das ist es ausschließlich, solange die
        // Antwortkarte bei leerem Chatfeld offen ist. Sonst gehen sie immer durch (senden in Claude, WhatsApp …).
        case 36, 76: return .enter
        default:  return nil
        }
    }
}

private func keyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                            refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let me = Unmanaged<KeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown,
          event.getIntegerValueField(.eventSourceUserData) != KeyInterceptor.syntheticMarker else {
        return Unmanaged.passUnretained(event)
    }
    // Pfeiltasten tragen NumPad/Fn-Flags; nur echte Modifier zählen.
    let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    var key: KeyInterceptor.Key?
    if modifiers.isEmpty {
        key = KeyInterceptor.key(for: code)
    } else if modifiers == .maskAlternate {
        switch code {   // ⌥1, ⌥2, ⌥3 (Zifferntasten der oberen Reihe), ⌥→
        case 124: key = .wordRight
        case 18: key = .pick(0)
        case 19: key = .pick(1)
        case 20: key = .pick(2)
        default: key = nil
        }
    }
    guard let key, me.allowed.contains(key) else {
        return Unmanaged.passUnretained(event)
    }
    DispatchQueue.main.async { me.handler?(key) }
    return nil   // Taste verschlucken
}
