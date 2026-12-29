import Darwin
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

    /// The prefix in every spelling the kernel may report. The engine compares bytes, but a
    /// name with an accent can be stored composed or decomposed, and a path can lead through
    /// a link. `resolve` returns the real path of an existing file.
    public func pathPrefixes(resolve: (String) -> String? = AppEntry.realPath) -> [String] {
        var out: [String] = []
        for p in [path, resolve(path) ?? path] {
            for s in [p, p.precomposedStringWithCanonicalMapping, p.decomposedStringWithCanonicalMapping] {
                let prefix = s.hasSuffix("/") ? s : s + "/"
                // Swift treats both spellings as equal, so compare the bytes.
                if !out.contains(where: { Array($0.utf8) == Array(prefix.utf8) }) { out.append(prefix) }
            }
        }
        return out
    }

    public static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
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

    /// Missing keys get their default: a file from an older or newer version must never be
    /// read as "protection off, no apps".
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        mode = try c.decodeIfPresent(RoutingMode.self, forKey: .mode) ?? d.mode
        apps = try c.decodeIfPresent([AppEntry].self, forKey: .apps) ?? d.apps
        fixedServer = try c.decodeIfPresent(String.self, forKey: .fixedServer)
        quitAppsWhenUnprotected = try c.decodeIfPresent(Bool.self, forKey: .quitAppsWhenUnprotected) ?? d.quitAppsWhenUnprotected
        tunnelDNS = try c.decodeIfPresent(Bool.self, forKey: .tunnelDNS) ?? d.tunnelDNS
        failOpenAfterSeconds = try c.decodeIfPresent(Int.self, forKey: .failOpenAfterSeconds) ?? d.failOpenAfterSeconds
    }

    public enum LoadResult: Equatable, Sendable {
        case ok(Settings)
        /// No file yet: a fresh installation.
        case none
        /// A file exists but cannot be read, and neither can the backup.
        case damaged
    }

    public static func load(from path: String, backup: String? = nil) -> LoadResult {
        var found = false
        for p in [path, backup].compactMap({ $0 }) where FileManager.default.fileExists(atPath: p) {
            found = true
            if let data = FileManager.default.contents(atPath: p),
               let s = try? JSONDecoder().decode(Settings.self, from: data) { return .ok(s) }
        }
        return found ? .damaged : .none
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
            // Only bundles: the rule covers everything inside, and the helper quits processes of
            // these paths as root.
            if !app.path.lowercased().hasSuffix(".app") {
                return "Only apps (.app) can be selected: \(app.path)"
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
        app(for: executable) != nil
    }

    public func app(for executable: String) -> AppEntry? {
        AppMatcher(self).app(for: executable)
    }
}

/// Decides quickly, for many processes, which selected app an executable belongs to.
public struct AppMatcher: Sendable {
    private let entries: [(app: AppEntry, prefixes: [String])]

    public init(_ settings: Settings) {
        entries = settings.apps.map { ($0, $0.pathPrefixes()) }
    }

    public func app(for executable: String) -> AppEntry? {
        entries.first { $0.prefixes.contains { executable.hasPrefix($0) } }?.app
    }
}
