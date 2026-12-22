import CoreGraphics

/// Wohin ein kleines Fenster an einer Markierung kommt (Bildschirmkoordinaten, Ursprung unten links):
/// unter die Markierung, sonst darüber, sonst rechts daneben, und immer ganz im sichtbaren Bereich.
public enum PanelPlacement {
    public static func frame(size: CGSize, anchor: CGRect, visible v: CGRect, margin: CGFloat = 4) -> CGRect {
        var o = CGPoint(x: anchor.minX - 14, y: anchor.minY - size.height + 6)        // unter der Markierung
        if o.y < v.minY + margin { o.y = anchor.maxY - 6 }                             // sonst darüber
        if o.y + size.height > v.maxY - margin {                                       // passt beides nicht: daneben
            o = CGPoint(x: anchor.maxX + margin, y: v.maxY - size.height - margin)
            if o.x + size.width > v.maxX - margin { o.x = v.maxX - size.width - margin }
        }
        o.x = min(max(v.minX + margin, o.x), v.maxX - size.width - margin)
        // Höher als der Bildschirm: oben bündig, damit Überschrift und verbesserte Fassung sichtbar bleiben
        o.y = max(min(v.maxY - size.height - margin, o.y), min(v.minY + margin, v.maxY - size.height - margin))
        return CGRect(origin: o, size: size)
    }
}
