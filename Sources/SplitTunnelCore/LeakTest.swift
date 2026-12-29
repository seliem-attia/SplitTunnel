import CFNetwork
import Foundation
import Network

/// Localized through the main bundle (the app), plain English elsewhere (the command line tool).
private func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

/// Checks, without admin rights, that the protection does what it promises.
public enum LeakTest {
    public enum Outcome: Sendable { case passed, failed, unknown }

    public struct Check: Identifiable, Sendable {
        public let id = UUID()
        public let title: String
        public let detail: String
        public let outcome: Outcome

        public init(title: String, detail: String, outcome: Outcome) {
            self.title = title
            self.detail = detail
            self.outcome = outcome
        }

        public init(title: String, detail: String, ok: Bool) {
            self.init(title: title, detail: detail, outcome: ok ? .passed : .failed)
        }
    }

    public struct Result: Sendable {
        public let checks: [Check]
        /// Everything was checked and is fine. A check without an answer is not a pass.
        public var passed: Bool { checks.allSatisfy { $0.outcome == .passed } }
        public var failed: Bool { checks.contains { $0.outcome == .failed } }

        public init(checks: [Check]) { self.checks = checks }

        public var title: String {
            passed ? L("Leak test passed") : failed ? L("Leak test failed") : L("Leak test incomplete")
        }

        public var summary: String {
            let worst: Outcome = failed ? .failed : .unknown
            return checks.filter { $0.outcome == worst }.map(\.title).joined(separator: ", ").ifEmpty(L("All checks passed."))
        }
    }

    public static func run(settings: Settings, vpnIP: String?) async -> Result {
        guard settings.enabled else {
            return Result(checks: [Check(title: L("Protection is off"), detail: L("Turn protection on and run the test again."), ok: false)])
        }
        // The caller (menu bar app or splittunnelctl) is never in the list: its own traffic
        // shows the "everything else" path.
        let ownIP = await publicIP()
        let probe = await runProbe()
        var fallback: (blocked: Bool, detail: String)?
        if probe == nil { fallback = await firewallProbe() }
        var checks = evaluate(settings: settings, vpnIP: vpnIP, ownIP: ownIP, probe: probe)
        if let f = fallback {
            checks.append(Check(title: L("Firewall blocks connections past the tunnel"), detail: f.detail, ok: f.blocked))
        }
        checks += appChecks(settings)
        if let proxy = systemProxy() {
            checks.append(Check(title: L("No proxy past the VPN"),
                                detail: String(format: L("A system proxy is set (%@). Apps that use it hand their traffic to that proxy, which may not use the VPN. Switch it off in System Settings → Network."), proxy),
                                ok: false))
        }
        return Result(checks: checks)
    }

    /// Judges what was measured. No network access, so every case can be tested.
    static func evaluate(settings: Settings, vpnIP: String?, ownIP: String?, probe: ProbeReport?) -> [Check] {
        var checks: [Check] = []
        checks.append(Check(title: L("VPN exit"),
                            detail: vpnIP.map { String(format: L("Tunneled traffic leaves as %@."), $0) } ?? L("No answer through the VPN."),
                            ok: vpnIP != nil))

        /// Is an address seen from inside a protected app the VPN's?
        func judge(_ ip: String?) -> Outcome {
            guard let ip else { return .unknown }
            if ip == vpnIP { return .passed }
            // Some providers use several exit addresses. Only the own address proves a leak;
            // anything else cannot be told apart from here.
            if settings.mode == .onlySelected, let ownIP, ip != ownIP, vpnIP != nil { return .unknown }
            return .failed
        }

        // The probe is routed like a protected app: it shows what such an app reveals.
        if let p = probe {
            checks.append(Check(title: L("Protected apps leave through the VPN"),
                                detail: p.httpsIP.map { String(format: L("A protected app is seen as %@."), $0) } ?? L("No answer."),
                                outcome: judge(p.httpsIP)))
            checks.append(Check(title: L("No WebRTC/UDP leak"),
                                detail: p.stunIP.map { String(format: L("A STUN server (used by WebRTC) sees %@."), $0) }
                                    ?? L("No STUN server answered; UDP could not be checked."),
                                outcome: judge(p.stunIP)))
            checks.append(Check(title: L("No IPv6 leak"),
                                detail: p.ipv6Connected ? L("An IPv6 connection to the internet went through.") : L("IPv6 to the internet is blocked."),
                                ok: !p.ipv6Connected))
            if settings.tunnelDNS {
                checks.append(Check(title: L("Name lookups stay inside the tunnel"),
                                    detail: p.dnsThroughEngine ? L("Lookups are answered by SplitTunnel and resolved through the VPN.")
                                        : p.dnsAddresses.isEmpty ? L("The test name could not be looked up.")
                                        : L("Lookups reach the normal DNS server (router or provider). It sees which names are looked up, not your traffic."),
                                    outcome: p.dnsThroughEngine ? .passed : p.dnsAddresses.isEmpty ? .unknown : .failed))
            }
            checks.append(firewallCheck(p))
        }

        switch settings.mode {
        case .onlySelected:
            // Same address as the VPN: harmless for the selected apps, but not what was set up.
            checks.append(Check(title: L("Other apps use the normal connection"),
                                detail: ownIP.map { String(format: L("Not selected apps leave as %@."), $0) } ?? L("No answer on the normal connection."),
                                outcome: ownIP == nil ? .unknown : ownIP != vpnIP ? .passed : .failed))
        case .allExceptSelected:
            checks.append(Check(title: L("Other apps use the VPN"),
                                detail: ownIP.map { String(format: L("Not selected apps leave as %@."), $0) } ?? L("No answer."),
                                outcome: ownIP == nil ? .unknown : ownIP == vpnIP ? .passed : .failed))
        }
        return checks
    }

    private static func firewallCheck(_ p: ProbeReport) -> Check {
        let title = L("Firewall blocks connections past the tunnel")
        guard let iface = p.interface else {
            return Check(title: title, detail: L("No Wi-Fi or Ethernet connection found, so nothing could be tried."), outcome: .unknown)
        }
        var leaks: [String] = []
        if p.boundTCPConnected { leaks.append("TCP") }
        if p.boundUDPAnswered { leaks.append("UDP") }
        if p.boundICMPAnswered { leaks.append("ping") }
        if !leaks.isEmpty {
            return Check(title: title, detail: String(format: L("Went through directly over %@: %@."), iface, leaks.joined(separator: ", ")), outcome: .failed)
        }
        // "Refused" only counts if the test servers answer at all.
        guard p.controlTCPConnected, p.controlUDPAnswered else {
            return Check(title: title, detail: L("The test servers did not answer through the VPN either, so a refusal proves nothing."), outcome: .unknown)
        }
        return Check(title: title, detail: String(format: L("Direct TCP, UDP and ping over %@ were refused."), iface), outcome: .passed)
    }

    /// Would the user's own apps be recognised by the rules?
    static func appChecks(_ settings: Settings) -> [Check] {
        let title = L("Selected apps are recognised")
        guard !settings.apps.isEmpty else {
            return settings.mode == .onlySelected
                ? [Check(title: title, detail: L("No app is selected, so nothing uses the VPN."), outcome: .unknown)] : []
        }
        if settings.mode == .onlySelected {
            let strays = StrayFinder().find(settings)
            if let s = strays.first {
                return [Check(title: title, detail: String(format: L("%@ runs from %@, which is not in the list. It is not protected."), s.app.name, s.bundle), outcome: .failed)]
            }
        }
        let missing = settings.apps.filter { !FileManager.default.fileExists(atPath: $0.path) }
        if !missing.isEmpty {
            return [Check(title: title, detail: String(format: L("Not found at the place in the list: %@. Add it again."), missing.map(\.name).joined(separator: ", ")), outcome: .failed)]
        }
        return [Check(title: title, detail: String(format: L("%@: found, and no copy runs from another place."), settings.apps.map(\.name).joined(separator: ", ")), outcome: .passed)]
    }

    /// Proxy from System Settings, e.g. "proxy.example.com:8080".
    static func systemProxy(_ dict: [String: Any]? = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]) -> String? {
        guard let d = dict else { return nil }
        func on(_ k: String) -> Bool { (d[k] as? NSNumber)?.boolValue ?? false }
        for kind in ["HTTPS", "HTTP", "SOCKS"] where on(kind + "Enable") {
            let port = (d[kind + "Port"] as? NSNumber).map { ":\($0)" } ?? ""
            return (d[kind + "Proxy"] as? String ?? kind) + port
        }
        if on("ProxyAutoConfigEnable") { return d["ProxyAutoConfigURLString"] as? String ?? "PAC" }
        return nil
    }

    /// Runs the installed probe; nil if the helper is older and has none.
    public static func runProbe() async -> ProbeReport? {
        guard FileManager.default.isExecutableFile(atPath: Paths.probeBinary) else { return nil }
        return await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: Paths.probeBinary)
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { cont.resume(returning: nil); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: try? JSONDecoder().decode(ProbeReport.self, from: data))
            }
        }
    }

    public static func publicIP() async -> String? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: cfg)
        for url in ["https://api.ipify.org", "https://ipv4.icanhazip.com"] {
            if let (data, resp) = try? await session.data(from: URL(string: url)!),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                let ip = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !ip.isEmpty && ip.count < 46 { return ip }
            }
        }
        return nil
    }

    /// Opens a TCP connection to 1.1.1.1:443 that must use Wi-Fi or Ethernet directly.
    public static func firewallProbe() async -> (blocked: Bool, detail: String) {
        let monitor = NWPathMonitor()
        let iface: NWInterface? = await withCheckedContinuation { cont in
            let q = DispatchQueue(label: "probe.path")
            var done = false
            monitor.pathUpdateHandler = { path in
                guard !done else { return }
                done = true
                let all = path.availableInterfaces
                cont.resume(returning: all.first { $0.type == .wifi || $0.type == .wiredEthernet })
                monitor.cancel()
            }
            monitor.start(queue: q)
        }
        guard let iface else { return (false, L("No Wi-Fi or Ethernet interface found.")) }

        let params = NWParameters.tcp
        params.requiredInterface = iface
        let conn = NWConnection(host: "1.1.1.1", port: 443, using: params)
        let ready: Bool = await withCheckedContinuation { cont in
            let q = DispatchQueue(label: "probe.conn")
            var finished = false
            func finish(_ v: Bool) {
                guard !finished else { return }
                finished = true
                conn.cancel()
                cont.resume(returning: v)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                case .waiting: finish(false)
                default: break
                }
            }
            conn.start(queue: q)
            q.asyncAfter(deadline: .now() + 5) { finish(false) }
        }
        return ready
            ? (false, String(format: L("A direct connection over %@ went through. The firewall is not active."), iface.name))
            : (true, String(format: L("A direct connection over %@ was refused."), iface.name))
    }
}

extension String {
    public func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
