import AppKit

// Draws the app icon at an arbitrary size. Run by build.sh to produce the iconset.
func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let scale: CGFloat = size / 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                               pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.setShouldAntialias(true)

    func s(_ v: CGFloat) -> CGFloat { v * scale }

    // Squircle background with a vertical gradient.
    let inset = s(56)
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let bg = NSBezierPath(roundedRect: rect, xRadius: s(210), yRadius: s(210))
    bg.addClip()
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.32, green: 0.45, blue: 0.95, alpha: 1),
        NSColor(calibratedRed: 0.42, green: 0.28, blue: 0.85, alpha: 1)
    ])!
    gradient.draw(in: rect, angle: -90)

    // Calendar page.
    let pageW = s(560), pageH = s(500)
    let page = CGRect(x: (size - pageW) / 2, y: (size - pageH) / 2 - s(20), width: pageW, height: pageH)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: page, xRadius: s(56), yRadius: s(56)).fill()

    // Header band.
    NSColor(calibratedWhite: 0.86, alpha: 1).setFill()
    let band = CGRect(x: page.minX, y: page.maxY - s(120), width: page.width, height: s(120))
    let bandPath = NSBezierPath(roundedRect: band, xRadius: s(56), yRadius: s(56))
    bandPath.appendRect(CGRect(x: band.minX, y: band.minY, width: band.width, height: s(56)))
    bandPath.fill()

    // Binder rings.
    NSColor(calibratedRed: 0.30, green: 0.34, blue: 0.45, alpha: 1).setFill()
    for offset in [-s(150), s(150)] {
        let ring = CGRect(x: page.midX + offset - s(26), y: page.maxY - s(30),
                          width: s(52), height: s(96))
        NSBezierPath(roundedRect: ring, xRadius: s(26), yRadius: s(26)).fill()
    }

    // Clock face sitting on the page.
    let clockR = s(160)
    let clockC = CGPoint(x: page.midX, y: page.midY - s(50))
    let clockRect = CGRect(x: clockC.x - clockR, y: clockC.y - clockR, width: clockR * 2, height: clockR * 2)
    NSColor(calibratedRed: 0.32, green: 0.45, blue: 0.95, alpha: 1).setFill()
    NSBezierPath(ovalIn: clockRect).fill()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: clockRect.insetBy(dx: s(34), dy: s(34))).fill()

    // Hands, pointing at eight o'clock.
    NSColor(calibratedRed: 0.24, green: 0.28, blue: 0.40, alpha: 1).setStroke()
    let hands = NSBezierPath()
    hands.lineCapStyle = .round
    hands.lineWidth = s(26)
    hands.move(to: clockC)
    hands.line(to: CGPoint(x: clockC.x, y: clockC.y + s(86)))
    hands.move(to: clockC)
    hands.line(to: CGPoint(x: clockC.x - s(64), y: clockC.y - s(38)))
    hands.stroke()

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
