import Darwin
import Foundation
import SplitTunnelCore

enum Log {
    private static let lock = NSLock()
    private static var handle: FileHandle?

    static func open() {
        try? FileManager.default.createDirectory(atPath: Paths.logDir, withIntermediateDirectories: true)
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: Paths.helperLog))?[.size] as? Int, size > 2_000_000 {
            try? fm.removeItem(atPath: Paths.helperLog + ".1")
            try? fm.moveItem(atPath: Paths.helperLog, toPath: Paths.helperLog + ".1")
        }
        if !fm.fileExists(atPath: Paths.helperLog) {
            fm.createFile(atPath: Paths.helperLog, contents: nil, attributes: [.posixPermissions: 0o644])
        }
        handle = FileHandle(forWritingAtPath: Paths.helperLog)
        handle?.seekToEndOfFile()
    }

    static func write(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) \(text)\n"
        lock.lock()
        defer { lock.unlock() }
        if let handle, let data = line.data(using: .utf8) { handle.write(data) } else { FileHandle.standardError.write(Data(line.utf8)) }
    }
}

enum Shell {
    /// Runs a program and returns exit code and stdout. Never through a shell.
    @discardableResult
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 15) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (127, "") }
        let deadline = Date().addingTimeInterval(timeout)
        var data = Data()
        let reader = DispatchQueue(label: "shell.read")
        let done = DispatchSemaphore(value: 0)
        reader.async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); usleep(200_000); if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        _ = done.wait(timeout: .now() + 2)
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Talks to the mihomo controller on loopback.
final class MihomoAPI: @unchecked Sendable {
    var secret = ""

    func request(_ method: String, _ path: String, body: Any? = nil, timeout: TimeInterval = 2) -> (Int, Any?) {
        guard let url = URL(string: "http://\(Paths.apiHost):\(Paths.apiPort)\(path)") else { return (0, nil) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let sem = DispatchSemaphore(value: 0)
        var result: (Int, Any?) = (0, nil)
        let task = Self.session.dataTask(with: req) { data, resp, _ in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = data.flatMap { $0.isEmpty ? nil : try? JSONSerialization.jsonObject(with: $0) }
            result = (code, obj)
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 1) == .timedOut { task.cancel(); return (0, nil) }
        return result
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c)
    }()

    /// Engine up, TUN on and in rule mode.
    func healthy() -> Bool {
        let (code, obj) = request("GET", "/configs", timeout: 1.5)
        guard code == 200, let cfg = obj as? [String: Any] else { return false }
        let tun = (cfg["tun"] as? [String: Any])?["enable"] as? Bool ?? false
        return tun && (cfg["mode"] as? String)?.lowercased() == "rule"
    }

    func now(of group: String) -> String? {
        let (code, obj) = request("GET", "/proxies/\(group)")
        guard code == 200, let now = (obj as? [String: Any])?["now"] as? String else { return nil }
        return MihomoConfig.serverName(now)
    }

    @discardableResult
    func select(_ group: String, _ name: String) -> Bool {
        request("PUT", "/proxies/\(group)", body: ["name": name]).0 == 204
    }

    @discardableResult
    func selectServer(_ name: String) -> Bool {
        select(MihomoConfig.vpnGroup, MihomoConfig.proxyName(name))
    }

    @discardableResult
    func clearFixed(_ group: String) -> Bool {
        request("DELETE", "/proxies/\(group)").0 == 204
    }

    /// Delay per server in ms (0 = unreachable).
    func groupDelay(_ group: String) -> [String: Int] {
        let url = MihomoConfig.testURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let (code, obj) = request("GET", "/group/\(group)/delay?url=\(url)&timeout=5000", timeout: 8)
        guard code == 200, let d = obj as? [String: Any] else { return [:] }
        return Dictionary(d.compactMap { k, v in (v as? NSNumber).map { (MihomoConfig.serverName(k), $0.intValue) } },
                          uniquingKeysWith: { a, _ in a })
    }

    /// Close every open connection, so nothing keeps a route that no longer applies.
    @discardableResult
    func closeAll() -> Bool {
        request("DELETE", "/connections").0 == 204
    }

    func connections() -> [[String: Any]]? {
        let (code, obj) = request("GET", "/connections")
        guard code == 200 else { return nil }
        return ((obj as? [String: Any])?["connections"] as? [[String: Any]]) ?? []
    }
}

/// The pf anchor that keeps non-root traffic on the tunnel interface.
enum Firewall {
    private static var token: String?

    /// Rules currently loaded with the DNS redirect.
    private(set) static var loadedDNSRedirect = false

    /// Result of the last load, flush or check, without asking pf again.
    private(set) static var on = false
    /// This helper loaded the rules itself (others may be left from an older version).
    private(set) static var loaded = false

    static func load(dnsRedirect: Bool) -> Bool {
        let rules = PFRules.render(dnsRedirect: dnsRedirect)
        guard FileManager.default.createFile(atPath: Paths.pfRulesFile, contents: Data(rules.utf8),
                                             attributes: [.posixPermissions: 0o600]) else { return false }
        guard Shell.run("/sbin/pfctl", ["-a", Paths.pfAnchor, "-f", Paths.pfRulesFile]).code == 0 else { return false }
        loadedDNSRedirect = dnsRedirect
        loaded = true
        if token == nil || !enabled() {
            // -E takes our own reference, so pf stays on when another program that also uses it
            // releases its own; released again with -X when protection is switched off.
            let r = Shell.run("/sbin/pfctl", ["-E"])
            if let m = r.out.range(of: #"Token : (\d+)"#, options: .regularExpression) {
                token = String(r.out[m]).components(separatedBy: ": ").last
            }
        }
        return active()
    }

    static func flush() {
        Shell.run("/sbin/pfctl", ["-a", Paths.pfAnchor, "-F", "all"])
        loadedDNSRedirect = false
        on = false
        loaded = false
        if let t = token { Shell.run("/sbin/pfctl", ["-X", t]); token = nil }
    }

    static func enabled() -> Bool {
        Shell.run("/sbin/pfctl", ["-s", "info"]).out.contains("Status: Enabled")
    }

    /// pf on, anchor reachable from the main ruleset and our rules loaded.
    static func active() -> Bool {
        on = check()
        return on
    }

    private static func check() -> Bool {
        guard enabled() else { return false }
        guard Shell.run("/sbin/pfctl", ["-sr"]).out.contains("anchor \"com.apple/*\"") else { return false }
        return Shell.run("/sbin/pfctl", ["-a", Paths.pfAnchor, "-sr"]).out.contains("user != 0")
    }
}

enum Network {
    /// IPv4 addresses for a name through the system resolver, nil on timeout.
    static func lookup(name: String, timeout: Int) -> [String] {
        final class Box: @unchecked Sendable { var v: [String] = [] }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_STREAM
            var res: UnsafeMutablePointer<addrinfo>?
            if getaddrinfo(name, nil, &hints, &res) == 0, let first = res {
                var cur: UnsafeMutablePointer<addrinfo>? = first
                while let ai = cur {
                    if let sa = ai.pointee.ai_addr {
                        var sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(buf.count))
                        box.v.append(String(cString: buf))
                    }
                    cur = ai.pointee.ai_next
                }
                freeaddrinfo(first)
            }
            sem.signal()
        }
        return sem.wait(timeout: .now() + .seconds(timeout)) == .success ? box.v : []
    }

    /// Interface of the default route that is not our tunnel (en0, en1, ...).
    static func physicalInterface() -> String? {
        let out = Shell.run("/usr/sbin/netstat", ["-rn", "-f", "inet"]).out
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count >= 4, f[0] == "default", let dev = f.last, !dev.hasPrefix("utun"), !dev.hasPrefix("lo") {
                return String(dev)
            }
        }
        return nil
    }

    /// Is there a default route through another tunnel (another VPN app)?
    static func foreignVPN() -> String? {
        let out = Shell.run("/usr/sbin/netstat", ["-rn", "-f", "inet"]).out
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count >= 4, f[0] == "default" || f[0] == "0/1" || f[0] == "128.0/1",
               let dev = f.last, dev.hasPrefix("utun"), String(dev) != Paths.tunDevice {
                return String(dev)
            }
        }
        return nil
    }

    /// Does the normal connection work? Root may pass the firewall.
    static func directLineWorks() -> Bool {
        guard let dev = physicalInterface() else { return false }
        return Shell.run("/usr/bin/curl", ["-s", "-o", "/dev/null", "-m", "5", "--interface", dev,
                                           MihomoConfig.testURL], timeout: 8).code == 0
    }

    /// Public IP when leaving through the VPN group (local check listener).
    static func vpnExitIP() -> String? {
        let r = Shell.run("/usr/bin/curl", ["-s", "-m", "8", "--socks5-hostname",
                                            "\(Paths.apiHost):\(Paths.checkPort)",
                                            "https://api.ipify.org"], timeout: 10)
        let ip = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.code == 0 && !ip.isEmpty && ip.count < 46 ? ip : nil
    }
}
