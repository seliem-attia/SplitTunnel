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

    /// All running processes with their executable paths.
    public static func all() -> [(pid: pid_t, path: String)] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return [] }
        var out: [(pid_t, String)] = []
        for pid in pids.prefix(Int(n)) where pid > 0 {
            if let p = path(of: pid) { out.append((pid, p)) }
        }
        return out
    }

    /// Processes whose executable lies inside one of the selected apps.
    public static func matching(_ settings: Settings) -> [(pid: pid_t, path: String)] {
        guard !settings.apps.isEmpty else { return [] }
        return all().filter { settings.isSelected(executable: $0.path) }
    }

    /// Kills every process of the selected apps at once. Returns the app names that were running.
    @discardableResult
    public static func quitSelected(_ settings: Settings) -> [String] {
        var names = Set<String>()
        for (pid, path) in matching(settings) {
            kill(pid, SIGKILL)
            if let app = settings.apps.first(where: { path.hasPrefix($0.pathPrefix) }) { names.insert(app.name) }
        }
        return names.sorted()
    }
}
