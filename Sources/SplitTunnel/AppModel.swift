import AppKit
import Foundation
import SplitTunnelCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

@MainActor
final class AppModel: ObservableObject {
    @Published var status: HelperStatus?
    @Published var settings = SplitTunnelCore.Settings()
    @Published var servers: [ServerInfo] = []
    @Published var helperReachable = false
    @Published var helperVersion: String?
    @Published var lastError: String?
    @Published var busy = false
    @Published var leakTest: LeakTest.Result?
    @Published var leakTestRunning = false
    @Published var delays: [String: Int] = [:]
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var timer: Timer?
    private var lastNotifiedQuit: Date?
    private var lastState: ProtectionState?
    private var lastAppProblems: [String] = []
    private var lastDNS: Bool?
    private var loadedOnce = false
    /// Last change made here; an answer from before it must not overwrite it.
    private var lastWrite = Date.distantPast
    /// Notifications are switched off for SplitTunnel in System Settings.
    @Published var notificationsBlocked = false
    private var lastStartNotice: [String: Date] = [:]
    /// When this process started; used to notice that the app was replaced on disk.
    private let launchDate = Date()
    /// The helper is updated together with the app: once per launch, automatically.
    private var helperUpdateAttempted = false

    /// Static state for screenshots (--snapshot), no helper, no timer.
    init(preview status: HelperStatus, settings: SplitTunnelCore.Settings, servers: [ServerInfo]) {
        self.status = status
        self.settings = settings
        self.servers = servers
        self.helperReachable = true
        self.helperVersion = status.version
        self.loadedOnce = true
    }

    init() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        refresh()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let path = app?.bundleURL?.resolvingSymlinksInPath().path
            MainActor.assumeIsolated { if let path { self?.appStarted(path) } }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var bundledHelperVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? Paths.version
    }

    var helperOutdated: Bool {
        guard let v = helperVersion else { return false }
        return v != bundledHelperVersion
    }

    // MARK: - Talking to the helper

    nonisolated private static func send(_ req: HelperRequest, timeout: Int = 20) async -> Result<HelperResponse, Error> {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                do { cont.resume(returning: .success(try UnixSocket.call(req, timeout: timeout))) } catch { cont.resume(returning: .failure(error)) }
            }
        }
    }

    func refresh() {
        Task {
            switch await Self.send(HelperRequest(.status), timeout: 5) {
            case .success(let r):
                helperReachable = true
                if let st = r.status {
                    helperVersion = st.version
                    notifyIfNeeded(st)
                    status = st
                }
                // Every time: splittunnelctl or an assistant may have changed something.
                loadedOnce = true
                await loadSettingsAndServers()
                if helperOutdated && !helperUpdateAttempted && !busy && !needsRelaunch {
                    helperUpdateAttempted = true
                    installHelper(prompt: L("SplitTunnel was updated. Enter your password to update its background service as well."))
                }
            case .failure:
                helperReachable = false
                helperVersion = nil
                status = nil
                loadedOnce = false
            }
        }
    }

    func loadSettingsAndServers() async {
        let asked = Date()
        if case .success(let r) = await Self.send(HelperRequest(.getSettings)), let s = r.settings,
           asked > lastWrite, !busy, s != settings { settings = s }
        if case .success(let r) = await Self.send(HelperRequest(.listServers)), let list = r.servers,
           asked > lastWrite, !busy, list != servers { servers = list }
    }

    private func run(_ req: HelperRequest, then: ((HelperResponse) -> Void)? = nil) {
        busy = true
        lastWrite = Date()
        Task {
            let result = await Self.send(req)
            busy = false
            lastWrite = Date()
            switch result {
            case .success(let r):
                if r.ok {
                    lastError = nil
                    if let s = r.settings { settings = s }
                    if let list = r.servers { servers = list }
                    if let st = r.status { status = st }
                    then?(r)
                } else {
                    lastError = r.error.map(L)
                    await loadSettingsAndServers()
                }
            case .failure(let e):
                lastError = "\(e)"
            }
            refresh()
        }
    }

    func save(_ new: SplitTunnelCore.Settings) {
        settings = new
        run(HelperRequest(.setSettings, settings: new))
    }

    func setEnabled(_ on: Bool) {
        var s = settings
        s.enabled = on
        save(s)
    }

    func setMode(_ mode: RoutingMode) {
        var s = settings
        s.mode = mode
        save(s)
    }

    // MARK: - Apps

    func chooseApps() {
        let panel = NSOpenPanel()
        panel.title = L("Choose apps")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        addApps(panel.urls)
    }

    func addApps(_ urls: [URL]) {
        var s = settings
        for url in urls {
            let path = url.resolvingSymlinksInPath().path
            guard !s.apps.contains(where: { $0.path == path }) else { continue }
            let name = FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
            s.apps.append(AppEntry(name: name, path: path, bundleID: Bundle(url: url)?.bundleIdentifier))
        }
        s.apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save(s)
    }

    func removeApp(_ app: AppEntry) {
        removeApps(paths: [app.path])
    }

    func removeApps(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        var s = settings
        s.apps.removeAll { paths.contains($0.path) }
        save(s)
    }

    /// Regular apps that are running now and not yet in the list.
    var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleURL != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .filter { app in !settings.apps.contains { $0.path == app.bundleURL!.resolvingSymlinksInPath().path } }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    func isRunning(_ app: AppEntry) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().path == app.path }
    }

    func connections(for app: AppEntry) -> Int {
        status?.vpnApps.first { $0.path == app.path }?.connections ?? 0
    }

    // MARK: - Servers

    func importServers() {
        let panel = NSOpenPanel()
        panel.title = L("Import WireGuard configuration")
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        importServers(urls: panel.urls)
    }

    func importServers(urls: [URL]) {
        for url in urls where url.pathExtension.lowercased() == "conf" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                lastError = L("The file could not be read.")
                continue
            }
            run(HelperRequest(.importServer, name: url.deletingPathExtension().lastPathComponent, content: text))
        }
    }

    func removeServer(_ s: ServerInfo) {
        run(HelperRequest(.removeServer, name: s.name))
    }

    func selectServer(_ name: String?) {
        run(HelperRequest(.selectServer, name: name))
    }

    func testServers() {
        Task {
            if case .success(let r) = await Self.send(HelperRequest(.testServers)) { delays = r.delays ?? [:] }
        }
    }

    // MARK: - Pause, login item

    func pause(minutes: Int) { run(HelperRequest(.pause, minutes: minutes)) }
    func resume() { run(HelperRequest(.resume)) }

    func refreshLoginItem() { launchAtLogin = SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = L("Could not change the login item: ") + error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        UserDefaults.standard.set(true, forKey: LoginItem.decidedKey)
    }

    // MARK: - Leak test

    func runLeakTest() {
        leakTestRunning = true
        leakTest = nil
        let settings = self.settings
        Task {
            var vpnIP: String?
            if case .success(let r) = await Self.send(HelperRequest(.exitIP), timeout: 15) { vpnIP = r.exitIP }
            let result = await LeakTest.run(settings: settings, vpnIP: vpnIP)
            leakTest = result
            leakTestRunning = false
            notify(title: result.title, body: result.summary)
        }
    }

    // MARK: - Helper installation

    /// The app bundle on disk is newer than this process (rebuilt or updated while running).
    /// macOS then refuses the administrator prompt, so ask for a relaunch first.
    var needsRelaunch: Bool {
        let exe = Bundle.main.executableURL?.path ?? ""
        guard let mod = (try? FileManager.default.attributesOfItem(atPath: exe))?[.modificationDate] as? Date else { return false }
        return mod > launchDate
    }

    func relaunch() {
        let url = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func installHelper(prompt: String? = nil) {
        if needsRelaunch {
            lastError = L("SplitTunnel was updated while it was running. Relaunch it, then try again.")
            return
        }
        guard let res = Bundle.main.resourceURL?.appendingPathComponent("helper"),
              FileManager.default.fileExists(atPath: res.appendingPathComponent("install-helper.sh").path) else {
            lastError = L("The helper files are missing from the app bundle.")
            return
        }
        let script = "/bin/bash " + shellQuote(res.appendingPathComponent("install-helper.sh").path) + " " + shellQuote(res.path)
        runAdmin(script, prompt: prompt ?? L("SplitTunnel needs your password to install its background service."))
    }

    func uninstallHelper() {
        // The installed copy belongs to root; the one in the app bundle could have been changed.
        let script = "/bin/bash " + shellQuote(Paths.binDir + "/uninstall.sh")
        runAdmin(script, prompt: L("SplitTunnel needs your password to remove its background service."))
    }

    private func runAdmin(_ command: String, prompt: String? = nil) {
        busy = true
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        let source = "do shell script \"" + esc(command) + "\""
            + (prompt.map { " with prompt \"" + esc($0) + "\"" } ?? "")
            + " with administrator privileges"
        DispatchQueue.global().async {
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            let message = err?[NSAppleScript.errorMessage] as? String
            Task { @MainActor in
                self.busy = false
                if let message, (err?[NSAppleScript.errorNumber] as? Int) != -128 { self.lastError = message }
                self.loadedOnce = false
                self.refresh()
            }
        }
    }

    private func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: - Notifications

    private func notifyIfNeeded(_ st: HelperStatus) {
        if let at = st.lastQuitAt, at != lastNotifiedQuit {
            if lastNotifiedQuit != nil || Date().timeIntervalSince(at) < 10 {
                notify(title: L("App closed to prevent a leak"),
                       body: String(format: L("%@ was quit because it would not have been protected."), st.lastQuit ?? ""))
            }
            lastNotifiedQuit = at
        }
        if let prev = lastState, prev != st.state {
            switch st.state {
            case .failedOpen:
                notify(title: L("VPN engine stopped"), body: L("Selected apps are kept closed until the tunnel is back."))
            case .noFirewall:
                notify(title: L("Firewall not active"), body: L(st.message ?? ""))
            case .degraded where prev == .protected:
                notify(title: L("VPN not reachable"), body: L("Tunneled traffic is blocked until a server answers. Nothing leaks."))
            case .protected where prev == .degraded || prev == .failedOpen || prev == .noFirewall:
                notify(title: L("Protected again"), body: st.currentServer ?? "")
            default:
                break
            }
        }
        lastState = st.state
        for p in st.appProblems ?? [] where !lastAppProblems.contains(p) {
            notify(title: L("App not protected"), body: L(p))
        }
        lastAppProblems = st.appProblems ?? []
        if settings.tunnelDNS, st.dnsThroughTunnel == false, lastDNS != false {
            notify(title: L("Name lookups leave the tunnel"), body: Self.dnsWarning)
        }
        lastDNS = st.dnsThroughTunnel
    }

    /// A selected app was started: say whether it is protected, once the tunnel has had time.
    private func appStarted(_ path: String) {
        guard UserDefaults.standard.object(forKey: "startNotice") as? Bool ?? true,
              settings.enabled, settings.mode == .onlySelected,
              let app = settings.apps.first(where: { $0.path == path || AppEntry.realPath($0.path) == AppEntry.realPath(path) }),
              Date().timeIntervalSince(lastStartNotice[path] ?? .distantPast) > 20 else { return }
        lastStartNotice[path] = Date()
        Task {
            for _ in 0..<10 {
                if let st = status, helperReachable, st.state == .protected, st.sleeping != true, Date().timeIntervalSince(st.updated) < 10 {
                    notify(title: String(format: L("%@ is protected"), app.name),
                           body: String(format: L("VPN active via %@. Connections past the VPN are blocked."), st.currentServer ?? "?"))
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            // Other states have their own notification.
            guard isRunning(app), status?.state == .degraded || status?.state == .connecting else { return }
            notify(title: String(format: L("%@ is offline for now"), app.name),
                   body: L("The VPN is not reachable. The app is blocked until it is back, nothing leaks."))
        }
    }

    func checkNotificationPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let blocked = s.authorizationStatus == .denied
            Task { @MainActor in self.notificationsBlocked = blocked }
        }
    }

    static let dnsWarning = L("Name lookups go to your normal DNS server right now: it sees which names are looked up. Your traffic and IP stay protected. SplitTunnel tries again on its own.")

    func notify(title: String, body: String) {
        guard UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: - Presentation

    var shieldLook: ShieldArt.Look { helperReachable ? ShieldArt.Look(status?.state) : .off }

    /// Set for screenshots: the shield is drawn as it looks at this moment.
    var frozenAnimation: Double?

    var stateColor: Color {
        switch status?.state {
        case .protected: return .green
        case .connecting: return .blue
        case .degraded, .paused: return .orange
        case .failedOpen, .noFirewall: return .red
        default: return .secondary
        }
    }

    /// One line under the state: server, traffic, pause or problem.
    var stateDetail: String {
        guard let st = status else { return "" }
        if let vpn = st.foreignVPN { return String(format: L("Another VPN (%@) is connected. Disconnect it, two VPNs at once do not work."), vpn) }
        if let msg = st.message { return L(msg) }
        if let until = st.pausedUntil { return String(format: L("Paused until %@"), until.formatted(date: .omitted, time: .shortened)) }
        if st.sleeping == true { return L("The VPN sleeps until a selected app starts.") }
        if st.state == .protected, let server = st.currentServer {
            return String(format: L("Server: %@"), server) + " · " + String(format: L("%@ total"), formatBytes(st.vpnBytes))
        }
        if st.state == .off { return L("Turn it on to protect the selected apps.") }
        return ""
    }

    var stateText: String {
        guard helperReachable else { return L("Helper not installed") }
        guard let st = status else { return L("Connecting to helper …") }
        switch st.state {
        case .off: return L("Protection off")
        case .needsServer: return L("No server imported")
        case .protected: return st.sleeping == true ? L("Ready") : L("Protected")
        case .connecting: return L("Connecting …")
        case .degraded: return L("VPN not reachable")
        case .failedOpen: return L("Tunnel engine stopped")
        case .noFirewall: return L("Firewall not active")
        case .paused: return L("Paused")
        }
    }
}

func formatBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}
