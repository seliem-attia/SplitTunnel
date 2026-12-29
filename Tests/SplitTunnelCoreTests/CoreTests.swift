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
    #expect(r.suffix(3) == ["PROCESS-PATH-REGEX,^/usr/libexec/nsurlsessiond$,VPN", "PROCESS-PATH-REGEX,^$,VPN", "MATCH,DIRECT"])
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
        #expect((vpn["proxies"] as! [String]) == ["wg-a", "wg-b"])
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
    #expect(Settings.load(from: url.path) == .ok(s))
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
    #expect(plain.contains("icmp-type { echoreq, timereq, maskreq }"))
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

@Test func ruleCoversEverySpellingOfAName() {
    var s = settings(.onlySelected)
    s.apps = [AppEntry(name: "Müller", path: "/Applications/M\u{fc}ller.app")]
    let r = MihomoConfig.rules(for: s, resolve: { _ in "/Volumes/Real/M\u{fc}ller.app" })
    let bytes = r.map { Array($0.utf8) }
    for p in ["/Applications/M\u{fc}ller", "/Applications/Mu\u{308}ller", "/Volumes/Real/M\u{fc}ller", "/Volumes/Real/Mu\u{308}ller"] {
        #expect(bytes.contains(Array("PROCESS-PATH-REGEX,^\(p)\\.app/,VPN".utf8)))
    }
    #expect(s.isSelected(executable: "/Applications/Mu\u{308}ller.app/Contents/MacOS/x"))
}

@Test func noDownloadRuleWithoutApps() {
    var s = settings(.onlySelected)
    s.apps = []
    #expect(!MihomoConfig.rules(for: s).contains { $0.contains("nsurlsessiond") })
    #expect(!MihomoConfig.rules(for: settings(.allExceptSelected)).contains { $0.contains("nsurlsessiond") })
}

/// The engine patch has its own copy of the local ranges.
@Test func localRangesMatchTheEnginePatch() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("mihomo/patches")
    let patches = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "patch" }.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    let found = patches.components(separatedBy: "netip.MustParsePrefix(\"").dropFirst().map { $0.components(separatedBy: "\"")[0] }
    #expect(found == MihomoConfig.localRanges)
}

@Test func otherLookupsUseTheVPN() throws {
    let wg = try WireGuardConfig.parse(sample)
    let cfg = MihomoConfig.build(settings: settings(.onlySelected), servers: [("VPN", wg), ("DIRECT", wg)], secret: "x")
    let dns = cfg["dns"] as! [String: Any]
    #expect(dns["nameserver"] as? [String] == ["10.2.0.1#VPN"])
    #expect(dns["direct-nameserver"] as? [String] == ["system"])
    #expect((dns["nameserver-policy"] as! [String: Any])["captive.apple.com"] != nil)
    // Server names can never clash with groups.
    #expect((cfg["proxies"] as! [[String: Any]]).map { $0["name"] as! String } == ["wg-VPN", "wg-DIRECT"])
    #expect(MihomoConfig.serverName("wg-DIRECT") == "DIRECT")
    #expect(MihomoConfig.serverName("VPN") == "VPN")
}

@Test func settingsWithMissingKeysKeepTheRest() throws {
    let json = #"{"enabled":true,"mode":"allExceptSelected","apps":[{"name":"VLC","path":"/Applications/VLC.app"}]}"#
    let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
    #expect(s.enabled && s.mode == .allExceptSelected && s.apps.count == 1 && s.tunnelDNS && s.failOpenAfterSeconds == 0)
}

@Test func damagedSettingsAreNoticed() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let main = dir.appendingPathComponent("s.json").path, backup = dir.appendingPathComponent("b.json").path
    #expect(Settings.load(from: main, backup: backup) == .none)
    try Data("{".utf8).write(to: URL(fileURLWithPath: main))
    #expect(Settings.load(from: main, backup: backup) == .damaged)
    let s = settings(.allExceptSelected)
    try s.save(to: backup)
    #expect(Settings.load(from: main, backup: backup) == .ok(s))
}

@Test func onlyAppsCanBeSelected() {
    var s = Settings()
    for path in ["/System/Library", "/Library/Application Support", "/usr/local/bin/tool"] {
        s.apps = [AppEntry(name: "x", path: path)]
        #expect(s.validationError() != nil)
    }
}

@Test func rejectsValuesTheEngineRefuses() {
    for (a, b) in [("fd00::2/128", "zz::zz"), ("DNS = 10.2.0.1", "MTU = 0"), ("PersistentKeepalive = 25", "PersistentKeepalive = 99999")] {
        #expect(throws: WireGuardConfig.ParseError.self) { try WireGuardConfig.parse(sample.replacingOccurrences(of: a, with: b)) }
    }
    let c = try? WireGuardConfig.parse(sample.replacingOccurrences(of: "DNS = 10.2.0.1", with: "DNS = not:an:ip, 10.2.0.1, example.lan"))
    #expect(c?.dns == ["10.2.0.1"])
}

@Test func serverNamesAreStable() {
    for raw in [String(repeating: "a", count: 39) + "-bcdef", "VPN.conf", "-x-"] {
        let n = ServerInfo.sanitizedName(raw)
        #expect(ServerInfo.sanitizedName(n) == n)
    }
}

@Test func firewallBlocksNAT64() {
    let r = PFRules.render(dnsRedirect: true)
    #expect(!r.contains("2000::/3"))
    #expect(r.contains("to ! <splittunnel_local6> user != 0"))
}

/// pfctl itself accepts the rules (syntax only, nothing is loaded).
@Test func pfctlAcceptsTheRules() throws {
    for dns in [true, false] {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pf")
        try PFRules.render(dnsRedirect: dns).write(to: f, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: f) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/pfctl")
        p.arguments = ["-nf", f.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }
}

@Test func findsBundles() {
    #expect(Processes.bundlePath(of: "/Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/B") == "/Applications/A.app")
    #expect(Processes.bundlePath(of: "/usr/bin/true") == nil)
    #expect(!Processes.quit(1)) // never a system process
}

func probe(_ change: (inout ProbeReport) -> Void = { _ in }) -> ProbeReport {
    var p = ProbeReport()
    p.httpsIP = "203.0.113.45"
    p.stunIP = "203.0.113.45"
    p.interface = "en0"
    p.controlTCPConnected = true
    p.controlUDPAnswered = true
    p.dnsAddresses = ["198.18.0.7"]
    change(&p)
    return p
}

func leakResult(_ p: ProbeReport, own: String? = "198.51.100.23", mode: RoutingMode = .onlySelected) -> LeakTest.Result {
    .init(checks: LeakTest.evaluate(settings: settings(mode), vpnIP: "203.0.113.45", ownIP: own, probe: p))
}

@Test func leakTestJudgement() {
    #expect(leakResult(probe()).passed)
    #expect(leakResult(probe(), own: "203.0.113.45", mode: .allExceptSelected).passed)
    // Real address visible: failed.
    #expect(leakResult(probe { $0.stunIP = "198.51.100.23" }).failed)
    #expect(leakResult(probe { $0.boundUDPAnswered = true }).failed)
    #expect(leakResult(probe { $0.ipv6Connected = true }).failed)
    #expect(leakResult(probe { $0.dnsAddresses = ["93.184.216.34"] }).failed)
    #expect(leakResult(probe(), mode: .allExceptSelected).failed)
    // No answer: neither passed nor failed.
    for r in [leakResult(probe { $0.stunIP = nil }), leakResult(probe { $0.interface = nil }),
              leakResult(probe { $0.controlUDPAnswered = false }), leakResult(probe { $0.httpsIP = "203.0.113.46" }),
              leakResult(probe(), own: nil)] {
        #expect(!r.passed && !r.failed)
    }
}

@Test func noticesSystemProxy() {
    #expect(LeakTest.systemProxy(["HTTPSEnable": 1, "HTTPSProxy": "192.0.2.5", "HTTPSPort": 8080]) == "192.0.2.5:8080")
    #expect(LeakTest.systemProxy(["HTTPSEnable": 0]) == nil)
}

/// Exactly what helper 0.4 sends. A newer app must read it, otherwise it cannot offer the update.
@Test func understandsAnOlderHelper() throws {
    let json = #"{"ok":true,"status":{"version":"0.4.0","state":"protected","mode":"onlySelected","engineRunning":true,"firewallActive":true,"serverCount":2,"vpnBytes":1,"vpnRateDown":0,"vpnRateUp":0,"vpnApps":[],"updated":1800000000}}"#
    let r = try HelperCoding.decoder().decode(HelperResponse.self, from: Data(json.utf8))
    #expect(r.status?.version == "0.4.0" && r.status?.state == .protected)
}

/// The helper runs programs all day from its own threads: nothing may pile up.
@Test func runningProgramsLeavesNoOpenFiles() async {
    let grown: Int = await withCheckedContinuation { cont in
        Thread.detachNewThread {
            func open() -> Int { (0..<Int32(getdtablesize())).filter { fcntl($0, F_GETFD) != -1 }.count }
            _ = Shell.run("/usr/bin/true", [])
            let before = open()
            for _ in 0..<60 { Shell.run("/bin/echo", ["x"]) }
            cont.resume(returning: open() - before)
        }
    }
    #expect(grown < 10)
    #expect(Shell.run("/bin/echo", ["hello"]).out == "hello\n")
    #expect(Shell.run("/nonexistent", []).code == Shell.notStarted)
}

// MARK: MCP

private func mcp(_ message: String, code: Int32 = 0, seen: ((MCP.Call) -> Void)? = nil) -> [String: Any]? {
    MCP.answer(Data(message.utf8)) { seen?($0); return .init(code: code, text: "text") }
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}

private let modernMeta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

@Test func mcpSpeaksBothRevisions() {
    let old = mcp(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{}}}"#)?["result"] as? [String: Any]
    #expect(old?["protocolVersion"] as? String == "2025-06-18" && old?["resultType"] == nil)
    #expect(mcp(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)

    let found = mcp(#"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(modernMeta)}}"#)
    let r = found?["result"] as? [String: Any]
    #expect(found?["id"] as? String == "d")
    #expect(r?["supportedVersions"] as? [String] == ["2026-07-28"] && r?["resultType"] as? String == "complete" && r?["ttlMs"] != nil)

    let wrong = mcp(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"1900-01-01"}}}"#)
    #expect((wrong?["error"] as? [String: Any])?["code"] as? Int == -32022)
    #expect((mcp("not json")?["error"] as? [String: Any])?["code"] as? Int == -32700)
}

@Test func mcpToolsBecomeCommands() {
    var calls: [MCP.Call] = []
    func call(_ name: String, _ args: String, code: Int32 = 0) -> [String: Any]? {
        mcp(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(args)}}"#, code: code) { calls.append($0) }?["result"] as? [String: Any]
    }
    #expect(call("add_apps", #"{"apps":["Safari","My App; rm -rf"]}"#)?["isError"] as? Bool == false)
    #expect(calls.last?.arguments == ["add", "Safari", "My App; rm -rf"])
    _ = call("set_protection", #"{"on":false}"#)
    #expect(calls.last?.arguments == ["off"])
    _ = call("apply_setup", #"{"mode":"only","apps":["Safari"]}"#)
    #expect(calls.last?.arguments == ["apply", "-"] && calls.last?.input?.contains("Safari") == true)

    // Not protected is an answer; a real failure is an error; bad arguments never run anything.
    #expect(call("status", "{}", code: 2)?["isError"] as? Bool == false)
    #expect(call("status", "{}", code: 3)?["isError"] as? Bool == true)
    let before = calls.count
    #expect(call("add_apps", "{}")?["isError"] as? Bool == true)
    #expect(call("status", #"{"verbose":true}"#)?["isError"] as? Bool == true)
    #expect(calls.count == before)
}

/// Whatever can show the real IP or delete something must be marked, so clients ask first.
@Test func mcpMarksRiskyTools() {
    let list = (mcp(#"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#)?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
    func hint(_ name: String, _ key: String) -> Bool? {
        (list.first { $0["name"] as? String == name }?["annotations"] as? [String: Any])?[key] as? Bool
    }
    for n in ["set_protection", "remove_apps", "set_mode", "pause", "remove_server", "change_setting", "apply_setup", "uninstall_helper"] {
        #expect(hint(n, "destructiveHint") == true, "\(n)")
    }
    for n in ["status", "leak_test", "list_servers", "read_logs"] { #expect(hint(n, "readOnlyHint") == true, "\(n)") }
}

/// Assistants ask several things at once: every question on the control socket gets its answer.
@Test func socketAnswersManyAtOnce() throws {
    let path = NSTemporaryDirectory() + "st-\(getpid()).sock"
    let listener = try UnixSocket.listen(path: path, mode: 0o600)
    defer { close(listener); unlink(path) }
    Thread.detachNewThread {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 { return }
            Thread.detachNewThread {
                autoreleasepool {
                    defer { close(fd) }
                    UnixSocket.setTimeout(fd, seconds: 5)
                    guard let line = try? UnixSocket.readLine(fd),
                          let req = try? HelperCoding.decoder().decode(HelperRequest.self, from: line),
                          var data = try? HelperCoding.encoder().encode(HelperResponse(ok: true, error: req.name)) else { return }
                    data.append(0x0A)
                    try? UnixSocket.writeAll(fd, data)
                }
            }
        }
    }
    let lock = NSLock()
    var right = 0
    DispatchQueue.concurrentPerform(iterations: 60) { i in
        let r = try? UnixSocket.call(HelperRequest(.selectServer, name: "n\(i)"), path: path, timeout: 5)
        if r?.error == "n\(i)" { lock.lock(); right += 1; lock.unlock() }
    }
    #expect(right == 60)
}

@Test func vpnSleepsOnlyWhenUnusedAndTested() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var s = SleepTimer(now: t0)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 119) == .none)
    // An open problem keeps it awake, so it is found and reported.
    #expect(s.update(appRunning: false, used: false, ready: false, now: t0 + 500) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 501) == .fellAsleep)
    #expect(s.asleep)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 502) == .none)
    #expect(s.update(appRunning: true, used: false, ready: true, now: t0 + 503) == .wokeUp)
    #expect(!s.asleep)
    // Counts again from the last use, also after the clock was set back.
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 600) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 100) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 219) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 220) == .fellAsleep)
    s.reset(now: t0 + 300)
    #expect(!s.asleep)
}

@Test func nothingKeepsTheConnectionBusyWhenItMaySleep() throws {
    let wg = try WireGuardConfig.parse(sample)
    var s = Settings()
    s.enabled = true
    s.apps = [AppEntry(name: "Foo", path: "/Applications/Foo.app")]
    func parts(_ s: Settings) -> (proxy: [String: Any], group: [String: Any], rules: [String]) {
        let cfg = MihomoConfig.build(settings: s, servers: [("a", wg), ("b", wg)], secret: "x")
        return ((cfg["proxies"] as! [[String: Any]])[0], (cfg["proxy-groups"] as! [[String: Any]])[0], cfg["rules"] as! [String])
    }
    s.mode = .onlySelected
    #expect(parts(s).proxy["persistent-keepalive"] == nil)
    #expect(parts(s).group["lazy"] as? Bool == true)
    // Asleep or not, the app is always sent into the tunnel.
    #expect(parts(s).rules.contains { $0.contains("Foo") && $0.hasSuffix(",VPN") })
    s.mode = .allExceptSelected
    #expect(parts(s).proxy["persistent-keepalive"] as? Int == 25)
    #expect(parts(s).group["lazy"] as? Bool == false)
}

@Test func placeholderAddressesSurviveARestart() throws {
    let cfg = MihomoConfig.build(settings: Settings(), servers: [("a", try WireGuardConfig.parse(sample))], secret: "x")
    #expect((cfg["profile"] as? [String: Any])?["store-fake-ip"] as? Bool == true)
}

@Test func onlyTrafficCountsAsUseNotOpenConnections() {
    #expect(!SleepTimer.used(before: [:], now: [:]))
    #expect(SleepTimer.used(before: [:], now: ["a": 0]))
    #expect(!SleepTimer.used(before: ["a": 50], now: ["a": 50]))
    #expect(SleepTimer.used(before: ["a": 50, "b": 7], now: ["a": 50, "b": 8]))
    #expect(!SleepTimer.used(before: ["a": 50, "b": 7], now: ["a": 50]))
}

@Test func strayTrafficKeepsItAwakeOnlyBriefly() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var s = SleepTimer(now: t0)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 120) == .fellAsleep)
    #expect(s.update(appRunning: false, used: true, ready: true, now: t0 + 200) == .wokeUp)
    #expect(s.update(appRunning: false, used: true, ready: true, now: t0 + 220) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 249) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 250) == .fellAsleep)
    // An app that starts in between gets the full time again.
    #expect(s.update(appRunning: false, used: true, ready: true, now: t0 + 300) == .wokeUp)
    #expect(s.update(appRunning: true, used: false, ready: true, now: t0 + 310) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 429) == .none)
    #expect(s.update(appRunning: false, used: false, ready: true, now: t0 + 430) == .fellAsleep)
}
