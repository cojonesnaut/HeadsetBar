// Renders the two glass layers of HeadsetBar's Icon Composer document:
//   Ring.png     — an RGB spectrum ring (the headset's lighting)
//   Headset.png  — a white headphones glyph
// Usage: swift Icon/render_layers.swift Icon/AppIcon.icon/Assets
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Icon/AppIcon.icon/Assets")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let size = 1024

func render(_ name: String, draw: (CGContext) -> Void) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(name))
    print("wrote \(name)")
}

let center = CGPoint(x: size / 2, y: size / 2)

// Ring: conic RGB gradient clipped to an annulus.
render("Ring.png") { ctx in
    let outer: CGFloat = 400, inner: CGFloat = 330
    let ring = CGMutablePath()
    ring.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
    ring.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
    ctx.addPath(ring)
    ctx.clip(using: .evenOdd)
    // Spectrum around the ring, drawn as thin wedges (slightly overlapping to avoid seams).
    let steps = 720
    for i in 0..<steps {
        let a0 = CGFloat(i) / CGFloat(steps) * 2 * .pi + .pi / 2
        let a1 = CGFloat(i + 1) / CGFloat(steps) * 2 * .pi + .pi / 2 + 0.004
        let wedge = CGMutablePath()
        wedge.move(to: center)
        wedge.addArc(center: center, radius: outer + 2, startAngle: a0, endAngle: a1, clockwise: false)
        wedge.closeSubpath()
        ctx.setFillColor(NSColor(hue: CGFloat(i) / CGFloat(steps), saturation: 0.85, brightness: 1, alpha: 1).cgColor)
        ctx.addPath(wedge)
        ctx.fillPath()
    }
}

// Headset: SF Symbol "headphones", white, centred inside the ring.
render("Headset.png") { ctx in
    let config = NSImage.SymbolConfiguration(pointSize: 400, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    let symbol = NSImage(systemSymbolName: "headphones", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    var rect = CGRect(origin: .zero, size: symbol.size)
    let scale = 470 / max(rect.width, rect.height)
    rect.size = CGSize(width: rect.width * scale, height: rect.height * scale)
    rect.origin = CGPoint(x: center.x - rect.width / 2, y: center.y - rect.height / 2)
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    symbol.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
}
