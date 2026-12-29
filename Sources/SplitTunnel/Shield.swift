import AppKit
import SplitTunnelCore
import SwiftUI

/// The SplitTunnel shield, drawn from scratch: one path comes in, two go out. The same drawing
/// is used in the menu, in the settings and, in one color, in the menu bar.
///
/// Every state has its own glyph, so nothing depends on color or motion alone:
/// protected = split path, connecting = light running around the edge, degraded = "!",
/// failed = "x", paused = two bars, off = empty shield with a slash.
enum ShieldArt {
    enum Look: Equatable {
        case protected, connecting, degraded, failed, paused, off

        init(_ state: ProtectionState?) {
            switch state {
            case .protected: self = .protected
            case .connecting: self = .connecting
            case .degraded: self = .degraded
            case .failedOpen, .noFirewall: self = .failed
            case .paused: self = .paused
            case .off, .needsServer, nil: self = .off
            }
        }

        /// States that move for as long as they last.
        var moves: Bool { self == .protected || self == .connecting || self == .degraded }

        var top: SIMD3<Double> {
            switch self {
            case .protected: return [0.24, 0.80, 0.52]
            case .connecting: return [0.35, 0.62, 0.95]
            case .degraded, .paused: return [1.00, 0.68, 0.22]
            case .failed: return [0.96, 0.36, 0.34]
            case .off: return [0.62, 0.64, 0.68]
            }
        }

        var bottom: SIMD3<Double> {
            switch self {
            case .protected: return [0.05, 0.56, 0.50]
            case .connecting: return [0.14, 0.38, 0.78]
            case .degraded, .paused: return [0.92, 0.47, 0.10]
            case .failed: return [0.76, 0.15, 0.20]
            case .off: return [0.47, 0.49, 0.54]
            }
        }
    }

    // MARK: Geometry (units: shield height = 1, origin = top center, y down)

    private static let outline: [CGPoint] = {
        var p: [CGPoint] = []
        func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
            for i in 0..<24 { p.append(bezier(a, b, c, d, Double(i) / 24)) }
        }
        func line(_ a: CGPoint, _ b: CGPoint) {
            for i in 0..<10 {
                let t = Double(i) / 10
                p.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        let l = 0.40
        curve(CGPoint(x: 0, y: 0), CGPoint(x: 0.14, y: 0.075), CGPoint(x: 0.27, y: 0.115), CGPoint(x: l, y: 0.135))
        line(CGPoint(x: l, y: 0.135), CGPoint(x: l, y: 0.47))
        curve(CGPoint(x: l, y: 0.47), CGPoint(x: l, y: 0.73), CGPoint(x: 0.19, y: 0.90), CGPoint(x: 0, y: 1))
        curve(CGPoint(x: 0, y: 1), CGPoint(x: -0.19, y: 0.90), CGPoint(x: -l, y: 0.73), CGPoint(x: -l, y: 0.47))
        line(CGPoint(x: -l, y: 0.47), CGPoint(x: -l, y: 0.135))
        curve(CGPoint(x: -l, y: 0.135), CGPoint(x: -0.27, y: 0.115), CGPoint(x: -0.14, y: 0.075), CGPoint(x: 0, y: 0))
        return p
    }()

    /// Stem and one branch as one line, bottom to top. side: -1 left, 1 right.
    private static func branch(_ side: Double) -> [CGPoint] {
        var p: [CGPoint] = []
        for i in 0...8 { p.append(CGPoint(x: 0, y: 0.80 - 0.26 * Double(i) / 8)) }
        for i in 1...20 {
            p.append(bezier(CGPoint(x: 0, y: 0.54), CGPoint(x: 0, y: 0.40),
                            CGPoint(x: 0.175 * side, y: 0.42), CGPoint(x: 0.175 * side, y: 0.27), Double(i) / 20))
        }
        return p
    }
    private static let leftBranch = branch(-1)
    private static let rightBranch = branch(1)

    private static func bezier(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: Double) -> CGPoint {
        let u = 1 - t
        let w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
        return CGPoint(x: w0 * a.x + w1 * b.x + w2 * c.x + w3 * d.x, y: w0 * a.y + w1 * b.y + w2 * c.y + w3 * d.y)
    }

    private static func along(_ line: [CGPoint], _ t: Double) -> CGPoint {
        let f = min(max(t, 0), 1) * Double(line.count - 1)
        let i = min(Int(f), line.count - 2)
        let r = f - Double(i)
        return CGPoint(x: line[i].x + (line[i + 1].x - line[i].x) * r, y: line[i].y + (line[i + 1].y - line[i].y) * r)
    }

    // MARK: Drawing

    struct Frame {
        var look: Look
        /// Look before the last change, blended out during `sinceChange` 0…0.45 s.
        var previous: Look?
        var sinceChange: Double = 10
        var time: Double = 0
        /// Data is flowing through the VPN: more dots on the path.
        var traffic = false
        /// The leak test is running: a band of light scans the shield.
        var scanning = false
        /// false: a still picture that shows the same information.
        var animated = true
    }

    /// Draws into a y-down context. The shield fills about 78 % of the rect's height; the rest
    /// is room for the halo.
    static func draw(_ f: Frame, in ctx: CGContext, rect: CGRect) {
        // A short, damped "pop" when the state changes.
        let s = f.sinceChange
        let pop = f.animated && s < 1 ? 1 + 0.13 * exp(-5 * s) * sin(s * 13) : 1
        let h = rect.height * 0.78 * pop
        let origin = CGPoint(x: rect.midX, y: rect.midY - h * 0.5)
        func p(_ q: CGPoint) -> CGPoint { CGPoint(x: origin.x + q.x * h, y: origin.y + q.y * h) }
        func path(_ pts: [CGPoint], close: Bool = false) -> CGPath {
            let m = CGMutablePath()
            m.addLines(between: pts.map(p))
            if close { m.closeSubpath() }
            return m
        }
        let blend = f.previous == nil || !f.animated ? 1 : min(1, s / 0.45)
        let from = f.previous ?? f.look
        func color(_ v: SIMD3<Double>, _ a: Double = 1) -> CGColor { CGColor(srgbRed: v.x, green: v.y, blue: v.z, alpha: a) }
        let top = from.top + (f.look.top - from.top) * blend
        let bottom = from.bottom + (f.look.bottom - from.bottom) * blend
        let body = path(outline, close: true)
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

        // Halo: a ring that leaves the shield and fades, only while protected.
        if f.look == .protected && f.animated {
            let phase = (f.time / 3.2).truncatingRemainder(dividingBy: 1)
            let grow = 1 + 0.24 * phase
            var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: grow, y: grow)
                .translatedBy(x: -rect.midX, y: -rect.midY)
            if let ring = body.copy(using: &t) {
                ctx.addPath(ring)
                ctx.setStrokeColor(color(top, 0.55 * (1 - phase) * (1 - phase)))
                ctx.setLineWidth(h * 0.035)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            }
        }

        // Body
        let breathe = f.look == .degraded && f.animated ? 0.86 + 0.14 * cos(f.time * 2.4) : 1
        ctx.saveGState()
        ctx.addPath(body)
        ctx.clip()
        let solid = f.look == .off || f.look == .connecting ? 0.30 : 1.0
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [color(top, solid * breathe), color(bottom, solid * breathe)] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: p(CGPoint(x: 0, y: 0)), end: p(CGPoint(x: 0, y: 1)), options: [])
        }
        // Light from the upper left, like on glass.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.13))
        ctx.fill(CGRect(x: origin.x - h * 0.5, y: origin.y, width: h * 0.5, height: h))
        if f.scanning && f.animated {
            let y = (f.time / 1.3).truncatingRemainder(dividingBy: 1) * 1.4 - 0.2
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [color([1, 1, 1], 0), color([1, 1, 1], 0.6), color([1, 1, 1], 0)] as CFArray,
                                  locations: [0, 0.8, 1]) {
                ctx.drawLinearGradient(g, start: p(CGPoint(x: 0, y: y - 0.25)), end: p(CGPoint(x: 0, y: y + 0.06)), options: [])
            }
        }
        ctx.restoreGState()

        // Edge
        ctx.addPath(body)
        ctx.setStrokeColor(color(bottom, f.look == .connecting ? 0.45 : 0.9))
        ctx.setLineWidth(h * 0.03)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        ctx.setLineCap(.round)
        switch f.look {
        case .protected:
            split(ctx, path: path, width: h * 0.075, color: white, alpha: 0.95)
            if f.animated {
                let n = f.traffic ? 3 : 1
                for i in 0..<n {
                    let t = (f.time / 1.9 + Double(i) / Double(n)).truncatingRemainder(dividingBy: 1)
                    let fade = sin(t * .pi)
                    for line in [leftBranch, rightBranch] {
                        let c = p(along(line, t))
                        let r = h * 0.032
                        ctx.setFillColor(color(bottom * 0.75, fade))
                        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                    }
                }
            }
        case .connecting:
            split(ctx, path: path, width: h * 0.075, color: color(bottom), alpha: 0.55)
            let head = f.animated ? (f.time / 1.5).truncatingRemainder(dividingBy: 1) : 0.2
            ctx.setLineWidth(h * 0.06)
            let steps = 26
            for i in 0..<steps {
                ctx.setLineCap(i == steps - 1 ? .round : .butt)
                let a = head - 0.34 * Double(steps - i) / Double(steps)
                let b = a + 0.36 / Double(steps)
                let closed = outline + [outline[0]]
                ctx.addLines(between: [p(along(closed, wrap(a))), p(along(closed, wrap(a) > wrap(b) ? 1 : wrap(b)))])
                ctx.setStrokeColor(color(top, Double(i + 1) / Double(steps)))
                ctx.strokePath()
            }
        case .degraded:
            exclamation(ctx, p: p, h: h, color: white)
        case .failed:
            cross(ctx, p: p, h: h, color: white)
        case .paused:
            bars(ctx, p: p, h: h, color: white)
        case .off:
            split(ctx, path: path, width: h * 0.075, color: color(bottom), alpha: 0.6)
        }
    }

    private static func wrap(_ v: Double) -> Double { v - floor(v) }

    private static func split(_ ctx: CGContext, path: ([CGPoint], Bool) -> CGPath, width: CGFloat, color: CGColor, alpha: Double) {
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for (line, side) in [(leftBranch, -1.0), (rightBranch, 1.0)] {
            ctx.addPath(path(line, false))
            ctx.strokePath()
            let x = 0.175 * side
            ctx.addPath(path([CGPoint(x: x, y: 0.175), CGPoint(x: x - 0.085, y: 0.295), CGPoint(x: x + 0.085, y: 0.295)], true))
            ctx.fillPath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private static func exclamation(_ ctx: CGContext, p: (CGPoint) -> CGPoint, h: CGFloat, color: CGColor) {
        ctx.setStrokeColor(color); ctx.setFillColor(color); ctx.setLineWidth(h * 0.10); ctx.setLineCap(.round)
        ctx.addLines(between: [p(CGPoint(x: 0, y: 0.27)), p(CGPoint(x: 0, y: 0.54))])
        ctx.strokePath()
        let c = p(CGPoint(x: 0, y: 0.70)), r = h * 0.06
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    private static func cross(_ ctx: CGContext, p: (CGPoint) -> CGPoint, h: CGFloat, color: CGColor) {
        ctx.setStrokeColor(color); ctx.setLineWidth(h * 0.095); ctx.setLineCap(.round)
        for d in [-1.0, 1.0] {
            ctx.addLines(between: [p(CGPoint(x: -0.15 * d, y: 0.32)), p(CGPoint(x: 0.15 * d, y: 0.62))])
            ctx.strokePath()
        }
    }

    private static func bars(_ ctx: CGContext, p: (CGPoint) -> CGPoint, h: CGFloat, color: CGColor) {
        ctx.setStrokeColor(color); ctx.setLineWidth(h * 0.10); ctx.setLineCap(.round)
        for x in [-0.105, 0.105] {
            ctx.addLines(between: [p(CGPoint(x: x, y: 0.32)), p(CGPoint(x: x, y: 0.61))])
            ctx.strokePath()
        }
    }

    // MARK: Menu bar

    /// One-color template image for the menu bar; macOS tints it for light, dark and highlighted.
    /// phase: position of the light while connecting, 0…1.
    static func menuBarImage(_ look: Look, phase: Double = 0) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let h: CGFloat = 16
            let o = CGPoint(x: rect.midX, y: rect.midY - h / 2)
            func p(_ q: CGPoint) -> CGPoint { CGPoint(x: o.x + q.x * h, y: o.y + q.y * h) }
            func path(_ pts: [CGPoint], _ close: Bool) -> CGPath {
                let m = CGMutablePath()
                m.addLines(between: pts.map(p))
                if close { m.closeSubpath() }
                return m
            }
            let black = CGColor(gray: 0, alpha: 1)
            let body = path(outline, true)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            let filled = look == .protected || look == .degraded || look == .failed
            if filled {
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.addPath(body); ctx.setFillColor(black); ctx.fillPath()
                ctx.setBlendMode(.destinationOut)
                switch look {
                case .degraded: exclamation(ctx, p: p, h: h * 1.05, color: black)
                case .failed: cross(ctx, p: p, h: h * 1.05, color: black)
                default: split(ctx, path: path, width: 1.5, color: black, alpha: 1)
                }
                ctx.endTransparencyLayer()
                return true
            }
            ctx.addPath(body)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: look == .connecting ? 0.35 : 1))
            ctx.setLineWidth(1.3)
            ctx.strokePath()
            switch look {
            case .connecting:
                let closed = outline + [outline[0]]
                for i in 0..<12 {
                    let a = wrap(phase - 0.3 + 0.3 * Double(i) / 12)
                    ctx.addLines(between: [p(along(closed, a)), p(along(closed, min(1, a + 0.03)))])
                    ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.35 + 0.65 * Double(i + 1) / 12))
                    ctx.setLineWidth(1.6)
                    ctx.strokePath()
                }
            case .paused:
                bars(ctx, p: p, h: h, color: black)
            default:
                ctx.addLines(between: [p(CGPoint(x: -0.17, y: 0.64)), p(CGPoint(x: 0.17, y: 0.26))])
                ctx.setStrokeColor(black)
                ctx.setLineWidth(1.3)
                ctx.strokePath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SplitTunnel"
        return image
    }
}

/// The animated shield. Stands still with "Reduce motion" and in states without motion.
struct ShieldView: View {
    let look: ShieldArt.Look
    var traffic = false
    var scanning = false
    /// Nothing travels while the VPN sleeps, so nothing moves.
    var asleep = false
    /// Fixed time for screenshots.
    var frozenAt: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var change = Change()

    final class Change: ObservableObject {
        @Published var previous: ShieldArt.Look?
        @Published var at = Date.distantPast
    }

    var body: some View {
        let resting = reduceMotion || (asleep && !scanning)
        let still = resting || frozenAt != nil
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || !(look.moves || scanning))) { tl in
            Canvas { context, size in
                let now = tl.date
                context.withCGContext { cg in
                    ShieldArt.draw(.init(look: look, previous: change.previous,
                                         sinceChange: max(0, now.timeIntervalSince(change.at)),
                                         time: frozenAt ?? now.timeIntervalSinceReferenceDate,
                                         traffic: traffic, scanning: scanning,
                                         animated: !resting),
                                   in: cg, rect: CGRect(origin: .zero, size: size))
                }
            }
        }
        .onChange(of: look) { old, _ in
            change.previous = old
            change.at = Date()
        }
        .accessibilityHidden(true)   // the state is written next to it
    }
}
