// Draws the CalmGram app icon. Usage: swiftc scripts/make-icon.swift -o /tmp/mi && /tmp/mi CalmGram/Assets.xcassets/AppIcon.appiconset
import AppKit
import CoreGraphics

// Original CalmGram icon: a sun setting on a calm horizon, in soft dusk colors.
func render(_ name: String, bg: [NSColor]?, leaf: NSColor, vein: NSColor, glow: Bool) {
    let s: CGFloat = 1024
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: Int(s), height: Int(s), bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if let bg {
        let g = CGGradient(colorsSpace: cs, colors: bg.map { $0.cgColor } as CFArray, locations: bg.count == 3 ? [0, 0.5, 1] : [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    } else {
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
    }
    if glow {
        let g = CGGradient(colorsSpace: cs, colors: [NSColor(white: 1, alpha: 0.22).cgColor, NSColor(white: 1, alpha: 0).cgColor] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: s/2, y: s*0.56), startRadius: 0,
                               endCenter: CGPoint(x: s/2, y: s*0.56), endRadius: s*0.48, options: [])
    }
    // A sun setting on a calm horizon: the day is done, nothing more to scroll.
    ctx.setFillColor(leaf.cgColor)
    let cx = s/2, horizon = s*0.47, r: CGFloat = 250
    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: horizon + 26, width: s, height: s))
    ctx.fillEllipse(in: CGRect(x: cx - r, y: horizon + 26 - r, width: 2*r, height: 2*r))
    ctx.restoreGState()
    ctx.setStrokeColor(leaf.cgColor); ctx.setLineCap(.round)
    for (k, (w, lw)) in [(560.0, 34.0), (380.0, 30.0), (200.0, 26.0)].enumerated() {
        let y = horizon - CGFloat(k) * 78
        ctx.setLineWidth(CGFloat(lw))
        ctx.move(to: CGPoint(x: cx - CGFloat(w)/2, y: y)); ctx.addLine(to: CGPoint(x: cx + CGFloat(w)/2, y: y)); ctx.strokePath()
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/" + name))
}
func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: a)
}
render("icon-light.png", bg: [c(0xFFD9B0), c(0xF3A0A8), c(0xB7A4E6)], leaf: .white, vein: c(0xE9A3B4), glow: true)
render("icon-dark.png", bg: [c(0x3A2342), c(0x1C1426), c(0x120E1A)], leaf: c(0xF6B8C2), vein: c(0x2A1C33), glow: false)
render("icon-tinted.png", bg: nil, leaf: NSColor(white: 0.95, alpha: 1), vein: .black, glow: false)
