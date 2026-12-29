import Foundation
import Network

/// Localized through the main bundle (the app), plain English elsewhere (the command line tool).
private func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

/// Checks, without admin rights, that the protection does what it promises.
public enum LeakTest {
    public struct Check: Identifiable, Sendable {
        public let id = UUID()
        public let title: String
        public let detail: String
        public let ok: Bool

        public init(title: String, detail: String, ok: Bool) {
            self.title = title
            self.detail = detail
            self.ok = ok
        }
    }

    public struct Result: Sendable {
        public let checks: [Check]
        public var passed: Bool { checks.allSatisfy(\.ok) }

        public init(checks: [Check]) { self.checks = checks }

        public var summary: String { checks.filter { !$0.ok }.map(\.title).joined(separator: ", ").ifEmpty(L("All checks passed.")) }
    }

    public static func run(mode: RoutingMode, enabled: Bool, vpnIP: String?) async -> Result {
        var checks: [Check] = []
        guard enabled else {
            return Result(checks: [Check(title: L("Protection is off"), detail: L("Turn protection on and run the test again."), ok: false)])
        }

        checks.append(Check(title: L("VPN exit"),
                            detail: vpnIP.map { String(format: L("Tunneled traffic leaves as %@."), $0) } ?? L("No answer through the VPN."),
                            ok: vpnIP != nil))

        // This app is never in the list, so its own traffic shows the "everything else" path.
        let ownIP = await publicIP()
        switch mode {
        case .onlySelected:
            let ok = ownIP != nil && ownIP != vpnIP
            checks.append(Check(title: L("Other apps use the normal connection"),
                                detail: ownIP.map { String(format: L("Not selected apps leave as %@."), $0) } ?? L("No answer on the normal connection."),
                                ok: ok))
        case .allExceptSelected:
            let ok = ownIP != nil && ownIP == vpnIP
            checks.append(Check(title: L("Other apps use the VPN"),
                                detail: ownIP.map { String(format: L("Not selected apps leave as %@."), $0) } ?? L("No answer."),
                                ok: ok))
        }

        // Bind to the physical interface past the tunnel: the firewall must refuse it.
        let probe = await firewallProbe()
        checks.append(Check(title: L("Firewall blocks connections past the tunnel"),
                            detail: probe.detail, ok: probe.blocked))
        return Result(checks: checks)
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
