import Foundation

/// Mehrfachauswahl in der Schnellauswahl: geordnete Liste markierter Einträge, ohne Doppelte.
/// Die Reihenfolge ist die, in der markiert wurde; so kommen die Dateien auch an.
public struct MarkList<ID: Hashable & Sendable>: Sendable, Equatable {
    public private(set) var ids: [ID] = []

    public init(_ ids: [ID] = []) { add(ids) }

    public var isEmpty: Bool { ids.isEmpty }
    public var count: Int { ids.count }
    public func contains(_ id: ID) -> Bool { ids.contains(id) }

    /// ⌘-Klick: an oder aus.
    public mutating func toggle(_ id: ID) {
        if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) }
    }

    public mutating func add(_ new: [ID]) {
        for id in new where !ids.contains(id) { ids.append(id) }
    }

    public mutating func remove(_ id: ID) { ids.removeAll { $0 == id } }
    public mutating func clear() { ids = [] }

    /// ⇧-Klick: alle Einträge zwischen `anchor` und `target` (beide eingeschlossen), in Listenreihenfolge.
    public static func range(in list: [ID], from anchor: ID?, to target: ID) -> [ID] {
        guard let b = list.firstIndex(of: target) else { return [] }
        let a = anchor.flatMap { list.firstIndex(of: $0) } ?? b
        return Array(list[min(a, b)...max(a, b)])
    }

    /// ⇧↑ / ⇧↓: den aktuellen Eintrag markieren, eins weitergehen und den neuen auch markieren.
    /// Zurück über schon markierte Einträge hebt die Markierung des verlassenen Eintrags auf (wie im Finder).
    /// Gibt den neuen aktuellen Eintrag zurück.
    public mutating func extend(in list: [ID], from current: ID?, by delta: Int) -> ID? {
        guard !list.isEmpty else { return nil }
        let i = current.flatMap { list.firstIndex(of: $0) } ?? 0
        let j = max(0, min(list.count - 1, i + delta))
        guard j != i else { add([list[i]]); return list[i] }
        if contains(list[j]), contains(list[i]), ids.last == list[i] {
            remove(list[i])                         // Richtung umgekehrt: verkleinern
        } else {
            add([list[i]])
        }
        add([list[j]])
        return list[j]
    }
}
