import Darwin
import Foundation

/// What the leak probe saw. The probe binary (`splittunnel-probe`) is always routed like a
/// selected app ("only these apps" mode) or like any other app ("everything except" mode):
/// in both cases its traffic must leave through the VPN. So it shows the internet from the
/// point of view of a protected app.
public struct ProbeReport: Codable, Equatable, Sendable {
    /// Public IPv4 seen by a web server (HTTPS).
    public var httpsIP: String?
    /// Public IPv4 seen by a STUN server over UDP (what WebRTC in a browser would reveal).
    public var stunIP: String?
    /// An IPv6 connection to the internet succeeded (must not: the tunnel is IPv4 only).
    public var ipv6Connected: Bool = false
    /// Physical interface used for the bypass checks (en0, ...).
    public var interface: String?
    /// TCP connection bound to the physical interface, past the tunnel, succeeded (must not).
    public var boundTCPConnected: Bool = false
    /// A TCP connection through the normal route worked (shows that TCP can be judged).
    public var controlTCPConnected: Bool = false
    /// UDP query bound to the physical interface got an answer (must not).
    public var boundUDPAnswered: Bool = false
    /// The same UDP query through the normal route got an answer (shows the server works).
    public var controlUDPAnswered: Bool = false
    /// Ping bound to the physical interface got an answer (must not).
    public var boundICMPAnswered: Bool = false
    /// IPv4 addresses a name lookup returned (fake-ip range 198.18.0.0/15 = resolved by the engine).
    public var dnsAddresses: [String] = []

    public init() {}

    public var dnsThroughEngine: Bool {
        !dnsAddresses.isEmpty && dnsAddresses.allSatisfy { $0.hasPrefix("198.18.") || $0.hasPrefix("198.19.") }
    }
}

public enum Probe {
    /// UDP servers that answer DNS on a non-standard port (so the DNS redirect does not
    /// catch them): OpenDNS on 5353, Quad9 on 9953.
    static let udpServers: [(String, UInt16)] = [("208.67.222.222", 5353), ("208.67.220.220", 5353), ("9.9.9.9", 9953)]
    static let stunServers: [(String, UInt16)] = [("stun.cloudflare.com", 3478), ("stun.l.google.com", 19302)]

    public static func run() -> ProbeReport {
        var r = ProbeReport()
        r.httpsIP = httpsIP()
        for (host, port) in stunServers {
            if let ip = stunMappedIP(host: host, port: port) { r.stunIP = ip; break }
        }
        r.ipv6Connected = tcpConnects(host: "2606:4700:4700::1111", port: 443, family: AF_INET6, boundTo: nil)
            || tcpConnects(host: "2001:4860:4860::8888", port: 443, family: AF_INET6, boundTo: nil)
        r.dnsAddresses = resolveV4("example.com")
        r.interface = physicalInterface()
        r.controlTCPConnected = tcpConnects(host: "1.1.1.1", port: 443, family: AF_INET, boundTo: nil)
        if let iface = r.interface {
            r.boundTCPConnected = tcpConnects(host: "1.1.1.1", port: 443, family: AF_INET, boundTo: iface)
            for (ip, port) in udpServers {
                if udpAnswered(ip: ip, port: port, boundTo: nil) {
                    r.controlUDPAnswered = true
                    r.boundUDPAnswered = udpAnswered(ip: ip, port: port, boundTo: iface)
                    break
                }
            }
            r.boundICMPAnswered = pingAnswered(ip: "1.1.1.1", boundTo: iface)
        }
        return r
    }

    // MARK: - Pieces

    static func httpsIP() -> String? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: cfg)
        for url in ["https://api.ipify.org", "https://ipv4.icanhazip.com"] {
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var out: String?
            session.dataTask(with: URL(string: url)!) { data, resp, _ in
                if let data, (resp as? HTTPURLResponse)?.statusCode == 200 {
                    let ip = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !ip.isEmpty && ip.count < 46 { out = ip }
                }
                sem.signal()
            }.resume()
            sem.wait()
            if let out { return out }
        }
        return nil
    }

    /// Default route's interface that is not a tunnel.
    public static func physicalInterface() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        p.arguments = ["-rn", "-f", "inet"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count >= 4, f[0] == "default", let dev = f.last, !dev.hasPrefix("utun"), !dev.hasPrefix("lo") {
                return String(dev)
            }
        }
        return nil
    }

    static func resolveV4(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return [] }
        defer { freeaddrinfo(first) }
        var out: [String] = []
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cur {
            if let sa = ai.pointee.ai_addr, ai.pointee.ai_family == AF_INET {
                var sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(buf.count))
                let s = String(cString: buf)
                if !out.contains(s) { out.append(s) }
            }
            cur = ai.pointee.ai_next
        }
        return out
    }

    private static func bind(_ fd: Int32, to iface: String, family: Int32) -> Bool {
        var idx = if_nametoindex(iface)
        guard idx != 0 else { return false }
        if family == AF_INET6 {
            return setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size)) == 0
        }
        return setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size)) == 0
    }

    private static func sockaddr4(_ ip: String, _ port: UInt16) -> sockaddr_in? {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return nil }
        return a
    }

    private static func setTimeouts(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Non-blocking connect with a timeout. True only if the TCP handshake completed.
    static func tcpConnects(host: String, port: UInt16, family: Int32, boundTo iface: String?, timeout: Int = 5) -> Bool {
        let fd = socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if let iface, !bind(fd, to: iface, family: family) { return false }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var rc: Int32
        if family == AF_INET6 {
            var a = sockaddr_in6()
            a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            a.sin6_family = sa_family_t(AF_INET6)
            a.sin6_port = port.bigEndian
            guard inet_pton(AF_INET6, host, &a.sin6_addr) == 1 else { return false }
            rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            guard var a = sockaddr4(host, port) else { return false }
            rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeout * 1000)) == 1 else { return false }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }

    /// Sends a DNS query for example.com over UDP and waits for any answer.
    static func udpAnswered(ip: String, port: UInt16, boundTo iface: String?) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if let iface, !bind(fd, to: iface, family: AF_INET) { return false }
        setTimeouts(fd, seconds: 3)
        guard var a = sockaddr4(ip, port) else { return false }
        var q: [UInt8] = [0x53, 0x54, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        for label in ["example", "com"] { q.append(UInt8(label.utf8.count)); q += Array(label.utf8) }
        q += [0x00, 0x00, 0x01, 0x00, 0x01]
        for _ in 0..<2 {
            let sent = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, q, q.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if sent < 0 { return false }
            var buf = [UInt8](repeating: 0, count: 1500)
            let n = recv(fd, &buf, buf.count, 0)
            if n >= 12 && buf[0] == 0x53 && buf[1] == 0x54 { return true }
        }
        return false
    }

    /// STUN binding request (RFC 5389), returns the XOR-MAPPED-ADDRESS.
    /// The socket first talks to a private address, as WebRTC and torrent programs do: what
    /// follows must take the VPN all the same.
    static func stunMappedIP(host: String, port: UInt16) -> String? {
        let addrs = resolveV4(host)
        guard let ip = addrs.first, var a = sockaddr4(ip, port) else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        setTimeouts(fd, seconds: 3)
        var txid = [UInt8](repeating: 0, count: 12)
        arc4random_buf(&txid, 12)
        if var local = sockaddr4("10.255.255.254", 9) {
            let one: [UInt8] = [0]
            _ = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, one, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            usleep(200_000)
        }
        let req: [UInt8] = [0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42] + txid
        for _ in 0..<2 {
            let sent = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, req, req.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if sent < 0 { return nil }
            var buf = [UInt8](repeating: 0, count: 1500)
            let n = recv(fd, &buf, buf.count, 0)
            guard n >= 20, buf[0] == 0x01, buf[1] == 0x01, Array(buf[8..<20]) == txid else { continue }
            var i = 20
            while i + 4 <= n {
                let type = Int(buf[i]) << 8 | Int(buf[i + 1])
                let len = Int(buf[i + 2]) << 8 | Int(buf[i + 3])
                let v = i + 4
                if (type == 0x0020 || type == 0x0001), len >= 8, v + 8 <= n, buf[v + 1] == 0x01 {
                    var o = Array(buf[(v + 4)..<(v + 8)])
                    if type == 0x0020 { o = zip(o, [0x21, 0x12, 0xA4, 0x42]).map { $0 ^ $1 } }
                    return o.map(String.init).joined(separator: ".")
                }
                i = v + ((len + 3) & ~3)
            }
        }
        return nil
    }

    /// ICMP echo over a non-privileged ICMP socket, bound to an interface.
    static func pingAnswered(ip: String, boundTo iface: String) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard bind(fd, to: iface, family: AF_INET) else { return false }
        setTimeouts(fd, seconds: 2)
        guard var a = sockaddr4(ip, 0) else { return false }
        var pkt: [UInt8] = [8, 0, 0, 0, 0x53, 0x54, 0x00, 0x01] + Array("splittunnel".utf8)
        var sum: UInt32 = 0
        for i in stride(from: 0, to: pkt.count, by: 2) {
            sum += UInt32(pkt[i]) << 8 | UInt32(i + 1 < pkt.count ? pkt[i + 1] : 0)
        }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        let ck = ~UInt16(sum)
        pkt[2] = UInt8(ck >> 8)
        pkt[3] = UInt8(ck & 0xFF)
        for _ in 0..<2 {
            let sent = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, pkt, pkt.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if sent < 0 { return false }
            var buf = [UInt8](repeating: 0, count: 1500)
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0 { return true }
        }
        return false
    }
}
