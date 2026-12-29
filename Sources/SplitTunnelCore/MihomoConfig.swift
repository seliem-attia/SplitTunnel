import Foundation

/// Builds the mihomo configuration from the settings and the imported WireGuard servers.
/// The output is JSON, which is valid YAML, so no YAML library is needed.
public enum MihomoConfig {
    /// Proxy group with all WireGuard servers. Never contains DIRECT: if every server is
    /// down, tunneled traffic fails instead of leaving over the normal connection.
    public static let vpnGroup = "VPN"
    /// "All except selected" mode: target of everything else. VPN normally, DIRECT only
    /// during a captive-portal pause. Listed VPN first, so a restart always starts on VPN.
    public static let restGroup = "Rest"
    public static let testURL = "https://cp.cloudflare.com/generate_204"

    /// Private and special ranges that always stay on the local network.
    public static let localRanges = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16",
        "127.0.0.0/8", "224.0.0.0/4", "100.64.0.0/10",
    ]

    /// Escapes a path for a Go (RE2) regular expression.
    public static func regexEscape(_ s: String) -> String {
        var out = ""
        for c in s {
            if "\\.+*?()|[]{}^$".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    /// The rule list, in order. Exposed for tests and for the "rules" view in the app.
    public static func rules(for settings: Settings) -> [String] {
        let selectedTarget = settings.mode == .onlySelected ? vpnGroup : "DIRECT"
        let restTarget = settings.mode == .onlySelected ? "DIRECT" : restGroup
        var r: [String] = []
        // Local network first: printers, NAS, router stay reachable in both modes.
        for cidr in localRanges { r.append("IP-CIDR,\(cidr),DIRECT,no-resolve") }
        // The leak probe always takes the VPN: the leak test sees what a protected app sees.
        r.append("PROCESS-PATH-REGEX,^\(regexEscape(Paths.probeBinary))$,\(vpnGroup)")
        for app in settings.apps {
            r.append("PROCESS-PATH-REGEX,^\(regexEscape(app.pathPrefix)),\(selectedTarget)")
        }
        // Socket already closed or owner unknown: the safe side is the tunnel.
        r.append("PROCESS-PATH-REGEX,^$,\(vpnGroup)")
        r.append("MATCH,\(restTarget)")
        return r
    }

    public static func proxy(name: String, _ wg: WireGuardConfig, tunnelDNS: Bool) -> [String: Any] {
        var p: [String: Any] = [
            "name": name,
            "type": "wireguard",
            "server": wg.endpointHost,
            "port": wg.endpointPort,
            "ip": wg.addressV4,
            "private-key": wg.privateKey,
            "public-key": wg.publicKey,
            "allowed-ips": ["0.0.0.0/0", "::/0"],
            "udp": true,
            "mtu": wg.mtu ?? 1420,
            "persistent-keepalive": wg.keepalive ?? 25,
        ]
        if let v6 = wg.addressV6 { p["ipv6"] = v6 }
        if let psk = wg.presharedKey { p["pre-shared-key"] = psk }
        if tunnelDNS {
            // Resolve names for this server inside the tunnel, with the provider's DNS.
            p["remote-dns-resolve"] = true
            p["dns"] = wg.dns.isEmpty ? ["1.1.1.1", "9.9.9.9"] : wg.dns
        }
        return p
    }

    public static func build(settings: Settings, servers: [(name: String, config: WireGuardConfig)],
                             secret: String) -> [String: Any] {
        let names = servers.map(\.name)
        var cfg: [String: Any] = [
            "mode": "rule",
            "log-level": "warning",
            "allow-lan": false,
            "bind-address": Paths.apiHost,
            "ipv6": false,
            "find-process-mode": "always",
            "geo-auto-update": false,
            "unified-delay": true,
            "external-controller": "\(Paths.apiHost):\(Paths.apiPort)",
            "secret": secret,
            "profile": ["store-selected": false, "store-fake-ip": false],
            "proxies": servers.map { proxy(name: $0.name, $0.config, tunnelDNS: settings.tunnelDNS) },
        ]

        let hijack: [String] = settings.tunnelDNS ? ["any:53", "tcp://any:53"] : []
        cfg["tun"] = [
            "enable": true,
            "device": Paths.tunDevice,
            "stack": "system",
            "auto-route": true,
            "auto-detect-interface": true,
            "strict-route": true,
            "dns-hijack": hijack,
        ] as [String: Any]

        if settings.tunnelDNS {
            // fake-ip: apps get a placeholder address, the real lookup happens when the
            // connection is made, through the tunnel (VPN) or the system resolver (DIRECT).
            cfg["dns"] = [
                "enable": true,
                "listen": "127.0.0.1:1053",
                "ipv6": false,
                "enhanced-mode": "fake-ip",
                "fake-ip-range": "198.18.0.1/16",
                "fake-ip-filter": [
                    "+.local", "+.lan", "+.home.arpa", "+.localdomain",
                    "time.apple.com", "+.ntp.org",
                    "captive.apple.com", "+.msftconnecttest.com",
                ],
                "nameserver": ["system"],
                "respect-rules": false,
            ] as [String: Any]
        } else {
            cfg["dns"] = ["enable": false]
        }

        var group: [String: Any] = [
            "name": vpnGroup,
            "proxies": names,
            "url": testURL,
            "interval": 300,
            "timeout": 5000,
            "lazy": false,
        ]
        if names.count > 1 {
            // Fastest reachable server; switch only if another one is clearly faster.
            group["type"] = "url-test"
            group["tolerance"] = 150
        } else {
            group["type"] = "select"
        }
        var groups: [[String: Any]] = [group]
        if settings.mode == .allExceptSelected {
            groups.append(["name": restGroup, "type": "select", "proxies": [vpnGroup, "DIRECT"]])
        }
        cfg["proxy-groups"] = groups

        cfg["listeners"] = [[
            "name": "check-vpn", "type": "socks", "listen": Paths.apiHost,
            "port": Paths.checkPort, "proxy": vpnGroup, "udp": false,
        ] as [String: Any]]

        cfg["rules"] = rules(for: settings)
        return cfg
    }

    public static func render(_ cfg: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
