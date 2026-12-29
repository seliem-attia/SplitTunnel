import Foundation

/// Which way the app list works.
public enum RoutingMode: String, Codable, CaseIterable, Sendable {
    /// Only the selected apps go through the VPN, everything else uses the normal connection.
    case onlySelected
    /// Everything goes through the VPN except the selected apps.
    case allExceptSelected
}

/// One app chosen by the user, identified by the path of its bundle.
public struct AppEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var name: String
    public var path: String
    public var bundleID: String?
    public var id: String { path }

    public init(name: String, path: String, bundleID: String? = nil) {
        self.name = name
        self.path = path
        self.bundleID = bundleID
    }

    /// Paths of executables that belong to this app (the bundle and everything inside it).
    public var pathPrefix: String {
        path.hasSuffix("/") ? path : path + "/"
    }
}

public struct Settings: Codable, Equatable, Sendable {
    /// Protection on or off. Off: no tunnel, no firewall rules, the Mac is back to normal.
    public var enabled: Bool = false
    public var mode: RoutingMode = .onlySelected
    public var apps: [AppEntry] = []
    /// Server chosen by hand. nil: the fastest reachable server is picked automatically.
    public var fixedServer: String? = nil
    /// "Only selected" mode: while protection is on but the selected apps would not be
    /// protected (no server, firewall lifted after an engine failure), quit them and keep
    /// them closed. Recommended, closes the last gap. Protection switched off by the user
    /// leaves the apps alone.
    public var quitAppsWhenUnprotected: Bool = true
    /// Answer DNS through mihomo (fake-ip), so name lookups of tunneled apps are resolved
    /// inside the tunnel instead of by the system resolver on the normal connection.
    public var tunnelDNS: Bool = true
    /// "Only selected" mode: if the tunnel engine stays down this long, lift the firewall
    /// so the rest of the Mac gets back online (selected apps are quit first).
    /// 0 = never (default): the firewall stays closed until the engine is back, so not even
    /// a selected app started in the short moment before it is quit can leak.
    /// "All except selected" mode never lifts it on its own (fail closed).
    public var failOpenAfterSeconds: Int = 0

    public init() {}

    public static func load(from path: String) -> Settings {
        guard let data = FileManager.default.contents(atPath: path),
              let s = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return s
    }

    public func save(to path: String) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Checks what the helper relies on. Returns a readable problem or nil.
    public func validationError() -> String? {
        for app in apps {
            if !app.path.hasPrefix("/") { return "App path must be absolute: \(app.path)" }
            // mihomo rules are comma separated, a comma would split the rule.
            if app.path.contains(",") || app.path.contains("\n") {
                return "App paths with commas or line breaks are not supported: \(app.path)"
            }
            if app.path == "/" || app.path.split(separator: "/").count < 2 {
                return "App path is too broad: \(app.path)"
            }
        }
        if failOpenAfterSeconds != 0 && !(10...3600).contains(failOpenAfterSeconds) {
            return "failOpenAfterSeconds must be 0 (never) or 10 to 3600"
        }
        return nil
    }

    /// Does this executable path belong to one of the selected apps?
    public func isSelected(executable: String) -> Bool {
        apps.contains { executable.hasPrefix($0.pathPrefix) }
    }
}
