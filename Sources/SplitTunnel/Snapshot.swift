import AppKit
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
        var shots: [(String, AnyView, Bool)] = examples().map { ($0.0, AnyView(MenuView(model: $0.1)), $0.2) }
        let m = examples()[0].1
        for (i, t) in [SettingsTab.general, .apps, .servers, .protection].enumerated() {
            shots.append(("settings-\(i + 1)-\(t.rawValue)", AnyView(SettingsView(model: m, tab: t)), false))
        }
        for (name, view, dark) in shots {
            let host = NSHostingView(rootView: view)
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
            guard let content = window.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
            content.cacheDisplay(in: content.bounds, to: rep)
            // Paint the window background behind the view.
            let out = NSImage(size: content.bounds.size)
            out.lockFocus()
            window.backgroundColor.setFill()
            content.bounds.fill()
            rep.draw(in: content.bounds)
            out.unlockFocus()
            if let tiff = out.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent(name + ".png"))
                print("wrote \(name).png")
            }
            window.orderOut(nil)
        }
        exit(0)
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
        m1.leakTest = LeakTest.Result(checks: [
            .init(title: L("VPN exit"), detail: String(format: L("Tunneled traffic leaves as %@."), "203.0.113.45"), ok: true),
            .init(title: L("Protected apps leave through the VPN"), detail: String(format: L("A protected app is seen as %@."), "203.0.113.45"), ok: true),
            .init(title: L("No WebRTC/UDP leak"), detail: String(format: L("A STUN server (used by WebRTC) sees %@."), "203.0.113.45"), ok: true),
            .init(title: L("No IPv6 leak"), detail: L("IPv6 to the internet is blocked."), ok: true),
            .init(title: L("Name lookups stay inside the tunnel"), detail: L("Lookups are answered by SplitTunnel and resolved through the VPN."), ok: true),
            .init(title: L("Firewall blocks connections past the tunnel"), detail: String(format: L("Direct TCP, UDP and ping over %@ were refused."), "en0"), ok: true),
            .init(title: L("Other apps use the normal connection"), detail: String(format: L("Not selected apps leave as %@."), "198.51.100.23"), ok: true),
        ])
        return [
            ("1-protected", m1, false),
            ("2-degraded", AppModel(preview: degraded, settings: settings, servers: servers), false),
            ("3-all-except", AppModel(preview: ok, settings: allExcept, servers: servers), false),
            ("4-off", AppModel(preview: off, settings: offSettings, servers: servers), false),
        ]
    }
}
