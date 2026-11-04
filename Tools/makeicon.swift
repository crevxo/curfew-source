import AppKit

// Draws the app icon at an arbitrary size. Run by build.sh to produce the iconset.
//
// A crescent folded from three strips, gold through rose to violet, on a night plate.
func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                               pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    // Laid out on Apple's 1024 grid, y up. Shadows ignore this transform, hence k.
    c.scaleBy(x: size / 1024, y: size / 1024)
    let k = size / 1024
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func hex(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255,
                blue: CGFloat(h & 255) / 255, alpha: a)
    }
    func ramp(_ a: UInt32, _ b: UInt32) -> CGGradient {
        CGGradient(colorsSpace: space, colors: [hex(a), hex(b)] as CFArray, locations: [0, 1])!
    }

    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                       cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 28 * k, color: hex(0, 0.35))
    c.addPath(plate); c.setFillColor(hex(0x07081a)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(plate); c.clip()
    c.drawLinearGradient(ramp(0x07081a, 0x1d2147), start: CGPoint(x: 0, y: 100),
                         end: CGPoint(x: 0, y: 924), options: [])

    let center = CGPoint(x: 545, y: 495), radius: CGFloat = 285
    let face = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let biteCenter = CGPoint(x: center.x + 95, y: center.y + 72)
    let bite = CGRect(x: biteCenter.x - 238, y: biteCenter.y - 238, width: 476, height: 476)

    let glowCenter = CGPoint(x: center.x - 110, y: center.y - 70)
    let glow = CGGradient(colorsSpace: space, colors: [hex(0xff5f7e, 0.55), hex(0xff5f7e, 0)] as CFArray,
                          locations: [0, 1])!
    c.drawRadialGradient(glow, startCenter: glowCenter, startRadius: 0,
                         endCenter: glowCenter, endRadius: 430, options: [])

    // Seams radiate from the bite's centre, so they cross the band square.
    let bands: [(from: CGFloat, to: CGFloat, rampFrom: CGFloat, rampTo: CGFloat, a: UInt32, b: UInt32)] = [
        (20, 190, 105, 190, 0xffe08a, 0xffa64d),
        (172, 262, 172, 262, 0xff9a55, 0xff4f74),
        (244, 410, 244, 330, 0xff4f74, 0x9a3fe0)
    ]
    func onBite(_ degrees: CGFloat, _ r: CGFloat) -> CGPoint {
        let a = degrees * .pi / 180
        return CGPoint(x: biteCenter.x + r * cos(a), y: biteCenter.y + r * sin(a))
    }

    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 26 * k, color: hex(0, 0.5))
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    c.saveGState()
    c.addEllipse(in: face); c.clip()
    for band in bands {
        let wedge = CGMutablePath()
        wedge.move(to: biteCenter)
        wedge.addLine(to: onBite(band.from, 900))
        wedge.addArc(center: biteCenter, radius: 900, startAngle: band.from * .pi / 180,
                     endAngle: band.to * .pi / 180, clockwise: false)
        wedge.closeSubpath()

        // Each strip casts onto the one before it, which is what makes it read as folded.
        c.saveGState()
        c.setShadow(offset: .zero, blur: 34 * k, color: hex(0, 0.7))
        c.addPath(wedge); c.setFillColor(hex(band.a)); c.fillPath()
        c.restoreGState()

        c.saveGState()
        c.addPath(wedge); c.clip()
        c.drawLinearGradient(ramp(band.a, band.b), start: onBite(band.rampFrom, 300),
                             end: onBite(band.rampTo, 300),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    c.restoreGState()
    c.setBlendMode(.clear)
    c.fillEllipse(in: bite)
    c.endTransparencyLayer()
    c.restoreGState()

    c.restoreGState()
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
