import Foundation

/// A command from the menu bar app to the helper. One JSON line per connection.
public struct HelperRequest: Codable, Sendable {
    public enum Command: String, Codable, Sendable {
        case status, getSettings, setSettings
        case listServers, importServer, removeServer, selectServer
        case pause, resume, exitIP, testServers
        /// Last lines of the engine log; the file itself is only readable for root.
        case engineLog
    }

    public var command: Command
    public var settings: Settings?
    public var name: String?
    public var content: String?
    public var minutes: Int?
    public var lines: Int?

    public init(_ command: Command, settings: Settings? = nil, name: String? = nil,
                content: String? = nil, minutes: Int? = nil, lines: Int? = nil) {
        self.command = command
        self.settings = settings
        self.name = name
        self.content = content
        self.minutes = minutes
        self.lines = lines
    }
}

public struct HelperResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var status: HelperStatus?
    public var settings: Settings?
    public var servers: [ServerInfo]?
    public var exitIP: String?
    public var delays: [String: Int]?
    public var text: String?

    public init(ok: Bool = true, error: String? = nil) {
        self.ok = ok
        self.error = error
    }

    public static func failure(_ message: String) -> HelperResponse { HelperResponse(ok: false, error: message) }
}

/// Overall state, shown by the menu bar icon.
public enum ProtectionState: String, Codable, Sendable {
    /// Protection switched off by the user.
    case off
    /// No WireGuard server imported yet.
    case needsServer
    /// Tunnel up and tested.
    case protected
    /// Starting or reconnecting; firewall closed, nothing leaks.
    case connecting
    /// Tunnel engine down or tunnel test failing. Firewall still closed.
    case degraded
    /// Tunnel engine down for too long, firewall lifted ("only selected" mode). Selected apps
    /// are quit and kept closed.
    case failedOpen
    /// The firewall rules cannot be enabled: a program could get past the tunnel. In "only
    /// selected" mode the selected apps are kept closed.
    case noFirewall
    /// Pause for a captive portal ("all except selected" mode).
    case paused
}

public struct AppTraffic: Codable, Equatable, Sendable, Identifiable {
    public var path: String
    public var connections: Int
    public var id: String { path }

    public init(path: String, connections: Int) {
        self.path = path
        self.connections = connections
    }
}

public struct HelperStatus: Codable, Equatable, Sendable {
    public var version: String = Paths.version
    public var state: ProtectionState = .off
    public var mode: RoutingMode = .onlySelected
    public var message: String? = nil
    /// Another VPN's tunnel interface holds a default route (conflict).
    public var foreignVPN: String? = nil
    /// Name lookups are answered inside the tunnel (nil: not checked yet or DNS option off).
    public var dnsThroughTunnel: Bool? = nil
    /// Selected apps that would not be recognised: running from another place than the one in
    /// the list, or missing there. Ready to show. Optional like every field added later: after
    /// an update the app must still understand the older helper, or it cannot update it.
    public var appProblems: [String]? = nil
    /// Nobody uses the VPN: the connection to the server sleeps until a selected app starts.
    /// The state stays `protected`, the rules and the firewall are active.
    public var sleeping: Bool? = nil
    public var engineRunning: Bool = false
    public var firewallActive: Bool = false
    public var tunnelOK: Bool? = nil
    public var currentServer: String? = nil
    public var fixedServer: String? = nil
    public var serverCount: Int = 0
    public var pausedUntil: Date? = nil
    /// Bytes through the VPN since the tunnel engine started, and the current rate.
    public var vpnBytes: Int64 = 0
    public var vpnRateDown: Int64 = 0
    public var vpnRateUp: Int64 = 0
    /// Open connections through the VPN, per app (executable path).
    public var vpnApps: [AppTraffic] = []
    /// Apps the helper quit to prevent a leak, with time.
    public var lastQuit: String? = nil
    public var lastQuitAt: Date? = nil
    public var engineRestartAt: Date? = nil
    public var updated: Date = Date()

    public init() {}
}

public enum HelperCoding {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}
