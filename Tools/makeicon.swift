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

    // Flat squircle background — one solid colour, no gradient.
    let inset = s(56)
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let bg = NSBezierPath(roundedRect: rect, xRadius: s(210), yRadius: s(210))
    NSColor(calibratedRed: 0.82, green: 0.30, blue: 0.16, alpha: 1).setFill()
    bg.fill()

    // A clock face, reading eight o'clock — the moment the door locks.
    let clockR = s(260)
    let clockC = CGPoint(x: size / 2, y: size / 2)
    let clockRect = CGRect(x: clockC.x - clockR, y: clockC.y - clockR, width: clockR * 2, height: clockR * 2)
    NSColor.white.setStroke()
    let ring = NSBezierPath(ovalIn: clockRect.insetBy(dx: s(22), dy: s(22)))
    ring.lineWidth = s(44)
    ring.stroke()

    let hands = NSBezierPath()
    hands.lineCapStyle = .round
    hands.lineWidth = s(44)
    hands.move(to: clockC)
    hands.line(to: CGPoint(x: clockC.x, y: clockC.y + s(150)))
    hands.move(to: clockC)
    hands.line(to: CGPoint(x: clockC.x - s(112), y: clockC.y - s(66)))
    NSColor.white.setStroke()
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
