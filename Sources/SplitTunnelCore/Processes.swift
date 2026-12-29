import Darwin
import Foundation

public enum Processes {
    /// Executable path of a process, or nil if it is gone or not readable.
    public static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    /// Owner of a process.
    public static func uid(of pid: pid_t) -> uid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbsi_uid
    }

    public static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return n > 0 ? pids.prefix(Int(n)).filter { $0 > 0 } : []
    }

    /// All running processes with their executable paths.
    public static func all() -> [(pid: pid_t, path: String)] {
        allPIDs().compactMap { pid in path(of: pid).map { (pid, $0) } }
    }

    /// Kills every process of the selected apps at once. Returns the app names that were running.
    @discardableResult
    public static func quitSelected(_ settings: Settings) -> [String] {
        guard !settings.apps.isEmpty else { return [] }
        let matcher = AppMatcher(settings)
        var names = Set<String>()
        for (pid, path) in all() {
            guard let app = matcher.app(for: path), quit(pid) else { continue }
            names.insert(app.name)
        }
        return names.sorted()
    }

    /// Is any process of a selected app running?
    public static func selectedRunning(_ settings: Settings) -> Bool {
        guard !settings.apps.isEmpty else { return false }
        let matcher = AppMatcher(settings)
        return allPIDs().contains { pid in path(of: pid).map { matcher.app(for: $0) != nil } ?? false }
    }

    /// Ends a process of a normal user account; system processes are never touched.
    @discardableResult
    public static func quit(_ pid: pid_t) -> Bool {
        guard let uid = uid(of: pid), uid >= 500 else { return false }
        return kill(pid, SIGKILL) == 0
    }

    /// The outermost bundle an executable lies in: ".../Foo.app/Contents/..." gives ".../Foo.app".
    public static func bundlePath(of executable: String) -> String? {
        guard let r = executable.range(of: ".app/", options: .caseInsensitive) else { return nil }
        return String(executable[..<r.upperBound].dropLast())
    }

    public static func bundleID(at bundle: String) -> String? {
        guard let data = FileManager.default.contents(atPath: bundle + "/Contents/Info.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["CFBundleIdentifier"] as? String
    }
}

/// Finds running copies of selected apps that the rules do not cover: started from another
/// folder, renamed or moved while running, or run by macOS from a temporary location
/// (an app opened straight from the Downloads folder).
public final class StrayFinder {
    public struct Stray: Equatable, Sendable {
        public let pid: pid_t
        public let app: AppEntry
        public let bundle: String
    }

    private var ids: [String: String] = [:]
    private var checked = Set<pid_t>()
    private var nextFullScan = Date.distantPast
    private var lastApps: [AppEntry] = []

    public init() {}

    /// Looks at new processes on every call and at all of them every few seconds (a running
    /// app can be renamed).
    public func find(_ settings: Settings, now: Date = Date()) -> [Stray] {
        var wanted: [String: AppEntry] = [:]
        for app in settings.apps {
            if let id = app.bundleID ?? Processes.bundleID(at: app.path) { wanted[id] = app }
        }
        guard !wanted.isEmpty else { return [] }
        if now >= nextFullScan || settings.apps != lastApps {
            nextFullScan = now.addingTimeInterval(10)
            lastApps = settings.apps
            checked = []
            ids = [:]
        }
        let pids = Processes.allPIDs()
        let fresh = pids.filter { !checked.contains($0) }
        checked = Set(pids)
        let matcher = AppMatcher(settings)
        var out: [Stray] = []
        for pid in fresh {
            guard let path = Processes.path(of: pid), let bundle = Processes.bundlePath(of: path),
                  matcher.app(for: path) == nil else { continue }
            let id = ids[bundle] ?? Processes.bundleID(at: bundle) ?? ""
            ids[bundle] = id
            if let app = wanted[id] {
                out.append(Stray(pid: pid, app: app, bundle: bundle))
                checked.remove(pid) // report it again as long as it runs
            }
        }
        return out
    }
}
