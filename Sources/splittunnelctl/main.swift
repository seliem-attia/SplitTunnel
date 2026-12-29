import AppKit
import Foundation
import SplitTunnelCore

// splittunnelctl: set up and check SplitTunnel from the command line.
// Talks to the helper over its socket, like the menu bar app; works for the logged-in user.
// Made for scripts and for AI assistants that install SplitTunnel for someone.

let usage = """
splittunnelctl \(Paths.version): command line control for SplitTunnel

Setup in one step
  apply <setup.json>|-      applies a setup file (see docs/setup.example.json; - reads stdin), then waits until protected
  export                    prints the current setup in the same format

Status
  status [--json]           protection state, server, mode, apps
  doctor                    checks the installation and explains problems
  wait [seconds]            waits until protected (default 60 s); exit 0 when protected
  leaktest [--json]         shows what a protected app reveals and tries to get past the firewall;
                            exit 0 only when every check passed

Apps
  apps [--all] [--json]     lists the selected apps; --all: every installed or running app
  add <app>...              adds apps: a path (/Applications/Foo.app), a name (Safari) or a bundle id
  remove <app>...           removes apps (same forms, or the name shown by `apps`)
  mode only|except          only these apps use the VPN | everything except these apps

VPN servers (WireGuard)
  servers                   lists imported servers
  import <file.conf>...     imports WireGuard configuration files
  remove-server <name>      removes a server
  use auto|<name>           fastest reachable server, or a fixed one
  ping                      measures the response time of every server

Protection
  on | off                  switches protection on or off
  pause [minutes]           pauses the VPN (only in "except" mode, for captive portals)
  resume                    ends a pause
  set dns on|off            resolve names of tunneled apps inside the tunnel (default on)
  set quit-apps on|off      quit selected apps while they would not be protected (default on)
  set fail-open never|<s>   "only" mode: lift the firewall after the engine is down this long
                            (default never: fail closed, nothing can leak)

Menu bar app
  preferences [--json]      notifications and open at login
  set notifications on|off  all notifications
  set start-notice on|off   confirm protection when a selected app starts
  set open-at-login on|off  show the shield after every start of the Mac (default on)

AI assistants
  mcp                       MCP server on stdin/stdout with a tool for everything above and below
                            (Claude Code: claude mcp add splittunnel -- /usr/local/bin/splittunnelctl mcp)

Helper
  install-helper            installs or updates the background service (asks for the admin password)
  uninstall                 removes it with all settings and servers (asks for the admin password)
  logs [lines] [helper|engine]
                            last lines of a log (default 50, helper)
  version                   versions of this tool and of the running helper

Exit codes: 0 ok, 1 error, 2 not protected or a check failed, 3 helper not running.
"""

// MARK: - Helpers

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(code)
}

func call(_ req: HelperRequest, timeout: Int = 20) -> HelperResponse {
    let r: HelperResponse
    do {
        r = try UnixSocket.call(req, timeout: timeout)
    } catch {
        if FileManager.default.fileExists(atPath: Paths.socket) {
            fail("the helper does not answer (\(error)). Check /Library/Logs/SplitTunnel/helper.log.", code: 3)
        }
        fail("the helper is not installed or not running. Run: splittunnelctl install-helper", code: 3)
    }
    if !r.ok { fail(r.error ?? "the helper refused the request.") }
    return r
}

func settings() -> Settings {
    guard let s = call(HelperRequest(.getSettings)).settings else { fail("no settings from the helper.") }
    return s
}

func save(_ s: Settings) {
    if let e = s.validationError() { fail(e) }
    _ = call(HelperRequest(.setSettings, settings: s))
}

func printJSON<T: Encodable>(_ value: T) {
    let e = HelperCoding.encoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let d = try? e.encode(value) { print(String(decoding: d, as: UTF8.self)) }
}

func onOff(_ v: String?) -> Bool {
    switch v?.lowercased() {
    case "on", "true", "yes", "1": return true
    case "off", "false", "no", "0": return false
    default: fail("expected on or off")
    }
}

let appDirs = ["/Applications", "/Applications/Utilities", "/System/Applications",
               "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]

/// Turns a path, an app name or a bundle id into an app entry.
func resolveApp(_ arg: String) -> AppEntry {
    var url: URL?
    if arg.hasPrefix("/") || arg.hasPrefix("~") {
        let p = (arg as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: p) { url = URL(fileURLWithPath: p) }
    } else {
        let wanted = arg.lowercased().hasSuffix(".app") ? arg.lowercased() : arg.lowercased() + ".app"
        outer: for dir in appDirs {
            for item in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where item.lowercased() == wanted {
                url = URL(fileURLWithPath: dir).appendingPathComponent(item)
                break outer
            }
        }
        if url == nil, arg.contains(".") { url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: arg) }
    }
    guard let url else { fail("app not found: \(arg). Give the full path, e.g. /Applications/Foo.app") }
    // Walk up from a file inside a bundle to the .app itself.
    var appURL = url.standardizedFileURL.resolvingSymlinksInPath()
    while appURL.pathExtension.lowercased() != "app" && appURL.path != "/" { appURL.deleteLastPathComponent() }
    if appURL.path == "/" { fail("\(arg) is not an app. Only .app bundles can be selected.") }
    let bundle = Bundle(url: appURL)
    let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
        ?? appURL.deletingPathExtension().lastPathComponent
    return AppEntry(name: name, path: appURL.path, bundleID: bundle?.bundleIdentifier)
}

func describe(_ st: HelperStatus, _ s: Settings) -> String {
    var lines: [String] = []
    let state: String
    switch st.state {
    case .off: state = "off"
    case .needsServer: state = "no VPN server imported"
    case .protected: state = "protected" + (st.sleeping == true ? ", VPN connection asleep until a selected app starts" : "")
    case .connecting: state = "connecting (firewall closed, nothing leaks)"
    case .degraded: state = "VPN not reachable (firewall closed, nothing leaks)"
    case .noFirewall: state = "firewall not active, " + (s.mode == .onlySelected && s.quitAppsWhenUnprotected ? "selected apps are kept closed" : "apps could get past the VPN")
    case .failedOpen: state = "engine down, firewall lifted, selected apps are kept closed"
    case .paused: state = "paused"
    }
    lines.append("State:    \(state)")
    if let m = st.message { lines.append("Note:     \(m)") }
    for p in st.appProblems ?? [] { lines.append("Warning:  \(p)") }
    if let f = st.foreignVPN { lines.append("Conflict: another VPN is active (\(f))") }
    lines.append("Mode:     " + (s.mode == .onlySelected ? "only the selected apps use the VPN" : "everything uses the VPN except the selected apps"))
    lines.append("Server:   \(st.currentServer ?? "-")" + (s.fixedServer == nil ? " (automatic)" : " (fixed)") + ", \(st.serverCount) imported")
    lines.append("Apps:     " + (s.apps.isEmpty ? "none" : s.apps.map(\.name).joined(separator: ", ")))
    lines.append("Engine:   \(st.engineRunning ? "running" : "stopped"), firewall \(st.firewallActive ? "active" : "inactive")")
    if s.tunnelDNS {
        switch st.dnsThroughTunnel {
        case true?: lines.append("DNS:      answered inside the tunnel")
        case false?: lines.append("DNS:      redirect failed, names use the normal DNS server (see helper.log)")
        case nil: lines.append("DNS:      not checked yet")
        }
    } else {
        lines.append("DNS:      normal DNS server (dns option off)")
    }
    return lines.joined(separator: "\n")
}

func findAppBundle() -> URL? {
    // This tool may sit inside the app (Contents/MacOS) or in the helper's bin folder.
    var candidates: [URL] = []
    let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    var u = me
    while u.path != "/" {
        if u.pathExtension == "app" { candidates.append(u); break }
        u.deleteLastPathComponent()
    }
    candidates.append(URL(fileURLWithPath: "/Applications/SplitTunnel.app"))
    candidates.append(URL(fileURLWithPath: NSHomeDirectory() + "/Applications/SplitTunnel.app"))
    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.seliem-attia.splittunnel") { candidates.append(u) }
    return candidates.first {
        FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Resources/helper/install-helper.sh").path)
    }
}

/// Runs a script as root. macOS asks for the password in its own window.
func runAsAdmin(_ shell: String, prompt: String) -> String {
    func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    let source = "do shell script \"\(esc(shell))\" with prompt \"\(esc(prompt))\" with administrator privileges"
    print("A password dialog opens on the Mac. The user enters the admin password there.")
    var err: NSDictionary?
    let out = NSAppleScript(source: source)?.executeAndReturnError(&err)
    if let err { fail(err[NSAppleScript.errorMessage] as? String ?? "cancelled") }
    return out?.stringValue ?? ""
}

let appID = "io.github.seliem-attia.splittunnel"

/// Only the app itself may register its login item, so it is asked to.
func loginItem(_ action: String) -> Bool {
    guard let app = findAppBundle() else { fail("SplitTunnel.app not found. Put it in /Applications first.") }
    let r = Shell.run(app.appendingPathComponent("Contents/MacOS/SplitTunnel").path, ["--login-item", action])
    switch r.out.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "on": return true
    case "off": return false
    default: fail("macOS did not change the login item. See System Settings > General > Login Items.")
    }
}

/// allowed, blocked (in System Settings), not asked or unknown.
func notificationAccess() -> String {
    guard let app = findAppBundle() else { return "unknown" }
    let out = Shell.run(app.appendingPathComponent("Contents/MacOS/SplitTunnel").path, ["--notification-access"]).out
    let first = out.split(separator: "\n").first.map(String.init) ?? ""
    return ["allowed", "blocked", "not asked"].contains(first) ? first : "unknown"
}

func appPreference(_ key: String) -> Bool {
    CFPreferencesAppSynchronize(appID as CFString)
    return CFPreferencesCopyAppValue(key as CFString, appID as CFString) as? Bool ?? true
}

struct AppInfo: Encodable {
    let name: String
    let path: String
    let bundleID: String?
    let selected: Bool
    let running: Bool
}

/// Installed apps (the usual folders, one level of subfolders) and whatever else is running.
func allApps(_ s: Settings) -> [AppInfo] {
    let fm = FileManager.default
    func real(_ p: String) -> String { AppEntry.realPath(p) ?? p }
    var paths: Set<String> = Set(s.apps.map(\.path))
    for dir in appDirs {
        for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
            let p = dir + "/" + item
            if item.hasSuffix(".app") { paths.insert(p); continue }
            for sub in (try? fm.contentsOfDirectory(atPath: p)) ?? [] where sub.hasSuffix(".app") { paths.insert(p + "/" + sub) }
        }
    }
    let running = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
        .compactMap { $0.bundleURL?.path }.filter { $0.hasSuffix(".app") && !$0.hasPrefix("/System/Library/") })
    paths.formUnion(running)
    let runningReal = Set(running.map(real))
    // The same app under two paths (a link and its target) is listed once.
    var seen = Set<String>()
    return paths.sorted().compactMap { p in
        guard seen.insert(real(p)).inserted else { return nil }
        return AppInfo(name: ((p as NSString).lastPathComponent as NSString).deletingPathExtension, path: p,
                       bundleID: Bundle(path: p)?.bundleIdentifier,
                       selected: s.apps.contains { $0.path == p || real($0.path) == real(p) },
                       running: runningReal.contains(real(p)))
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

func runLeakTest(json: Bool) -> Never {
    let s = settings()
    let vpnIP = (try? UnixSocket.call(HelperRequest(.exitIP), timeout: 15))?.exitIP
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: LeakTest.Result?
    Task {
        result = await LeakTest.run(settings: s, vpnIP: vpnIP)
        sem.signal()
    }
    sem.wait()
    guard let result else { fail("leak test did not finish") }
    if json {
        struct Out: Encodable { let passed: Bool; let result: String; let checks: [[String: String]] }
        printJSON(Out(passed: result.passed, result: result.passed ? "passed" : result.failed ? "failed" : "incomplete",
                      checks: result.checks.map { ["title": $0.title, "detail": $0.detail, "ok": $0.outcome == .passed ? "yes" : $0.outcome == .failed ? "no" : "unknown"] }))
    } else {
        for c in result.checks { print((c.outcome == .passed ? "PASS  " : c.outcome == .failed ? "FAIL  " : "????  ") + c.title + "\n      " + c.detail) }
        print(result.passed ? result.summary : (result.failed ? "Failed: " : "Not everything could be checked: ") + result.summary)
    }
    exit(result.passed ? 0 : 2)
}

/// The setup file: everything someone needs to describe, in one place.
struct SetupFile: Codable {
    var mode: String?            // "only" or "except"
    var apps: [String]?          // paths, names or bundle ids
    var servers: [String]?       // WireGuard .conf files, globs allowed (~/Downloads/wg/*.conf)
    var server: String?          // "auto" or a server name
    var dns: Bool?
    var quitApps: Bool?
    var failOpenSeconds: Int?
    var enabled: Bool?
}

func expandGlob(_ pattern: String) -> [String] {
    let p = (pattern as NSString).expandingTildeInPath
    var g = glob_t()
    defer { globfree(&g) }
    guard glob(p, 0, nil, &g) == 0 else { return [] }
    return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
}

// MARK: - Commands

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(usage); exit(0) }
args.removeFirst()
let json = args.contains("--json")
args.removeAll { $0 == "--json" }

switch command {
case "help", "-h", "--help":
    print(usage)

case "version", "--version":
    print("splittunnelctl \(Paths.version)")
    if let r = try? UnixSocket.call(HelperRequest(.status), timeout: 5), let v = r.status?.version {
        print("helper         \(v)" + (v == Paths.version ? "" : "  (differs: run splittunnelctl install-helper)"))
    } else {
        print("helper         not running")
    }

case "status":
    let st = call(HelperRequest(.status)).status ?? HelperStatus()
    let s = settings()
    if json {
        struct Out: Encodable { let status: HelperStatus; let settings: Settings }
        printJSON(Out(status: st, settings: s))
    } else {
        print(describe(st, s))
    }
    exit(st.state == .protected || st.state == .off ? 0 : 2)

case "doctor":
    var problems: [String] = []
    if !FileManager.default.fileExists(atPath: Paths.socket) {
        print("Helper:   not installed. Run: splittunnelctl install-helper")
        exit(3)
    }
    let st = call(HelperRequest(.status)).status ?? HelperStatus()
    let s = settings()
    print(describe(st, s))
    print("Versions: tool \(Paths.version), helper \(st.version)")
    if st.version != Paths.version { problems.append("Tool and helper versions differ. Run: splittunnelctl install-helper") }
    if st.serverCount == 0 { problems.append("No WireGuard server imported. Run: splittunnelctl import <file.conf>") }
    if s.apps.isEmpty { problems.append("No apps selected. Run: splittunnelctl add <app>") }
    if !s.enabled { problems.append("Protection is off. Run: splittunnelctl on") }
    if let f = st.foreignVPN { problems.append("Another VPN (\(f)) is active. Disconnect it; two VPNs on one Mac fight over the routes.") }
    if s.tunnelDNS && st.dnsThroughTunnel == false {
        problems.append("Name lookups do not go through the tunnel. Read /Library/Logs/SplitTunnel/helper.log and report it as an issue.")
    }
    problems += st.appProblems ?? []
    if s.enabled && st.state != .protected && st.state != .paused {
        problems.append("Not protected yet. Wait a few seconds (splittunnelctl wait), then read /Library/Logs/SplitTunnel/helper.log.")
    }
    print(problems.isEmpty ? "\nNo problems found." : "\nProblems:\n- " + problems.joined(separator: "\n- "))
    exit(problems.isEmpty ? 0 : 2)

case "wait":
    let limit = Int(args.first ?? "") ?? 60
    let start = Date()
    while Date().timeIntervalSince(start) < Double(limit) {
        if let st = (try? UnixSocket.call(HelperRequest(.status), timeout: 5))?.status {
            if st.state == .protected { print("protected via \(st.currentServer ?? "?")"); exit(0) }
            if st.state == .off { fail("protection is off. Run: splittunnelctl on", code: 2) }
            if st.state == .needsServer { fail("no server imported. Run: splittunnelctl import <file.conf>", code: 2) }
        }
        Thread.sleep(forTimeInterval: 2)
    }
    let st = (try? UnixSocket.call(HelperRequest(.status), timeout: 5))?.status
    fail("not protected after \(limit) s (state: \(st?.state.rawValue ?? "helper not answering")). \(st?.message ?? "")", code: 2)

case "apply":
    guard let path = args.first else { fail("apply <setup.json>") }
    let source = path == "-" ? FileHandle.standardInput.readDataToEndOfFile()
        : try? Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    guard let data = source else { fail("cannot read \(path)") }
    let setup: SetupFile
    do { setup = try JSONDecoder().decode(SetupFile.self, from: data) } catch { fail("\(path) is not a valid setup file: \(error)") }

    // Servers first: the helper needs at least one before protection can start.
    var confs: [String] = []
    for pattern in setup.servers ?? [] {
        let found = expandGlob(pattern)
        if found.isEmpty { fail("no file matches \(pattern)") }
        confs += found
    }
    let existing = Set((call(HelperRequest(.listServers)).servers ?? []).map(\.name))
    for conf in confs {
        let u = URL(fileURLWithPath: conf)
        let name = ServerInfo.sanitizedName(u.deletingPathExtension().lastPathComponent)
        if existing.contains(name) { print("server \(name) already imported"); continue }
        guard let text = try? String(contentsOf: u, encoding: .utf8) else { fail("cannot read \(conf)") }
        _ = call(HelperRequest(.importServer, name: u.deletingPathExtension().lastPathComponent, content: text))
        print("imported server \(name)")
    }

    var s = settings()
    switch setup.mode?.lowercased() {
    case nil: break
    case "only", "onlyselected": s.mode = .onlySelected
    case "except", "allexceptselected": s.mode = .allExceptSelected
    default: fail("mode must be only or except")
    }
    if let apps = setup.apps {
        s.apps = []
        for a in apps.map(resolveApp) where !s.apps.contains(where: { $0.path == a.path }) { s.apps.append(a) }
    }
    if let v = setup.dns { s.tunnelDNS = v }
    if let v = setup.quitApps { s.quitAppsWhenUnprotected = v }
    if let v = setup.failOpenSeconds { s.failOpenAfterSeconds = v }
    if let v = setup.enabled { s.enabled = v }
    save(s)
    if let server = setup.server {
        _ = call(HelperRequest(.selectServer, name: server.lowercased() == "auto" ? nil : ServerInfo.sanitizedName(server)))
    }
    print("applied: \(s.mode == .onlySelected ? "only" : "except") mode, apps: \(s.apps.map(\.name).joined(separator: ", "))")
    if s.enabled {
        let start = Date()
        while Date().timeIntervalSince(start) < 60 {
            if let st = (try? UnixSocket.call(HelperRequest(.status), timeout: 5))?.status, st.state == .protected {
                print("protected via \(st.currentServer ?? "?"). Next: splittunnelctl leaktest")
                exit(0)
            }
            Thread.sleep(forTimeInterval: 2)
        }
        fail("not protected after 60 s. Run: splittunnelctl doctor", code: 2)
    }

case "export":
    let s = settings()
    let out = SetupFile(mode: s.mode == .onlySelected ? "only" : "except",
                        apps: s.apps.map(\.path),
                        servers: nil,
                        server: s.fixedServer ?? "auto",
                        dns: s.tunnelDNS, quitApps: s.quitAppsWhenUnprotected,
                        failOpenSeconds: s.failOpenAfterSeconds, enabled: s.enabled)
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if let d = try? e.encode(out) { print(String(decoding: d, as: UTF8.self)) }

case "leaktest":
    runLeakTest(json: json)

case "apps":
    let s = settings()
    if args.contains("--all") {
        let all = allApps(s)
        if json { printJSON(all) } else {
            for a in all { print((a.selected ? "* " : "  ") + a.name + (a.running ? " (running)" : "") + "\t" + a.path) }
        }
    } else if json { printJSON(s.apps) } else { for a in s.apps { print("\(a.name)\t\(a.path)") } }

case "add":
    guard !args.isEmpty else { fail("add needs at least one app") }
    var s = settings()
    for a in args.map(resolveApp) where !s.apps.contains(where: { $0.path == a.path }) {
        s.apps.append(a)
        print("added \(a.name) (\(a.path))")
    }
    save(s)

case "remove":
    guard !args.isEmpty else { fail("remove needs at least one app") }
    var s = settings()
    for arg in args {
        let before = s.apps.count
        s.apps.removeAll { $0.name.lowercased() == arg.lowercased() || $0.path == arg || $0.bundleID == arg }
        if s.apps.count == before {
            let r = resolveApp(arg)
            s.apps.removeAll { $0.path == r.path }
        }
        print(s.apps.count < before ? "removed \(arg)" : "not in the list: \(arg)")
    }
    save(s)

case "mode":
    var s = settings()
    switch args.first?.lowercased() {
    case "only", "onlyselected": s.mode = .onlySelected
    case "except", "allexceptselected", "all-except": s.mode = .allExceptSelected
    default: fail("mode only|except")
    }
    save(s)
    print(s.mode == .onlySelected ? "only the selected apps use the VPN" : "everything uses the VPN except the selected apps")

case "servers":
    let list = call(HelperRequest(.listServers)).servers ?? []
    if json { printJSON(list) } else { for sv in list { print("\(sv.name)\t\(sv.endpoint)") } }

case "import":
    guard !args.isEmpty else { fail("import needs at least one .conf file") }
    for path in args {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { fail("cannot read \(path)") }
        let r = call(HelperRequest(.importServer, name: url.deletingPathExtension().lastPathComponent, content: text))
        print("imported \(url.lastPathComponent) (\(r.servers?.count ?? 0) servers now)")
    }

case "remove-server":
    guard let name = args.first else { fail("remove-server <name>") }
    _ = call(HelperRequest(.removeServer, name: name))
    print("removed \(name)")

case "use":
    guard let name = args.first else { fail("use auto|<name>") }
    _ = call(HelperRequest(.selectServer, name: name.lowercased() == "auto" ? nil : name))
    print(name.lowercased() == "auto" ? "fastest reachable server" : "fixed server \(name)")

case "ping":
    let delays = call(HelperRequest(.testServers), timeout: 30).delays ?? [:]
    if json { printJSON(delays) } else {
        for (k, v) in delays.sorted(by: { $0.key < $1.key }) { print("\(k)\t" + (v > 0 ? "\(v) ms" : "no answer")) }
    }

case "on", "off":
    var s = settings()
    s.enabled = command == "on"
    save(s)
    print("protection \(command)")

case "pause":
    let m = Int(args.first ?? "") ?? 10
    _ = call(HelperRequest(.pause, minutes: m))
    print("paused for \(m) min")

case "resume":
    _ = call(HelperRequest(.resume))
    print("resumed")

case "set":
    guard args.count == 2 else { fail("set dns|quit-apps|fail-open|notifications|start-notice|open-at-login <value>") }
    if let key = ["notifications": "notifications", "start-notice": "startNotice"][args[0]] {
        let on = onOff(args[1])
        CFPreferencesSetAppValue(key as CFString, on as CFBoolean, appID as CFString)
        guard CFPreferencesAppSynchronize(appID as CFString) else { fail("could not save the preference.") }
        print("\(args[0]) = \(on ? "on" : "off")")
        exit(0)
    }
    if args[0] == "open-at-login" {
        print("open-at-login = \(loginItem(onOff(args[1]) ? "on" : "off") ? "on" : "off")")
        exit(0)
    }
    var s = settings()
    switch args[0] {
    case "dns": s.tunnelDNS = onOff(args[1])
    case "quit-apps": s.quitAppsWhenUnprotected = onOff(args[1])
    case "fail-open":
        if ["never", "off", "0"].contains(args[1].lowercased()) { s.failOpenAfterSeconds = 0; break }
        guard let v = Int(args[1]), (10...600).contains(v) else { fail("fail-open needs never or 10 to 600 seconds") }
        s.failOpenAfterSeconds = v
    default: fail("unknown setting \(args[0])")
    }
    save(s)
    print("\(args[0]) = \(args[1])")

case "install-helper":
    guard let app = findAppBundle() else {
        fail("SplitTunnel.app not found. Put it in /Applications first.")
    }
    let res = app.appendingPathComponent("Contents/Resources/helper").path
    func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    let shell = "/bin/bash " + q(res + "/install-helper.sh") + " " + q(res)
    print(runAsAdmin(shell, prompt: "SplitTunnel needs your password to install its background service."))
    print("Helper installed from \(app.path).")

case "uninstall":
    // The installed copy belongs to root; the one in the app bundle could have been changed.
    let script = Paths.binDir + "/uninstall.sh"
    guard FileManager.default.fileExists(atPath: script) else { fail("the helper is not installed.") }
    print(runAsAdmin("/bin/bash '\(script)'", prompt: "SplitTunnel needs your password to remove its background service."))

case "preferences":
    struct Out: Encodable { let notifications: Bool; let startNotice: Bool; let openAtLogin: Bool; let macOSNotifications: String }
    let p = Out(notifications: appPreference("notifications"), startNotice: appPreference("startNotice"), openAtLogin: loginItem("status"), macOSNotifications: notificationAccess())
    if json { printJSON(p) } else {
        print("notifications\t\(p.notifications ? "on" : "off")\nstart-notice\t\(p.startNotice ? "on" : "off")\nopen-at-login\t\(p.openAtLogin ? "on" : "off")\nmacos-notifications\t\(p.macOSNotifications)")
    }

case "logs":
    let count = min(max(args.compactMap { Int($0) }.first ?? 50, 1), 1000)
    if args.contains("engine") {
        print(call(HelperRequest(.engineLog, lines: count)).text ?? "", terminator: "")
        exit(0)
    }
    let r = Shell.run("/usr/bin/tail", ["-n", String(count), Paths.helperLog])
    if r.code != 0 { fail("cannot read \(Paths.helperLog)") }
    print(r.out, terminator: "")

case "mcp":
    MCPServer().serve()

default:
    fail("unknown command \(command). Run splittunnelctl help")
}
exit(0)
