import AppKit
import ImageIO
import SplitTunnelCore
import SwiftUI

/// Renders the menu with example data to PNG files, for the README and for checking the
/// layout without a running helper:  SplitTunnel.app/Contents/MacOS/SplitTunnel --snapshot <dir>
@MainActor
enum Snapshot {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        renderShield(to: dir.appendingPathComponent("shield.gif"))
        renderSheet(to: dir.appendingPathComponent("states.png"))
        let shots: [(String, AnyView, Bool)] = examples().map { ($0.0, AnyView(MenuView(model: $0.1)), $0.2) }
        let m = examples()[0].1
        for (i, t) in [SettingsTab.general, .apps, .servers, .protection, .about].enumerated() {
            // The real window with its title bar.
            let window = AppDelegate.makeSettingsWindow(SettingsView(model: m, tab: t).environment(\.controlActiveState, .key))
            window.appearance = NSAppearance(named: .aqua)
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            window.orderFrontRegardless()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            if let frame = window.contentView?.superview { save(frame, background: window.backgroundColor, to: dir, "settings-\(i + 1)-\(t.rawValue)") }
            window.orderOut(nil)
        }
        for (name, view, dark) in shots {
            let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let size = host.fittingSize
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = host.appearance
            window.backgroundColor = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.97, alpha: 1)
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            save(host, background: window.backgroundColor, to: dir, name)
            window.orderOut(nil)
        }
        exit(0)
    }

    private static func save(_ view: NSView, background: NSColor, to dir: URL, _ name: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        // Paint the window background behind the view.
        let out = NSImage(size: view.bounds.size)
        out.lockFocus()
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            background.setFill()
            view.bounds.fill()
        }
        rep.draw(in: view.bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        out.unlockFocus()
        guard let tiff = out.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: dir.appendingPathComponent(name + ".png"))
        print("wrote \(name).png")
    }

    /// The shield through its states as a looping GIF, drawn by the same code as in the app.
    private static func renderShield(to url: URL) {
        let fps = 20.0, side = 240
        let scenes: [(ShieldArt.Look, Double)] = [(.connecting, 1.5), (.protected, 6.4), (.degraded, 2.6)]
        let total = Int(scenes.reduce(0) { $0 + $1.1 } * fps)
        guard let gif = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, total, nil) else { return }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var time = 0.0
        for (i, (look, length)) in scenes.enumerated() {
            for n in 0..<Int(length * fps) {
                let since = Double(n) / fps
                guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
                ctx.translateBy(x: 0, y: CGFloat(side))
                ctx.scaleBy(x: 1, y: -1)
                ShieldArt.draw(.init(look: look, previous: scenes[(i + scenes.count - 1) % scenes.count].0,
                                     sinceChange: since, time: time, traffic: true),
                               in: ctx, rect: CGRect(x: 0, y: 0, width: side, height: side))
                if let img = ctx.makeImage() {
                    CGImageDestinationAddImage(gif, img, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary)
                }
                time += 1 / fps
            }
        }
        CGImageDestinationFinalize(gif)
    }

    /// All states next to each other, large and as menu bar icons (for checking the drawing).
    private static func renderSheet(to url: URL) {
        let looks: [ShieldArt.Look] = [.protected, .connecting, .degraded, .paused, .failed, .off]
        let img = NSImage(size: NSSize(width: 160 * looks.count, height: 240), flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            for (i, look) in looks.enumerated() {
                let x = CGFloat(160 * i)
                ShieldArt.draw(.init(look: look, time: 1.1, traffic: true), in: cg, rect: CGRect(x: x, y: 0, width: 160, height: 160))
                ShieldArt.menuBarImage(look, phase: 0.4).draw(in: NSRect(x: x + 53, y: 172, width: 54, height: 54))
            }
            return true
        }
        guard let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }

    static func examples() -> [(String, AppModel, Bool)] {
        var settings = SplitTunnelCore.Settings()
        settings.enabled = true
        settings.mode = .onlySelected
        settings.apps = [
            AppEntry(name: "Safari", path: "/Applications/Safari.app"),
            AppEntry(name: "Mail", path: "/System/Applications/Mail.app"),
        ]
        let servers = [ServerInfo(name: "Zurich", endpoint: "203.0.113.7:51820"),
                       ServerInfo(name: "Reykjavik", endpoint: "203.0.113.9:51820")]

        var ok = HelperStatus()
        ok.state = .protected
        ok.currentServer = "Zurich"
        ok.serverCount = 2
        ok.vpnRateDown = 4_200_000
        ok.vpnRateUp = 85_000
        ok.vpnBytes = 1_840_000_000
        ok.vpnApps = [AppTraffic(path: "/Applications/Safari.app", connections: 12)]

        var degraded = ok
        degraded.state = .degraded
        degraded.vpnRateDown = 0
        degraded.vpnRateUp = 0
        degraded.message = "No VPN server answers. Tunneled traffic is blocked, nothing leaks."

        var off = HelperStatus()
        off.state = .off
        var offSettings = settings
        offSettings.enabled = false

        var allExcept = settings
        allExcept.mode = .allExceptSelected
        allExcept.apps = [AppEntry(name: "Music", path: "/System/Applications/Music.app")]

        let m1 = AppModel(preview: ok, settings: settings, servers: servers)
        m1.delays = ["Zurich": 24, "Reykjavik": 71]
        m1.leakTest = LeakTest.Result(checks: [
            .init(title: L("VPN exit"), detail: String(format: L("Tunneled traffic leaves as %@."), "203.0.113.45"), ok: true),
            .init(title: L("Protected apps leave through the VPN"), detail: String(format: L("A protected app is seen as %@."), "203.0.113.45"), ok: true),
            .init(title: L("No WebRTC/UDP leak"), detail: String(format: L("A STUN server (used by WebRTC) sees %@."), "203.0.113.45"), ok: true),
            .init(title: L("No IPv6 leak"), detail: L("IPv6 to the internet is blocked."), ok: true),
            .init(title: L("Name lookups stay inside the tunnel"), detail: L("Lookups are answered by SplitTunnel and resolved through the VPN."), ok: true),
            .init(title: L("Firewall blocks connections past the tunnel"), detail: String(format: L("Direct TCP, UDP and ping over %@ were refused."), "en0"), ok: true),
            .init(title: L("Other apps use the normal connection"), detail: String(format: L("Not selected apps leave as %@."), "198.51.100.23"), ok: true),
            .init(title: L("Selected apps are recognised"), detail: String(format: L("%@: found, and no copy runs from another place."), "Safari, Mail"), ok: true),
        ])
        var asleep = ok
        asleep.sleeping = true
        asleep.vpnApps = []
        asleep.vpnRateDown = 0
        asleep.vpnRateUp = 0
        let shots = [
            ("1-protected", m1, false),
            ("6-asleep", AppModel(preview: asleep, settings: settings, servers: servers), false),
            ("2-degraded", AppModel(preview: degraded, settings: settings, servers: servers), false),
            ("3-all-except", AppModel(preview: ok, settings: allExcept, servers: servers), false),
            ("4-off", AppModel(preview: off, settings: offSettings, servers: servers), false),
            ("5-dark", AppModel(preview: ok, settings: settings, servers: servers), true),
        ]
        for shot in shots { shot.1.frozenAnimation = 1.1 }
        return shots
    }
}
