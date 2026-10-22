import AppKit

// Draws the app icon at an arbitrary size. Run by build.sh to produce the iconset.
//
// The mark is Curfew's own night from its box art: a building at night under a
// moon, some windows still lit and the rest gone dark. Lights going out is the
// whole idea of the app, so the glyph says it rather than borrowing a clock.
func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                               pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.setShouldAntialias(true)

    // Everything is laid out on Apple's 1024 grid and scaled. y is up.
    ctx.scaleBy(x: size / 1024, y: size / 1024)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: a)
    }
    func vertical(_ top: UInt32, _ bottom: UInt32, in rect: CGRect) {
        let g = CGGradient(colorsSpace: space, colors: [rgb(bottom), rgb(top)] as CFArray,
                           locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: rect.minY),
                               end: CGPoint(x: 0, y: rect.maxY), options: [])
    }

    // Squircle on the standard 824pt body so it sits level with the other apps.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle); ctx.setFillColor(rgb(0x2a1d48)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    vertical(0x46306e, 0x15122b, in: body)

    // Moon: a crescent cut from a disc, with a soft halo.
    let moonC = CGPoint(x: 724, y: 750), moonR: CGFloat = 84
    let halo = CGGradient(colorsSpace: space,
                          colors: [rgb(0xf3e9cf, 0.18), rgb(0xf3e9cf, 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(halo, startCenter: moonC, startRadius: moonR,
                           endCenter: moonC, endRadius: moonR * 2.6, options: [])
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setFillColor(rgb(0xf3e9cf))
    ctx.fillEllipse(in: CGRect(x: moonC.x - moonR, y: moonC.y - moonR, width: moonR * 2, height: moonR * 2))
    ctx.setBlendMode(.clear)
    let bite = CGPoint(x: moonC.x + 40, y: moonC.y + 24)
    ctx.fillEllipse(in: CGRect(x: bite.x - moonR, y: bite.y - moonR, width: moonR * 2, height: moonR * 2))
    ctx.endTransparencyLayer()

    // Building.
    let building = CGRect(x: 262, y: 100, width: 420, height: 560)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: building, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.clip()
    vertical(0x4a3c78, 0x2b2350, in: building)
    ctx.restoreGState()
    // A thin lit edge so the building separates from the sky at small sizes.
    ctx.addPath(CGPath(roundedRect: building.insetBy(dx: 3, dy: 3), cornerWidth: 31, cornerHeight: 31, transform: nil))
    ctx.setStrokeColor(rgb(0xb9a6ff, 0.22)); ctx.setLineWidth(6); ctx.strokePath()

    // Windows, 3 x 3. A few are still lit, scattered so they never spell a
    // letter; the rest are out, which is the curfew arriving.
    let lit: Set<Int> = [2, 3, 7]
    let w: CGFloat = 92, h: CGFloat = 104, gapX: CGFloat = 38, gapY: CGFloat = 40
    let gridW = 3 * w + 2 * gapX
    let left = building.midX - gridW / 2
    let top = building.maxY - 70
    for i in 0..<9 {
        let r = CGRect(x: left + CGFloat(i % 3) * (w + gapX),
                       y: top - h - CGFloat(i / 3) * (h + gapY),
                       width: w, height: h)
        let pane = CGPath(roundedRect: r, cornerWidth: 16, cornerHeight: 16, transform: nil)
        if lit.contains(i) {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 46, color: rgb(0xffbf4d, 0.85))
            ctx.addPath(pane); ctx.setFillColor(rgb(0xffc65c)); ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(pane); ctx.clip()
            vertical(0xffe29a, 0xf4a83c, in: r)
            ctx.restoreGState()
        } else {
            ctx.addPath(pane); ctx.setFillColor(rgb(0x16122b)); ctx.fillPath()
        }
    }

    // Faint top sheen, the same lift the other icons in the set carry.
    let sheen = CGGradient(colorsSpace: space,
                           colors: [rgb(0xffffff, 0), rgb(0xffffff, 0.10)] as CFArray,
                           locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: body.midY),
                           end: CGPoint(x: 0, y: body.maxY), options: [])
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let outputDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
for (name, pixels) in [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
] {
    let rep = drawIcon(size: CGFloat(pixels))
    guard let data = rep.representation(using: .png, properties: [:]) else { continue }
    try! data.write(to: URL(fileURLWithPath: "\(outputDir)/\(name).png"))
}
