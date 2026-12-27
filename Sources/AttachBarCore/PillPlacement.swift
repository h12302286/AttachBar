import CoreGraphics

/// Wo die Diktat-Leiste steht: als Anteil der Bildschirmfläche gemerkt, damit es auf jedem Bildschirm passt.
public enum PillPlacement {
    public static let standard = CGPoint(x: 0.5, y: 0.02)

    /// Rahmen des Fensters. `spot`: Mitte der Leiste waagerecht und ihre Unterkante, je 0 bis 1.
    public static func frame(size: CGSize, visible v: CGRect, spot: CGPoint) -> CGRect {
        let x = v.minX + spot.x * v.width - size.width / 2, y = v.minY + spot.y * v.height
        return CGRect(x: min(max(x, v.minX), v.maxX - size.width), y: min(max(y, v.minY), v.maxY - size.height), width: size.width, height: size.height)
    }

    /// Umkehrung von `frame`: welche Stelle zu einem gezogenen Fenster gehört.
    public static func spot(frame f: CGRect, visible v: CGRect) -> CGPoint {
        guard v.width > 0, v.height > 0 else { return standard }
        return CGPoint(x: min(max((f.midX - v.minX) / v.width, 0), 1), y: min(max((f.minY - v.minY) / v.height, 0), 0.97))
    }

    /// Panel unter einem Symbol der Menüleiste: mittig darunter, immer ganz auf dem Bildschirm.
    public static func below(_ icon: CGRect, size: CGSize, visible v: CGRect, gap: CGFloat = 6) -> CGRect {
        let top = min(icon.minY, v.maxY) - gap
        return CGRect(x: min(max(icon.midX - size.width / 2, v.minX + 8), v.maxX - size.width - 8), y: max(top - size.height, v.minY), width: size.width, height: size.height)
    }
}
