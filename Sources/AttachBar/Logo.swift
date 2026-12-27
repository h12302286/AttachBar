import AppKit
import SwiftUI

/// Das Logo: eine Büroklammer ("Attach") hält eine leuchtende Leiste ("Bar"). Die farbige Fassung ist das App-Icon
/// (gezeichnet von scripts/make-icon.swift), für die Menüleiste gibt es sie einfarbig.
struct AppLogo: View {
    var size: CGFloat = 16
    var body: some View {
        Image(nsImage: Self.icon).resizable().interpolation(.high).frame(width: size, height: size)
            // Das Icon hat rundum einen Rand für den Schatten
            .scaleEffect(1.2).accessibilityHidden(true)
    }

    @MainActor private static let icon: NSImage = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        ?? NSApp.applicationIconImage
}

enum MenuBarLogo {
    /// Der Draht der Klammer, aufrecht um 0/0, im 1024er-Raster (gleiche Form wie in scripts/make-icon.swift).
    static var clip: CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -128, y: 120))
        p.addLine(to: CGPoint(x: -128, y: -140))
        p.addArc(center: CGPoint(x: 0, y: -140), radius: 128, startAngle: .pi, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: 128, y: 175))
        p.addArc(center: CGPoint(x: 37, y: 175), radius: 91, startAngle: 0, endAngle: .pi, clockwise: false)
        p.addLine(to: CGPoint(x: -54, y: -115))
        p.addArc(center: CGPoint(x: 0, y: -115), radius: 54, startAngle: .pi, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: 54, y: 120))
        return p
    }

    /// Einfarbig, passt sich heller und dunkler Menüleiste an. Pausiert: ohne Leiste.
    static func image(paused: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { rect in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.translateBy(x: rect.midX, y: rect.midY)
            c.scaleBy(x: 0.0305, y: 0.0305)
            c.setLineCap(.round)
            c.setLineWidth(44)
            c.setStrokeColor(.black)
            c.addPath(clip)
            c.strokePath()
            if !paused {
                // Leiste links und rechts der Klammer, mit einer Lücke zum Draht
                c.setFillColor(.black)
                for x in [-300.0, 190.0] {
                    c.addPath(CGPath(roundedRect: CGRect(x: x, y: -62, width: 110, height: 100), cornerWidth: 46, cornerHeight: 46, transform: nil))
                }
                c.fillPath()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "AttachBar"
        return img
    }
}
