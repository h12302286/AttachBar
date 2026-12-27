import AppKit
import SwiftUI

/// Der gemeinsame Look aller Fenster: tiefes Violett statt Grau (dunkel), warmes Lavendelweiß (hell).
/// Alles sind feste Farben und Verläufe, nichts bewegt sich im Leerlauf.
enum Look {
    static func dynamic(_ light: (Double, Double, Double), _ dark: (Double, Double, Double)) -> NSColor {
        NSColor(name: nil) { a in
            let c = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        }
    }

    static let baseNS = dynamic((0.984, 0.978, 1.0), (0.078, 0.066, 0.137))
    static let base = Color(nsColor: baseNS)
    static let side = Color(nsColor: dynamic((0.945, 0.930, 0.992), (0.108, 0.088, 0.190)))
    /// Textfelder und Schreibflächen
    static let field = Color(nsColor: dynamic((1, 1, 1), (0.125, 0.106, 0.210)))
    /// Grundton für Flächen, Kanten und Hover (immer mit `.opacity`), ersetzt neutrales Grau
    static let tint = Color(nsColor: dynamic((0.34, 0.20, 0.78), (0.80, 0.74, 1.0)))

    /// Leise Zusatzangaben (Quellen, Zeiten), noch gut lesbar
    static let faint = Color(nsColor: dynamic((0.47, 0.43, 0.60), (0.58, 0.54, 0.74)))
    /// Trennlinie zwischen Seitenleiste und Inhalt
    static let line = Color(nsColor: dynamic((0.87, 0.84, 0.95), (0.18, 0.155, 0.29)))

    static let violet = Color(red: 0.51, green: 0.34, blue: 0.96)
    static let blue = Color(red: 0.31, green: 0.44, blue: 0.97)
    static let pink = Color(red: 0.89, green: 0.33, blue: 0.62)
    static let orange = Color(red: 0.96, green: 0.52, blue: 0.27)
    static let teal = Color(red: 0.13, green: 0.62, blue: 0.68)
    /// Violett als Schrift: hell genug auf dunklem, dunkel genug auf hellem Grund
    static let violetText = Color(nsColor: dynamic((0.43, 0.25, 0.88), (0.76, 0.67, 1.0)))
    static let blueText = Color(nsColor: dynamic((0.20, 0.34, 0.88), (0.62, 0.71, 1.0)))

    /// Flächen mit weißer Schrift
    static let accent = LinearGradient(colors: [violet, blue], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Symbole und Kanten direkt auf dem Fenstergrund
    static let shine = LinearGradient(colors: [violetText, blueText], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Fenstergrund mit weichem Farbschein in den Ecken.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme
    var side = false

    var body: some View {
        let k = scheme == .dark ? 1.0 : 0.5
        ZStack {
            side ? Look.side : Look.base
            if side {
                RadialGradient(colors: [Look.violet.opacity(0.26 * k), .clear], center: .topLeading, startRadius: 0, endRadius: 420)
                RadialGradient(colors: [Look.pink.opacity(0.10 * k), .clear], center: .bottomLeading, startRadius: 0, endRadius: 380)
            } else {
                RadialGradient(colors: [Look.pink.opacity(0.15 * k), .clear], center: .topTrailing, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [Look.violet.opacity(0.20 * k), .clear], center: UnitPoint(x: 0.35, y: 0), startRadius: 0, endRadius: 560)
                RadialGradient(colors: [Look.blue.opacity(0.13 * k), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 560)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Karte auf dem Fenstergrund.
struct CardSurface: View {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(scheme == .dark ? Look.tint.opacity(0.07) : Color.white.opacity(0.85))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Look.tint.opacity(0.20), Look.tint.opacity(0.07)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }
}

/// Farbiges Symbol in einer abgerundeten Kachel.
struct IconTile: View {
    let symbol: String
    var color: Color = Look.violet
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(color.gradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white))
            .accessibilityHidden(true)
    }
}

/// Hauptknopf: Verlauf mit weißer Schrift.
struct AccentButton: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        c.label.lineLimit(1)
            .font(.system(size: large ? 13.5 : 12.5, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, large ? 18 : 13).padding(.vertical, large ? 9 : 6)
            .background(Capsule().fill(Look.accent))
            .brightness(c.isPressed ? -0.08 : 0)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

/// Nebenknopf: violett getönt.
struct SoftButton: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        c.label.lineLimit(1)
            .font(.system(size: large ? 13.5 : 12.5, weight: .medium))
            .foregroundStyle(c.role == .destructive ? AnyShapeStyle(Look.pink) : AnyShapeStyle(.primary))
            .padding(.horizontal, large ? 16 : 11).padding(.vertical, large ? 9 : 6)
            .background(Capsule().fill(Look.tint.opacity(c.isPressed ? 0.26 : 0.16)))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

/// Umschalter zwischen den zwei Bereichen eines Fensters, zugleich dessen Überschrift.
struct SectionTabs<Tag: Hashable>: View {
    struct Item: Identifiable {
        let tag: Tag
        let title: String, detail: String, symbol: String
        let color: Color
        var id: Tag { tag }
    }

    @Binding var selection: Tag
    let items: [Item]
    @Namespace private var space
    @State private var hovered: Tag?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(items) { item in
                let on = selection == item.tag
                Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { selection = item.tag } } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: item.symbol).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white).frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(item.color.gradient)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.system(size: 16, weight: .bold, design: .rounded))
                            Text(item.detail).font(.system(size: 11, weight: .medium)).opacity(on ? 0.88 : 0.6).lineLimit(1)
                        }
                    }
                    .foregroundStyle(on ? Color.white : Color.primary)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                        shape.fill(Look.tint.opacity(hovered == item.tag ? 0.13 : 0.07)).overlay(shape.strokeBorder(Look.tint.opacity(0.10), lineWidth: 1))
                        if on {
                            shape.fill(Look.accent).overlay(shape.strokeBorder(.white.opacity(0.20), lineWidth: 1))
                                .shadow(color: Look.violet.opacity(0.35), radius: 10, y: 4)
                                .matchedGeometryEffect(id: "tab", in: space)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .onHover { h in hovered = h ? item.tag : (hovered == item.tag ? nil : hovered) }
            }
        }
    }
}

/// Violetter Ton über dem Milchglas der schwebenden Karten: dunkel tief, hell nur ein Hauch. Lässt Klicks durch.
final class ToneView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (dark ? NSColor(srgbRed: 0.13, green: 0.09, blue: 0.27, alpha: 0.55) : NSColor(srgbRed: 0.55, green: 0.42, blue: 1, alpha: 0.08)).cgColor
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
