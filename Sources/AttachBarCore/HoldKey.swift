import Foundation

/// Diktiertaste: halten zum Sprechen, zweimal tippen für freihändig, noch einmal drücken beendet. Eine andere Taste
/// oder ein Klick beim Halten heißt, dass die Taste gerade für ein Kürzel (⌘C) gebraucht wird: dann nichts aufnehmen.
public struct HoldKey: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case none, arm, start(handsFree: Bool), stop, cancel }
    enum State: Equatable, Sendable { case idle, pressed, holding, tapped(Double), latched, ending }
    var state = State.idle

    /// So lange halten, bis die Aufnahme beginnt (kürzer ist ein Tippen).
    public static let holdDelay = 0.18
    static let doubleTap = 0.4

    public init() {}
    public var isIdle: Bool { if case .tapped = state { return true }; return state == .idle }

    public mutating func press(at t: Double) -> Action {
        switch state {
        case .tapped(let last) where t - last < Self.doubleTap: state = .latched; return .start(handsFree: true)
        case .latched: state = .ending; return .stop
        default: state = .pressed; return .arm
        }
    }

    /// Nach `holdDelay`, wenn die Taste noch gedrückt ist.
    public mutating func armed() -> Action {
        guard state == .pressed else { return .none }
        state = .holding
        return .start(handsFree: false)
    }

    public mutating func release(at t: Double) -> Action {
        switch state {
        case .pressed: state = .tapped(t); return .none
        case .holding: state = .idle; return .stop
        case .ending: state = .idle; return .none
        default: return .none
        }
    }

    public mutating func otherKey() -> Action {
        switch state {
        case .pressed, .tapped: state = .idle; return .none
        case .holding: state = .idle; return .cancel
        default: return .none
        }
    }

    /// Von außen beendet (esc, Knopf, Zeitgrenze) oder begonnen (Kürzel).
    public mutating func reset(latched: Bool = false) { state = latched ? .latched : .idle }
}
