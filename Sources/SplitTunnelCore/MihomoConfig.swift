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

    /// Server names get a prefix inside the engine, so a file called "VPN" or "DIRECT" cannot
    /// clash with a group or a built-in proxy.
    public static let serverPrefix = "wg-"
    public static func proxyName(_ server: String) -> String { serverPrefix + server }
    public static func serverName(_ proxy: String) -> String {
        proxy.hasPrefix(serverPrefix) ? String(proxy.dropFirst(serverPrefix.count)) : proxy
    }

    /// Runs background downloads for all apps. The engine reports the app such a download
    /// belongs to; if macOS does not say which, the rule for this path applies.
    public static let downloadDaemon = "/usr/libexec/nsurlsessiond"

    /// Names that belong to the local network or to the system itself: looked up with the
    /// normal DNS server, which is the only one that knows them (or, for login pages of
    /// hotel networks, the only one that answers).
    static let localNames = [
        "+.local", "+.lan", "+.home.arpa", "+.localdomain", "+.internal", "+.fritz.box",
        "+.10.in-addr.arpa", "+.168.192.in-addr.arpa", "+.254.169.in-addr.arpa",
    ] + (16...31).map { "+.\($0).172.in-addr.arpa" }
    static let systemNames = ["time.apple.com", "+.ntp.org", "captive.apple.com", "+.msftconnecttest.com"]

    /// Private and special ranges that always stay on the local network.
    public static let localRanges = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16",
        "127.0.0.0/8", "224.0.0.0/4", "100.64.0.0/10",
    ]

    /// Escapes a path for a Go (RE2) regular expression.
    public static func regexEscape(_ s: String) -> String {
        var out = ""
        for c in s.unicodeScalars {
            if "\\.+*?()|[]{}^$".unicodeScalars.contains(c) { out.append("\\") }
            out.unicodeScalars.append(c)
        }
        return out
    }

    /// The rule list, in order. Exposed for tests and for the "rules" view in the app.
    public static func rules(for settings: Settings,
                             resolve: (String) -> String? = AppEntry.realPath) -> [String] {
        let selectedTarget = settings.mode == .onlySelected ? vpnGroup : "DIRECT"
        let restTarget = settings.mode == .onlySelected ? "DIRECT" : restGroup
        var r: [String] = []
        // Local network first: printers, NAS, router stay reachable in both modes.
        for cidr in localRanges { r.append("IP-CIDR,\(cidr),DIRECT,no-resolve") }
        // The leak probe always takes the VPN: the leak test sees what a protected app sees.
        r.append("PROCESS-PATH-REGEX,^\(regexEscape(Paths.probeBinary))$,\(vpnGroup)")
        for app in settings.apps {
            for prefix in app.pathPrefixes(resolve: resolve) {
                r.append("PROCESS-PATH-REGEX,^\(regexEscape(prefix)),\(selectedTarget)")
            }
        }
        // A background download nobody can be named for could be one of a selected app.
        if settings.mode == .onlySelected && !settings.apps.isEmpty {
            r.append("PROCESS-PATH-REGEX,^\(regexEscape(downloadDaemon))$,\(vpnGroup)")
        }
        // Socket already closed or owner unknown: the safe side is the tunnel.
        r.append("PROCESS-PATH-REGEX,^$,\(vpnGroup)")
        r.append("MATCH,\(restTarget)")
        return r
    }

    public static func proxy(name: String, _ wg: WireGuardConfig, tunnelDNS: Bool, maySleep: Bool) -> [String: Any] {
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
        ]
        // A steady keepalive would hold the connection to the server open day and night. Without
        // it WireGuard is silent when nobody sends; open TCP connections of the apps are kept
        // alive by the engine itself.
        if !maySleep { p["persistent-keepalive"] = wg.keepalive ?? 25 }
        if let v6 = wg.addressV6 { p["ipv6"] = v6 }
        if let psk = wg.presharedKey { p["pre-shared-key"] = psk }
        if tunnelDNS {
            // Resolve names for this server inside the tunnel, with the provider's DNS.
            p["remote-dns-resolve"] = true
            p["dns"] = dnsServers(wg)
        }
        return p
    }

    static func dnsServers(_ wg: WireGuardConfig) -> [String] {
        wg.dns.isEmpty ? ["1.1.1.1", "9.9.9.9"] : wg.dns
    }

    public static func build(settings: Settings, servers: [(name: String, config: WireGuardConfig)],
                             secret: String) -> [String: Any] {
        let names = servers.map { proxyName($0.name) }
        let maySleep = settings.mode == .onlySelected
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
            // Placeholder addresses keep their names across restarts of the engine. Otherwise a
            // program that remembers one would be sent to whatever name got it next. The file
            // (cache.db) is in a folder only root can read.
            "profile": ["store-selected": false, "store-fake-ip": true],
            "proxies": servers.map { proxy(name: proxyName($0.name), $0.config, tunnelDNS: settings.tunnelDNS, maySleep: maySleep) },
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
            // Other questions (TXT, SRV, MX, PTR ...) are answered by the VPN's DNS server, not
            // by the router's: the engine cannot tell which app asked.
            var vpnDNS: [String] = []
            for s in servers.flatMap({ dnsServers($0.config) }) where !vpnDNS.contains(s) { vpnDNS.append(s) }
            var policy: [String: Any] = [:]
            for n in localNames + systemNames { policy[n] = ["system"] }
            // fake-ip: apps get a placeholder address, the real lookup happens when the
            // connection is made, through the tunnel (VPN) or the system resolver (DIRECT).
            cfg["dns"] = [
                "enable": true,
                "listen": "127.0.0.1:1053",
                "ipv6": false,
                "enhanced-mode": "fake-ip",
                "fake-ip-range": "198.18.0.1/16",
                "fake-ip-filter": localNames + systemNames,
                "nameserver": vpnDNS.map { ($0.contains(":") ? "[\($0)]" : $0) + "#\(vpnGroup)" },
                "nameserver-policy": policy,
                // Connections of apps outside the VPN, and the address of the VPN server itself.
                "direct-nameserver": ["system"],
                "proxy-server-nameserver": ["system"],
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
            // Lazy: no tests of its own while nobody uses the group.
            "lazy": maySleep,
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
