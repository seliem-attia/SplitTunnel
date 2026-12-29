import Foundation
import Testing
@testable import SplitTunnelCore

// Documentation keys (32 zero / one bytes), not real ones.
let key1 = Data(repeating: 1, count: 32).base64EncodedString()
let key2 = Data(repeating: 2, count: 32).base64EncodedString()

let sample = """
[Interface]
# Key for test
PrivateKey = \(key1)
Address = 10.2.0.2/32, fd00::2/128
DNS = 10.2.0.1

[Peer]
# CH#354
PublicKey = \(key2)
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 203.0.113.7:51820
PersistentKeepalive = 25
"""

@Test func parsesProviderFile() throws {
    let c = try WireGuardConfig.parse(sample)
    #expect(c.privateKey == key1)
    #expect(c.publicKey == key2)
    #expect(c.addressV4 == "10.2.0.2")
    #expect(c.addressV6 == "fd00::2")
    #expect(c.dns == ["10.2.0.1"])
    #expect(c.endpointHost == "203.0.113.7")
    #expect(c.endpointPort == 51820)
    #expect(c.keepalive == 25)
}

@Test func parsesIPv6AndHostEndpoints() throws {
    #expect(try WireGuardConfig.splitEndpoint("[2001:db8::1]:443") == ("2001:db8::1", 443))
    #expect(try WireGuardConfig.splitEndpoint("de-fra.example.net:51820") == ("de-fra.example.net", 51820))
    #expect(throws: WireGuardConfig.ParseError.self) { try WireGuardConfig.splitEndpoint("host") }
    #expect(throws: WireGuardConfig.ParseError.self) { try WireGuardConfig.splitEndpoint("evil;rm:22") }
}

@Test func rejectsBrokenFiles() {
    #expect(throws: WireGuardConfig.ParseError.missing("[Peer] section")) {
        try WireGuardConfig.parse("[Interface]\nPrivateKey = \(key1)\nAddress = 10.0.0.2/32")
    }
    #expect(throws: WireGuardConfig.ParseError.invalid("PrivateKey")) {
        try WireGuardConfig.parse(sample.replacingOccurrences(of: key1, with: "abc="))
    }
    #expect(throws: (any Error).self) { try WireGuardConfig.parse("hello") }
}

@Test func sanitizesServerNames() {
    #expect(ServerInfo.sanitizedName("My VPN CH#354.conf") == "My-VPN-CH-354")
    #expect(ServerInfo.sanitizedName("../../etc/passwd") == "etc-passwd")
    #expect(ServerInfo.sanitizedName("###") == "server")
}

@Test func escapesRegex() {
    #expect(MihomoConfig.regexEscape("/Applications/Foo (Beta).app/") == "/Applications/Foo \\(Beta\\)\\.app/")
}

func settings(_ mode: RoutingMode) -> Settings {
    var s = Settings()
    s.enabled = true
    s.mode = mode
    s.apps = [AppEntry(name: "VLC", path: "/Applications/VLC.app")]
    return s
}

@Test func onlySelectedRules() {
    let r = MihomoConfig.rules(for: settings(.onlySelected))
    #expect(r.contains("PROCESS-PATH-REGEX,^/Applications/VLC\\.app/,VPN"))
    #expect(r.suffix(2) == ["PROCESS-PATH-REGEX,^$,VPN", "MATCH,DIRECT"])
    // Local network before any app rule.
    #expect(r.firstIndex(of: "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve")! < r.firstIndex { $0.hasPrefix("PROCESS") }!)
}

@Test func allExceptSelectedRules() {
    let r = MihomoConfig.rules(for: settings(.allExceptSelected))
    #expect(r.contains("PROCESS-PATH-REGEX,^/Applications/VLC\\.app/,DIRECT"))
    #expect(r.suffix(2) == ["PROCESS-PATH-REGEX,^$,VPN", "MATCH,Rest"])
}

@Test func vpnGroupNeverContainsDirect() throws {
    let wg = try WireGuardConfig.parse(sample)
    for mode in RoutingMode.allCases {
        let cfg = MihomoConfig.build(settings: settings(mode), servers: [("a", wg), ("b", wg)], secret: "x")
        let groups = cfg["proxy-groups"] as! [[String: Any]]
        let vpn = groups.first { $0["name"] as? String == "VPN" }!
        #expect((vpn["proxies"] as! [String]) == ["a", "b"])
        #expect(vpn["type"] as? String == "url-test")
        if mode == .allExceptSelected {
            let rest = groups.first { $0["name"] as? String == "Rest" }!
            #expect((rest["proxies"] as! [String]).first == "VPN")
        }
        let tun = cfg["tun"] as! [String: Any]
        #expect(tun["device"] as? String == Paths.tunDevice)
        _ = try MihomoConfig.render(cfg)
    }
}

@Test func dnsSettings() throws {
    let wg = try WireGuardConfig.parse(sample)
    var s = settings(.onlySelected)
    s.tunnelDNS = true
    var cfg = MihomoConfig.build(settings: s, servers: [("a", wg)], secret: "x")
    #expect(((cfg["dns"] as! [String: Any])["enhanced-mode"] as? String) == "fake-ip")
    #expect(((cfg["tun"] as! [String: Any])["dns-hijack"] as! [String]).contains("any:53"))
    let proxy = (cfg["proxies"] as! [[String: Any]])[0]
    #expect(proxy["dns"] as? [String] == ["10.2.0.1"])
    s.tunnelDNS = false
    cfg = MihomoConfig.build(settings: s, servers: [("a", wg)], secret: "x")
    #expect(((cfg["dns"] as! [String: Any])["enable"] as? Bool) == false)
    #expect(((cfg["tun"] as! [String: Any])["dns-hijack"] as! [String]).isEmpty)
}

@Test func validatesSettings() {
    var s = Settings()
    s.apps = [AppEntry(name: "x", path: "/Applications/A,B.app")]
    #expect(s.validationError() != nil)
    s.apps = [AppEntry(name: "x", path: "/")]
    #expect(s.validationError() != nil)
    s.apps = [AppEntry(name: "x", path: "/Applications/VLC.app")]
    #expect(s.validationError() == nil)
    #expect(s.isSelected(executable: "/Applications/VLC.app/Contents/MacOS/VLC"))
    #expect(!s.isSelected(executable: "/Applications/VLC.appx/Contents/MacOS/x"))
}

@Test func settingsRoundTrip() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    let s = settings(.allExceptSelected)
    try s.save(to: url.path)
    #expect(Settings.load(from: url.path) == s)
    try? FileManager.default.removeItem(at: url)
}

@Test func protocolRoundTrip() throws {
    var st = HelperStatus()
    st.state = .protected
    st.pausedUntil = Date(timeIntervalSince1970: 1_800_000_000)
    st.updated = Date(timeIntervalSince1970: 1_800_000_100)
    var r = HelperResponse()
    r.status = st
    let data = try HelperCoding.encoder().encode(r)
    let back = try HelperCoding.decoder().decode(HelperResponse.self, from: data)
    #expect(back.status == st)
}

@Test func firewallRules() {
    let plain = PFRules.render(dnsRedirect: false)
    #expect(!plain.contains("route-to"))
    #expect(plain.contains("block return out quick on ! utun233 inet proto { tcp, udp } from any to ! <splittunnel_local> user != 0"))
    #expect(plain.contains("icmp-type echoreq"))
    let dns = PFRules.render(dnsRedirect: true)
    #expect(dns.contains("route-to (utun233 198.18.0.1)"))
    // The DNS redirect must come before the general block rule (pf "quick": first match wins).
    #expect(dns.range(of: "route-to")!.lowerBound < dns.range(of: "to ! <splittunnel_local> user != 0")!.lowerBound)
}

@Test func probeAlwaysTakesTheVPN() {
    for mode in RoutingMode.allCases {
        let r = MihomoConfig.rules(for: settings(mode))
        let probe = "PROCESS-PATH-REGEX,^/Library/Application Support/SplitTunnel/bin/splittunnel-probe$,VPN"
        #expect(r.contains(probe))
        #expect(r.firstIndex(of: probe)! < r.firstIndex { $0.contains("VLC") }!)
    }
}

@Test func failOpenSetting() {
    var s = Settings()
    #expect(s.failOpenAfterSeconds == 0)
    #expect(s.validationError() == nil)
    s.failOpenAfterSeconds = 5
    #expect(s.validationError() != nil)
    s.failOpenAfterSeconds = 60
    #expect(s.validationError() == nil)
}

@Test func probeReportDNS() {
    var p = ProbeReport()
    #expect(!p.dnsThroughEngine)
    p.dnsAddresses = ["198.18.0.7"]
    #expect(p.dnsThroughEngine)
    p.dnsAddresses = ["198.18.0.7", "93.184.216.34"]
    #expect(!p.dnsThroughEngine)
}
