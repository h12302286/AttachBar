// Draws the AttachBar icon: a paperclip ("Attach") holding a glowing bar ("Bar").
// Usage: swift scripts/make-icon.swift   (writes Resources/AppIcon.icns and docs/logo.png)
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
func gradient(_ c: [CGColor]) -> CGGradient { CGGradient(colorsSpace: space, colors: c as CFArray, locations: nil)! }

/// The wire of the clip, upright and centered on 0/0, in a 1024 grid. Same shape as `MenuBarLogo.clip` in the app.
func clip() -> CGPath {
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

func draw(_ size: Int) -> CGImage {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let small = size <= 32
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(size) / 1024), blur: 24 * CGFloat(size) / 1024, color: color(0, 0, 0, 0.35))
    c.addPath(shape); c.setFillColor(color(0.15, 0.10, 0.24)); c.fillPath()
    c.restoreGState()
    c.addPath(shape); c.clip()
    c.drawLinearGradient(gradient([color(0.33, 0.22, 0.55), color(0.13, 0.08, 0.22)]), start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawRadialGradient(gradient([color(0.96, 0.55, 0.80, 0.45), color(0.74, 0.51, 0.95, 0)]), startCenter: CGPoint(x: 512, y: 500), startRadius: 0,
                         endCenter: CGPoint(x: 512, y: 500), endRadius: 430, options: [])

    let wire: CGFloat = small ? 62 : 48
    let bar = CGRect(x: 212, y: 424, width: 600, height: small ? 176 : 152)
    let barPath = CGPath(roundedRect: bar, cornerWidth: bar.height / 2, cornerHeight: bar.height / 2, transform: nil)
    func strokeClip() {
        c.saveGState()
        c.translateBy(x: 512, y: 500)
        c.scaleBy(x: 1.12, y: 1.12)
        c.addPath(clip()); c.setLineWidth(wire); c.setLineCap(.round); c.setLineJoin(.round)
        c.setStrokeColor(color(1, 1, 1)); c.strokePath()
        c.restoreGState()
    }
    strokeClip()
    // The bar, with its glow, lies over the wire …
    c.saveGState()
    c.setShadow(offset: .zero, blur: 60 * CGFloat(size) / 1024, color: color(1, 0.55, 0.70, 0.9))
    c.addPath(barPath); c.setFillColor(color(0.96, 0.6, 0.8)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(barPath); c.clip()
    c.drawLinearGradient(gradient([color(0.55, 0.62, 1), color(0.80, 0.52, 0.96), color(1, 0.45, 0.58), color(1, 0.73, 0.44)]),
                         start: CGPoint(x: bar.minX, y: 0), end: CGPoint(x: bar.maxX, y: 0), options: [])
    c.restoreGState()
    // … except the two outer wires, which hold it from the front
    c.saveGState()
    c.clip(to: [CGRect(x: 512 - 128 * 1.12 - wire, y: 380, width: wire * 1.55, height: 260), CGRect(x: 512 + 128 * 1.12 - wire * 0.6, y: 380, width: wire * 1.7, height: 260)])
    strokeClip()
    c.restoreGState()
    return c.makeImage()!
}

func write(_ image: CGImage, _ url: URL) throws { try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url) }

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AttachBar-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    try write(draw(s), set.appendingPathComponent("icon_\(s)x\(s).png"))
    try write(draw(s * 2), set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
try write(draw(512), root.appendingPathComponent("docs/logo.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try p.run(); p.waitUntilExit()
try FileManager.default.removeItem(at: set)
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
