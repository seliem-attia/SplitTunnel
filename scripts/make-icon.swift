// Draws the app icon. Usage:
//   swiftc -O scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon /tmp/icon
//   iconutil -c icns /tmp/icon/AppIcon.iconset -o Resources/AppIcon.icns
import AppKit

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024
    ctx.scaleBy(x: s, y: s)
    // macOS icon grid: 824x824 rounded rect centered, radius ~185
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(path); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(red: 0.05, green: 0.20, blue: 0.42, alpha: 1).cgColor,
                                   NSColor(red: 0.07, green: 0.48, blue: 0.62, alpha: 1).cgColor] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Shield
    let sh = CGMutablePath()
    sh.move(to: CGPoint(x: 512, y: 800))
    sh.addCurve(to: CGPoint(x: 280, y: 720), control1: CGPoint(x: 430, y: 760), control2: CGPoint(x: 350, y: 735))
    sh.addLine(to: CGPoint(x: 280, y: 520))
    sh.addCurve(to: CGPoint(x: 512, y: 210), control1: CGPoint(x: 280, y: 370), control2: CGPoint(x: 400, y: 270))
    sh.addCurve(to: CGPoint(x: 744, y: 520), control1: CGPoint(x: 624, y: 270), control2: CGPoint(x: 744, y: 370))
    sh.addLine(to: CGPoint(x: 744, y: 720))
    sh.addCurve(to: CGPoint(x: 512, y: 800), control1: CGPoint(x: 674, y: 735), control2: CGPoint(x: 594, y: 760))
    sh.closeSubpath()
    ctx.addPath(sh); ctx.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor); ctx.fillPath()
    ctx.addPath(sh); ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(30); ctx.setLineJoin(.round); ctx.strokePath()

    // Split: one line in, two lines out (one solid = VPN, one faded = normal)
    ctx.setLineCap(.round)
    ctx.setLineWidth(40)
    ctx.setStrokeColor(NSColor.white.cgColor)
    let stem = CGMutablePath(); stem.move(to: CGPoint(x: 512, y: 300)); stem.addLine(to: CGPoint(x: 512, y: 470))
    ctx.addPath(stem); ctx.strokePath()
    let left = CGMutablePath(); left.move(to: CGPoint(x: 512, y: 470))
    left.addCurve(to: CGPoint(x: 410, y: 660), control1: CGPoint(x: 512, y: 560), control2: CGPoint(x: 410, y: 570))
    ctx.addPath(left); ctx.strokePath()
    ctx.setStrokeColor(NSColor(red: 0.55, green: 0.95, blue: 0.85, alpha: 1).cgColor)
    let right = CGMutablePath(); right.move(to: CGPoint(x: 512, y: 470))
    right.addCurve(to: CGPoint(x: 614, y: 660), control1: CGPoint(x: 512, y: 560), control2: CGPoint(x: 614, y: 570))
    ctx.addPath(right); ctx.strokePath()
    // arrow heads
    func head(_ tip: CGPoint, _ color: NSColor) {
        ctx.setFillColor(color.cgColor)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: tip.x, y: tip.y + 50)); p.addLine(to: CGPoint(x: tip.x - 42, y: tip.y - 12)); p.addLine(to: CGPoint(x: tip.x + 42, y: tip.y - 12)); p.closeSubpath()
        ctx.addPath(p); ctx.fillPath()
    }
    head(CGPoint(x: 410, y: 665), .white)
    head(CGPoint(x: 614, y: 665), NSColor(red: 0.55, green: 0.95, blue: 0.85, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments[1]
let set = out + "/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
for (name, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    let rep = draw(size: CGFloat(px))
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(set)/icon_\(name).png"))
}
try! draw(size: 1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/icon-1024.png"))
