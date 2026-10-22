import AppKit

// Draws the app icon at an arbitrary size. Run by build.sh to produce the iconset.
//
// A crescent moon inside a full clock ring, with the hands at eight o'clock:
// the night and the moment the door locks, in one flat mark.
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
    // Laid out on Apple's 1024 grid, y up.
    ctx.scaleBy(x: size / 1024, y: size / 1024)

    let orange = CGColor(srgbRed: 0.82, green: 0.30, blue: 0.16, alpha: 1)
    let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                       cornerWidth: 186, cornerHeight: 186, transform: nil))
    ctx.setFillColor(orange)
    ctx.fillPath()

    let c = CGPoint(x: 512, y: 512), r: CGFloat = 250
    let face = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    let biteR: CGFloat = 224.4
    let bite = CGRect(x: 632 - biteR, y: 607 - biteR, width: biteR * 2, height: biteR * 2)

    // The crescent: the face minus the bite, kept inside the face.
    func moon() {
        ctx.saveGState()
        ctx.addEllipse(in: face); ctx.clip()
        ctx.addEllipse(in: face); ctx.addEllipse(in: bite)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }
    func hands() {
        ctx.setLineWidth(41.8); ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 512, y: 670)); ctx.addLine(to: CGPoint(x: 512, y: 500))
        ctx.addLine(to: CGPoint(x: 392, y: 430))
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    ctx.setFillColor(white)
    moon()
    ctx.addEllipse(in: face.insetBy(dx: 14.25, dy: 14.25))
    ctx.setStrokeColor(white); ctx.setLineWidth(28.5); ctx.strokePath()

    // Hands read white across the open face and cut out of the moon.
    ctx.setStrokeColor(white); hands()
    ctx.saveGState()
    ctx.addEllipse(in: face); ctx.clip()
    ctx.addEllipse(in: face); ctx.addEllipse(in: bite); ctx.clip(using: .evenOdd)
    ctx.setStrokeColor(orange); hands()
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
