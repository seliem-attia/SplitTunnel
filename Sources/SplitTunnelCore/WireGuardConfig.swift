import Darwin
import Foundation

/// A WireGuard client configuration as providers hand it out (wg-quick format).
public struct WireGuardConfig: Equatable, Sendable {
    public var privateKey: String
    public var addressV4: String
    public var addressV6: String?
    public var dns: [String]
    public var mtu: Int?
    public var publicKey: String
    public var presharedKey: String?
    public var endpointHost: String
    public var endpointPort: Int
    public var keepalive: Int?

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case missing(String)
        case invalid(String)

        public var description: String {
            switch self {
            case .missing(let k): return "The file has no \(k). Is it a WireGuard configuration?"
            case .invalid(let k): return "\(k) is not valid."
            }
        }
    }

    public static func parse(_ text: String) throws -> WireGuardConfig {
        var section = ""
        var iface: [String: String] = [:]
        var peer: [String: String] = [:]
        var peers = 0
        for raw in text.components(separatedBy: .newlines) {
            var line = raw
            if let hash = line.firstIndex(of: "#") { line = String(line[..<hash]) }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).lowercased()
                if section == "peer" { peers += 1 }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch section {
            case "interface":
                // Address and DNS may appear several times.
                if let old = iface[key], key == "address" || key == "dns" {
                    iface[key] = old + "," + value
                } else {
                    iface[key] = value
                }
            case "peer" where peers == 1:
                peer[key] = value
            default:
                break
            }
        }
        guard peers >= 1 else { throw ParseError.missing("[Peer] section") }

        guard let priv = iface["privatekey"] else { throw ParseError.missing("PrivateKey") }
        guard isKey(priv) else { throw ParseError.invalid("PrivateKey") }
        guard let pub = peer["publickey"] else { throw ParseError.missing("PublicKey") }
        guard isKey(pub) else { throw ParseError.invalid("PublicKey") }
        let psk = peer["presharedkey"]
        if let psk, !isKey(psk) { throw ParseError.invalid("PresharedKey") }

        guard let addrs = iface["address"] else { throw ParseError.missing("Address") }
        var v4: String?
        var v6: String?
        for a in addrs.split(separator: ",") {
            let ip = a.trimmingCharacters(in: .whitespaces).split(separator: "/").first.map(String.init) ?? ""
            if ip.contains(":") {
                guard isIPv6(ip) else { throw ParseError.invalid("Address") }
                v6 = v6 ?? ip
            } else if isIPv4(ip) { v4 = v4 ?? ip }
        }
        guard let v4 else { throw ParseError.missing("IPv4 address") }

        guard let ep = peer["endpoint"] else { throw ParseError.missing("Endpoint") }
        let (host, port) = try splitEndpoint(ep)

        let dns = (iface["dns"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { isIPv4($0) || isIPv6($0) } // search domains are allowed here, too
        let mtu = iface["mtu"].flatMap { Int($0) }
        if let mtu, !(576...9000).contains(mtu) { throw ParseError.invalid("MTU") }
        let keepalive = peer["persistentkeepalive"].flatMap { Int($0) }
        if let keepalive, !(0...65535).contains(keepalive) { throw ParseError.invalid("PersistentKeepalive") }

        return WireGuardConfig(privateKey: priv, addressV4: v4, addressV6: v6, dns: dns, mtu: mtu,
                               publicKey: pub, presharedKey: psk, endpointHost: host,
                               endpointPort: port, keepalive: keepalive)
    }

    static func splitEndpoint(_ ep: String) throws -> (String, Int) {
        var host = ep
        var portText = ""
        if ep.hasPrefix("["), let close = ep.firstIndex(of: "]") {
            host = String(ep[ep.index(after: ep.startIndex)..<close])
            let rest = ep[ep.index(after: close)...]
            portText = rest.hasPrefix(":") ? String(rest.dropFirst()) : ""
        } else if let colon = ep.lastIndex(of: ":") {
            host = String(ep[..<colon])
            portText = String(ep[ep.index(after: colon)...])
        }
        guard let port = Int(portText), (1...65535).contains(port), !host.isEmpty,
              host.allSatisfy({ $0.isLetter || $0.isNumber || ".-:_".contains($0) })
        else { throw ParseError.invalid("Endpoint") }
        return (host, port)
    }

    static func isKey(_ s: String) -> Bool {
        s.count == 44 && s.hasSuffix("=") && Data(base64Encoded: s)?.count == 32
    }

    static func isIPv6(_ s: String) -> Bool {
        var a = in6_addr()
        return inet_pton(AF_INET6, s, &a) == 1
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in
            guard let n = Int(p), String(n) == p else { return false }
            return (0...255).contains(n)
        }
    }
}

/// A WireGuard file imported into the helper. The name is shown in the menu.
public struct ServerInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var name: String
    public var endpoint: String
    public var id: String { name }

    public init(name: String, endpoint: String) {
        self.name = name
        self.endpoint = endpoint
    }

    /// Turns a file name or label into a safe server name: letters, digits, - and _ only.
    public static func sanitizedName(_ raw: String) -> String {
        var base = raw
        if base.lowercased().hasSuffix(".conf") { base = String(base.dropLast(5)) }
        let mapped = base.map { c -> Character in
            (c.isASCII && (c.isLetter || c.isNumber)) || c == "-" || c == "_" ? c : "-"
        }
        var name = String(mapped)
        while name.contains("--") { name = name.replacingOccurrences(of: "--", with: "-") }
        name = String(name.trimmingCharacters(in: CharacterSet(charactersIn: "-_")).prefix(40))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return name.isEmpty ? "server" : name
    }
}
