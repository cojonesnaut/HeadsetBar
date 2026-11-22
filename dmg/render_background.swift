// Renders the DMG window background (640×400 pt) at 1x and 2x.
// Usage: swift dmg/render_background.swift <out-dir>   → background.png, background@2x.png
// Layout must match make-dmg.sh: app icon centered at (170, 190), Applications at (470, 190).
// The mid-tone gradient keeps Finder's icon labels readable in both light (black) and dark (white) mode.
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
let W: CGFloat = 640, H: CGFloat = 400

func render(scale: CGFloat, to name: String) {
    let ctx = CGContext(data: nil, width: Int(W * scale), height: Int(H * scale), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    // Flip so y grows downward, like Finder's window coordinates.
    ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)

    // Background: lavender-gray gradient with a soft glow behind the icons.
    let rgb = { (r: CGFloat, g: CGFloat, b: CGFloat) in CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
    let bg = CGGradient(colorsSpace: nil, colors: [rgb(150, 140, 172), rgb(112, 104, 134)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: .zero, end: CGPoint(x: 0, y: H), options: [])
    let glow = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: 0.18), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
    for x in [170.0, 470.0] {
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: x, y: 190), startRadius: 0,
                               endCenter: CGPoint(x: x, y: 190), endRadius: 120, options: [])
    }

    func text(_ s: String, _ font: NSFont, _ color: NSColor, centerY: CGFloat) {
        let attr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        let size = attr.size()
        attr.draw(at: CGPoint(x: (W - size.width) / 2, y: centerY - size.height / 2))
    }

    // Title
    text("Drag HeadsetBar into Applications", .systemFont(ofSize: 20, weight: .semibold), .white, centerY: 52)

    // Arrow between the two icons
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: CGColor(gray: 0, alpha: 0.25))
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.92))
    ctx.setLineWidth(9); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    let y: CGFloat = 190, x0: CGFloat = 262, x1: CGFloat = 378
    ctx.move(to: CGPoint(x: x0, y: y)); ctx.addLine(to: CGPoint(x: x1, y: y))
    ctx.move(to: CGPoint(x: x1 - 24, y: y - 24)); ctx.addLine(to: CGPoint(x: x1, y: y)); ctx.addLine(to: CGPoint(x: x1 - 24, y: y + 24))
    ctx.strokePath()
    ctx.restoreGState()

    // First-launch hint (the app isn't notarized)
    text("Before the first launch, run in Terminal:", .systemFont(ofSize: 12, weight: .medium),
         NSColor.white.withAlphaComponent(0.85), centerY: 322)
    let cmd = NSAttributedString(string: "xattr -dr com.apple.quarantine /Applications/HeadsetBar.app",
                                 attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular), .foregroundColor: NSColor.white])
    let cs = cmd.size()
    let pill = CGRect(x: (W - cs.width) / 2 - 12, y: 348 - cs.height / 2 - 6, width: cs.width + 24, height: cs.height + 12)
    ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.setFillColor(CGColor(gray: 0, alpha: 0.28)); ctx.fillPath()
    cmd.draw(at: CGPoint(x: pill.minX + 12, y: pill.minY + 6))

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    rep.size = NSSize(width: W, height: H)  // 72 dpi at 1x, 144 dpi at 2x
    try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(name))
}

render(scale: 1, to: "background.png")
render(scale: 2, to: "background@2x.png")
print("wrote background.png, background@2x.png")
