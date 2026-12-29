import Darwin
import Foundation
import SplitTunnelCore

/// All decisions of the helper. Every public method takes the lock; the main loop calls
/// tick() once a second, the control socket calls handle() from its own threads.
final class Controller: @unchecked Sendable {
    private let lock = NSLock()
    private var settings = Settings()
    /// settings.json and its backup are unreadable: block instead of guessing.
    private var settingsDamaged = false
    private var servers: [(name: String, config: WireGuardConfig)] = []
    private let engine = Engine()
    private var status = HelperStatus()

    // Health tracking
    private var unhealthySince: Date?
    private var failedOpen = false
    private var tunnelFails = 0
    private var nextTunnelTest = Date()
    private var tunnelTestRunning = false
    private var lastRestart = Date.distantPast
    private var lastTick = Date()
    private var needsRestart = true
    private var quickExits = 0
    private var nextStart = Date.distantPast
    private var firewallFailed = false
    private var nextFirewallTry = Date.distantPast
    // Selected apps started from a place the rules do not cover.
    private let strays = StrayFinder()
    private var strayNotes: [String: (text: String, until: Date)] = [:]
    // Kill loop: has its own lock, so it keeps running while a tick waits for the engine.
    private let killLock = NSLock()
    private var killSettings: Settings?
    private var killed: (names: String, at: Date)?
    private var pausedUntil: Date?
    private var lastStats = Date.distantPast
    private var connBytes: [String: Int64] = [:]
    /// Those of them that belong to a program other than macOS' download service.
    private var appConns: Set<String> = []
    /// The VPN carried something since the last look.
    private var vpnUsed = false
    private var totalBytes: Int64 = 0
    private var sleep = SleepTimer()
    // DNS redirect into the tunnel: checked after every engine start, switched off for this
    // run of the engine if lookups stop working (names then use the normal resolver).
    private var dnsRedirectBroken = false
    private var dnsCheckDue = true
    private var dnsCheckRunning = false
    private var dnsRetryAt = Date.distantFuture
    private var wantDNSRedirect: Bool { settings.tunnelDNS && !dnsRedirectBroken }

    // Tunables
    private let testInterval: TimeInterval = 60
    private let testAfterFailure: TimeInterval = 15
    private let failsUntilDegraded = 2
    private let failsUntilRestart = 5
    private let restartSpacing: TimeInterval = 600

    init() {
        switch Settings.load(from: Paths.settingsFile, backup: Paths.settingsBackup) {
        case .ok(let s): settings = s
        case .none: break
        case .damaged:
            settingsDamaged = true
            Log.write("settings.json and its backup are damaged: internet blocked until new settings are saved")
        }
        servers = ServerStore.load()
        updateKillLoop()
    }

    private func persist() throws {
        try settings.save(to: Paths.settingsFile)
        chmod(Paths.settingsFile, 0o644)
        try? settings.save(to: Paths.settingsBackup)
        chmod(Paths.settingsBackup, 0o644)
        settingsDamaged = false
    }

    // MARK: - Main loop

    /// Wakes the main loop before its second is over.
    let wake = DispatchSemaphore(value: 0)

    /// Apps, mode or servers changed. The running engine still has the old rules: an app that was
    /// just added would go online with the real IP until the restart. So it is stopped, with the
    /// firewall closed, before the caller gets its answer; the main loop starts it with the new rules.
    private func rulesChanged() {
        needsRestart = true
        defer { wake.signal() }
        guard settings.enabled, !servers.isEmpty else { return }
        if !failedOpen { closeFirewall(Date(), dnsRedirect: wantDNSRedirect) }
        engine.stop()
        status.tunnelOK = nil
        tunnelFails = 0
        if !failedOpen && !firewallFailed { publish(.connecting, message: nil) }
    }

    /// Only the list of apps changed: exchange the rules without a restart, which would cut the
    /// connections of every program on the Mac. Then end the connections that began under the
    /// old rules: those of all selected apps, old and new, and everything inside the VPN.
    /// Anything unexpected falls back to the restart.
    private func appsChanged(from old: Settings) {
        guard settings.enabled, !needsRestart, !failedOpen, !firewallFailed, engine.running, engine.api.healthy(),
              engine.reload(settings: settings, servers: servers) else { rulesChanged(); return }
        var both = settings
        both.apps += old.apps
        let matcher = AppMatcher(both)
        var clean = false
        if let open = engine.api.connections() {
            clean = true
            for c in open {
                let path = ((c["metadata"] as? [String: Any])?["processPath"] as? String) ?? ""
                let inVPN = ((c["chains"] as? [String]) ?? []).contains(MihomoConfig.vpnGroup)
                guard inVPN || path.isEmpty || path == MihomoConfig.downloadDaemon || matcher.app(for: path) != nil else { continue }
                if let id = c["id"] as? String, engine.api.close(id) { continue }
                clean = false
            }
        }
        if !clean && !engine.api.closeAll() { rulesChanged(); return }
        Log.write("rules exchanged, engine kept running")
        connBytes = [:]
        appConns = []
        sleep.reset(now: Date())
        status.tunnelOK = nil
        tunnelFails = 0
        nextTunnelTest = Date()
        publish(.connecting, message: nil)
        wake.signal()
    }

    func tick() {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        // No program can be started any more: a fresh helper is the way out. launchd starts it
        // at once, and the firewall rules stay loaded meanwhile.
        if Firewall.unanswered >= 10 {
            Log.write("cannot start any program, restarting the helper")
            exit(1)
        }
        // Woke from sleep (loop stood still): test the tunnel again soon.
        if now.timeIntervalSince(lastTick) > 20 {
            nextTunnelTest = now.addingTimeInterval(8)
            dnsCheckDue = true
        }
        lastTick = now
        if let p = pausedUntil, p <= now {
            pausedUntil = nil
            Log.write("pause ended")
            if engine.running { applySelections(); engine.api.closeAll() }
        }

        if settingsDamaged {
            closeFirewall(now, dnsRedirect: false)
            publish(.degraded, message: "The settings file is damaged. The internet stays blocked until you choose your apps and switch protection on again.")
            return
        }
        guard settings.enabled else { tickOff(); return }
        guard !servers.isEmpty else {
            stopEngine()
            if settings.mode == .onlySelected {
                updateKillLoop()
                enforceFast()
                if Firewall.active() { Firewall.flush() }
                publish(.needsServer, message: "Import a WireGuard configuration to start.")
            } else {
                // Everything was meant to use the VPN: stay closed.
                closeFirewall(now, dnsRedirect: false)
                publish(.needsServer, message: "No VPN server left. The internet is blocked until you import one or switch protection off.")
            }
            return
        }

        // Firewall first: nothing leaves outside the tunnel while the engine (re)starts.
        if !failedOpen { closeFirewall(now, dnsRedirect: wantDNSRedirect) }

        if (needsRestart || !engine.running) && (needsRestart || now >= nextStart) {
            if !engine.running && !needsRestart {
                // Exits right after the start: wait longer each time instead of trying every second.
                let quick = engine.startedAt.map { now.timeIntervalSince($0) < 10 } ?? true
                quickExits = quick ? min(quickExits + 1, 5) : 0
                Log.write("engine exited, restarting")
            } else {
                quickExits = 0
            }
            nextStart = now.addingTimeInterval(quickExits == 0 ? 0 : TimeInterval(1 << quickExits))
            needsRestart = false
            sleep.reset(now: now)
            if engine.start(settings: settings, servers: servers) {
                dnsCheckDue = true
                dnsRedirectBroken = false
                status.dnsThroughTunnel = nil
                tunnelFails = 0
                status.tunnelOK = nil
                nextTunnelTest = now.addingTimeInterval(4)
            }
        }

        let healthy = engine.running && engine.api.healthy()
        if healthy {
            unhealthySince = nil
            if failedOpen {
                failedOpen = false
                nextFirewallTry = .distantPast
                closeFirewall(now, dnsRedirect: wantDNSRedirect)
                Log.write("engine back, firewall \(firewallFailed ? "failed" : "on again")")
            }
            if dnsRedirectBroken && now >= dnsRetryAt {
                dnsRedirectBroken = false
                dnsCheckDue = true
            }
            applySelections()
            updateSleep(now)
            scheduleTunnelTest(now)
            scheduleDNSCheck()
            updateStats(now)
        } else {
            unhealthySince = unhealthySince ?? now
            let down = now.timeIntervalSince(unhealthySince!)
            if settings.mode == .onlySelected && settings.failOpenAfterSeconds > 0 && !failedOpen
                && down > TimeInterval(settings.failOpenAfterSeconds) {
                // Selected apps first, then give the rest of the Mac its connection back.
                failedOpen = true
                updateKillLoop()
                enforceFast()
                Firewall.flush()
                Log.write("engine down \(Int(down)) s: firewall lifted, selected apps kept closed")
            }
        }

        updateKillLoop()
        enforceFast()
        checkStrays(now)

        let state: ProtectionState
        var message: String?
        if failedOpen {
            state = .failedOpen
            message = settings.quitAppsWhenUnprotected
                ? "The tunnel engine is down. Selected apps stay closed, the rest of the Mac uses the normal connection."
                : "The tunnel engine is down. Selected apps are NOT protected right now."
        } else if firewallFailed {
            state = .noFirewall
            if settings.mode == .allExceptSelected {
                message = "The firewall rules cannot be enabled, probably because another program replaced them. Apps could get past the VPN."
            } else if settings.quitAppsWhenUnprotected {
                message = "The firewall rules cannot be enabled, probably because another program replaced them. Selected apps are kept closed."
            } else {
                message = "The firewall rules cannot be enabled, probably because another program replaced them. Selected apps could get past the VPN."
            }
        } else if !healthy {
            state = engine.startedAt.map { now.timeIntervalSince($0) < 15 } == true ? .connecting : .degraded
            message = state == .degraded ? "The tunnel engine does not answer. Nothing leaves outside the VPN." : nil
        } else if pausedUntil != nil {
            state = .paused
        } else if status.tunnelOK == true {
            state = .protected
        } else if status.tunnelOK == nil || tunnelFails < failsUntilDegraded {
            state = .connecting
        } else {
            state = .degraded
            message = "No VPN server answers. Tunneled traffic is blocked, nothing leaks."
        }
        status.foreignVPN = state != .protected ? Network.foreignVPN() : nil
        publish(state, message: message)
    }

    /// Loads the rules if they are missing or differ. On failure `firewallFailed` is set and the
    /// selected apps are closed at once; it is tried again every few seconds.
    private func closeFirewall(_ now: Date, dnsRedirect: Bool) {
        if Firewall.loaded && Firewall.active() && Firewall.loadedDNSRedirect == dnsRedirect {
            firewallFailed = false
            return
        }
        if firewallFailed && now < nextFirewallTry { return }
        var ok = Firewall.load(dnsRedirect: dnsRedirect)
        // Selected apps are quit when this fails, so rule out a hiccup first (macOS reloads its
        // own rules now and then).
        for _ in 0..<2 where !ok && !firewallFailed {
            usleep(400_000)
            ok = Firewall.load(dnsRedirect: dnsRedirect)
        }
        if !ok && dnsRedirect && Firewall.load(dnsRedirect: false) {
            // The redirect is the only optional part. Try it again later.
            ok = true
            dnsRedirectBroken = true
            dnsRetryAt = now.addingTimeInterval(60)
            status.dnsThroughTunnel = false
            Log.write("dns redirect rules refused, loaded the firewall without them")
        }
        if ok {
            Log.write("firewall on")
        } else if !firewallFailed {
            Log.write("firewall could not be enabled")
        }
        firewallFailed = !ok
        nextFirewallTry = now.addingTimeInterval(5)
        updateKillLoop()
        enforceFast()
    }

    /// Kill loop for the time the selected apps are not protected. Runs often, cheap; does not
    /// need the main lock.
    func enforceFast() {
        killLock.lock()
        defer { killLock.unlock() }
        guard let s = killSettings else { return }
        let names = Processes.quitSelected(s)
        if !names.isEmpty {
            killed = (names.joined(separator: ", "), Date())
            Log.write("quit \(killed!.names) (not protected)")
        }
    }

    private func updateKillLoop() {
        killLock.lock()
        defer { killLock.unlock() }
        killSettings = shouldBlockSelected() ? settings : nil
        if let k = killed {
            status.lastQuit = k.names
            status.lastQuitAt = k.at
            killed = nil
        }
    }

    /// Copies of selected apps that no rule covers would use the normal connection.
    private func checkStrays(_ now: Date) {
        guard settings.mode == .onlySelected else {
            strayNotes = [:]
            status.appProblems = []
            return
        }
        var quit: [String] = []
        for s in strays.find(settings, now: now) {
            let temporary = s.bundle.contains("/AppTranslocation/")
            strayNotes[s.app.name] = (temporary
                ? "\(s.app.name) was started by macOS from a temporary place and would not be protected. Move it to the Applications folder and add it again."
                : "\(s.app.name) was started from \((s.bundle as NSString).deletingLastPathComponent), not from the place in the list, and would not be protected. Add this copy or start the other one.",
                now.addingTimeInterval(120))
            if settings.quitAppsWhenUnprotected && Processes.quit(s.pid) && !quit.contains(s.app.name) { quit.append(s.app.name) }
        }
        if !quit.isEmpty {
            status.lastQuit = quit.joined(separator: ", ")
            status.lastQuitAt = now
            Log.write("quit \(status.lastQuit!) (started from a place no rule covers)")
        }
        strayNotes = strayNotes.filter { note in note.value.until > now && settings.apps.contains { $0.name == note.key } }
        status.appProblems = strayNotes.keys.sorted().map { strayNotes[$0]!.text }
    }

    private func shouldBlockSelected() -> Bool {
        guard settings.mode == .onlySelected, settings.quitAppsWhenUnprotected, !settings.apps.isEmpty else { return false }
        // Switched off by the user: leave the apps alone, that is a conscious choice.
        return settings.enabled && (servers.isEmpty || failedOpen || firewallFailed)
    }

    private func tickOff() {
        if engine.running { stopEngine() }
        if Firewall.active() || Firewall.on { Firewall.flush(); Log.write("firewall off") }
        failedOpen = false
        firewallFailed = false
        strayNotes = [:]
        status.appProblems = []
        unhealthySince = nil
        pausedUntil = nil
        status.tunnelOK = nil
        updateKillLoop()
        publish(.off, message: nil)
    }

    private func stopEngine() {
        engine.stop()
        needsRestart = true
        connBytes = [:]
        appConns = []
        status.vpnRateDown = 0
        status.vpnRateUp = 0
        status.vpnApps = []
        status.currentServer = nil
    }

    /// Fixed server and the pause switch, re-applied after every engine start.
    private func applySelections() {
        let api = engine.api
        if let fixed = settings.fixedServer, servers.contains(where: { $0.name == fixed }) {
            if api.now(of: MihomoConfig.vpnGroup) != fixed { api.selectServer(fixed) }
        }
        if settings.mode == .allExceptSelected {
            let want = pausedUntil != nil ? "DIRECT" : MihomoConfig.vpnGroup
            if api.now(of: MihomoConfig.restGroup) != want { api.select(MihomoConfig.restGroup, want) }
        }
        status.currentServer = api.now(of: MihomoConfig.vpnGroup)
    }

    /// Lets the connection to the server sleep while no selected app runs and nothing uses it.
    /// The tests stop then, they are the only traffic left. Nothing else changes.
    private func updateSleep(_ now: Date) {
        guard settings.mode == .onlySelected else { sleep.reset(now: now); return }
        let running = Processes.selectedRunning(settings)
        let used = vpnUsed
        vpnUsed = false
        switch sleep.update(appRunning: running, used: used, ready: status.tunnelOK == true, now: now) {
        case .none: break
        case .fellAsleep:
            // Their program is gone. Left open, their keep-alives would go on using the
            // connection to the server. Connections of macOS stay: it would open them again
            // at once and wake the VPN.
            for id in appConns { _ = engine.api.close(id) }
            Log.write("no selected app runs: VPN connection asleep")
        case .wokeUp:
            Log.write("VPN connection awake (\(running ? "selected app started" : "traffic"))")
            // Say "protected" again only after a fresh test. A stray background download is not
            // worth a change of the icon, nor a test unless it goes on.
            nextTunnelTest = running ? now : now.addingTimeInterval(SleepTimer.strayDelay + 10)
            if running { status.tunnelOK = nil; tunnelFails = 0 }
        }
    }

    private func scheduleTunnelTest(_ now: Date) {
        guard !sleep.asleep, !tunnelTestRunning, now >= nextTunnelTest else { return }
        tunnelTestRunning = true
        let api = engine.api
        Thread.detachNewThread { [weak self] in autoreleasepool {
            let delays = api.groupDelay(MihomoConfig.vpnGroup)
            let ok = delays.values.contains { $0 > 0 }
            let line = ok ? true : Network.directLineWorks()
            self?.finishTunnelTest(ok: ok, directLineOK: line)
        } }
    }

    /// Looks up a fresh name through the system resolver. With the redirect working, the engine
    /// answers with an address from its fake-ip range. No answer: lookups would be stuck, so
    /// the redirect is dropped (fail safe for usability; addresses still only leave per rule).
    private func scheduleDNSCheck() {
        guard Firewall.loadedDNSRedirect, dnsCheckDue, !dnsCheckRunning else { return }
        dnsCheckRunning = true
        dnsCheckDue = false
        Thread.detachNewThread { [weak self] in autoreleasepool {
            let name = "dnscheck-\(UInt32.random(in: 100_000...999_999)).splittunnel.invalid"
            var result: [String] = []
            for _ in 0..<3 {
                result = Network.lookup(name: name, timeout: 5)
                if !result.isEmpty { break }
            }
            self?.finishDNSCheck(result)
        } }
    }

    private func finishDNSCheck(_ addresses: [String]) {
        lock.lock()
        defer { lock.unlock() }
        dnsCheckRunning = false
        let fake = addresses.contains { $0.hasPrefix("198.18.") || $0.hasPrefix("198.19.") }
        if fake {
            status.dnsThroughTunnel = true
            Log.write("dns through tunnel ok")
        } else {
            status.dnsThroughTunnel = false
            dnsRedirectBroken = true
            dnsRetryAt = Date().addingTimeInterval(1800)
            Log.write("dns redirect gave \(addresses.isEmpty ? "no answer" : addresses.joined(separator: ",")): switched off, next try in 30 min")
        }
    }

    private func finishTunnelTest(ok: Bool, directLineOK: Bool) {
        lock.lock()
        defer { lock.unlock() }
        tunnelTestRunning = false
        let now = Date()
        if ok {
            if status.tunnelOK != true { Log.write("tunnel ok via \(status.currentServer ?? "?")") }
            tunnelFails = 0
            status.tunnelOK = true
            nextTunnelTest = now.addingTimeInterval(testInterval)
            return
        }
        tunnelFails += 1
        if tunnelFails >= failsUntilDegraded {
            if status.tunnelOK != false { Log.write("tunnel test failed \(tunnelFails)x") }
            status.tunnelOK = false
        }
        nextTunnelTest = now.addingTimeInterval(testAfterFailure)
        // Tunnel dead for about a minute while the normal line works: rebuild all tunnels.
        if tunnelFails >= failsUntilRestart && directLineOK && now.timeIntervalSince(lastRestart) > restartSpacing {
            lastRestart = now
            status.engineRestartAt = now
            needsRestart = true
            tunnelFails = 0
            Log.write("tunnel dead, restarting engine")
        }
    }

    private func updateStats(_ now: Date) {
        let elapsed = now.timeIntervalSince(lastStats)
        guard elapsed >= 2 else { return }
        lastStats = now
        guard let conns = engine.api.connections() else { return }
        var seen: [String: Int64] = [:]
        var fromApps: Set<String> = []
        var down: Int64 = 0
        var up: Int64 = 0
        var perApp: [String: Int] = [:]
        for c in conns {
            guard let id = c["id"] as? String else { continue }
            let chains = (c["chains"] as? [String]) ?? []
            guard chains.contains(MihomoConfig.vpnGroup) else { continue }
            let d = (c["download"] as? NSNumber)?.int64Value ?? 0
            let u = (c["upload"] as? NSNumber)?.int64Value ?? 0
            let before = connBytes[id] ?? 0
            seen[id] = d + u
            let delta = max(0, (d + u) - before)
            totalBytes += delta
            // Split the new bytes by the connection's overall down/up share.
            if d + u > 0 {
                down += delta * d / (d + u)
                up += delta * u / (d + u)
            }
            let path = ((c["metadata"] as? [String: Any])?["processPath"] as? String) ?? ""
            perApp[appKey(path), default: 0] += 1
            if !path.isEmpty && path != MihomoConfig.downloadDaemon { fromApps.insert(id) }
        }
        if SleepTimer.used(before: connBytes, now: seen) { vpnUsed = true }
        connBytes = seen
        appConns = fromApps
        let secs = max(elapsed, 1)
        status.vpnRateDown = Int64(Double(down) / secs)
        status.vpnRateUp = Int64(Double(up) / secs)
        status.vpnBytes = totalBytes
        status.vpnApps = perApp.map { AppTraffic(path: $0.key, connections: $0.value) }
            .sorted { $0.connections > $1.connections }
    }

    /// Groups helper processes under their app bundle (".../Foo.app").
    private func appKey(_ path: String) -> String {
        if path.isEmpty { return "unknown" }
        if let r = path.range(of: ".app/") { return String(path[..<r.lowerBound]) + ".app" }
        return path
    }

    private func publish(_ state: ProtectionState, message: String?) {
        status.state = state
        status.mode = settings.mode
        status.message = message
        status.sleeping = state == .protected && sleep.asleep
        status.engineRunning = engine.running
        status.firewallActive = Firewall.on && !firewallFailed
        status.fixedServer = settings.fixedServer
        status.serverCount = servers.count
        status.pausedUntil = pausedUntil
        status.updated = Date()
    }

    // MARK: - Commands

    func handle(_ req: HelperRequest) -> HelperResponse {
        // Slow commands run without the lock.
        switch req.command {
        case .exitIP:
            var r = HelperResponse()
            r.exitIP = Network.vpnExitIP()
            if r.exitIP == nil { r.ok = false; r.error = "No answer through the VPN." }
            return r
        case .testServers:
            var r = HelperResponse()
            r.delays = engine.api.groupDelay(MihomoConfig.vpnGroup)
            return r
        default:
            break
        }

        lock.lock()
        defer { lock.unlock() }
        var r = HelperResponse()
        switch req.command {
        case .status:
            r.status = status
        case .getSettings:
            r.settings = settings
        case .setSettings:
            guard var new = req.settings else { return .failure("No settings given.") }
            if let e = new.validationError() { return .failure(e) }
            new.apps = new.apps.reduce(into: []) { acc, a in if !acc.contains(where: { $0.path == a.path }) { acc.append(a) } }
            let old = settings
            if new.enabled && !old.enabled && servers.isEmpty && !settingsDamaged {
                return .failure("Import a WireGuard configuration first, then switch protection on.")
            }
            settings = new
            do { try persist() } catch { settings = old; return .failure("Cannot save settings: \(error)") }
            updateKillLoop()
            if needsEngineRestart(old, new) {
                if !new.enabled { wake.signal() } else if onlyAppsDiffer(old, new) { appsChanged(from: old) } else { rulesChanged() }
            }
            if old.tunnelDNS != new.tunnelDNS { dnsRedirectBroken = false; status.dnsThroughTunnel = nil }
            if old.fixedServer != new.fixedServer && engine.running {
                if new.fixedServer == nil { engine.api.clearFixed(MihomoConfig.vpnGroup) }
            }
            if new.mode != .allExceptSelected { pausedUntil = nil }
            Log.write("settings: enabled=\(new.enabled) mode=\(new.mode.rawValue) apps=\(new.apps.count) dns=\(new.tunnelDNS)")
            r.settings = settings
        case .listServers:
            r.servers = servers.map { ServerInfo(name: $0.name, endpoint: "\($0.config.endpointHost):\($0.config.endpointPort)") }
        case .importServer:
            guard let content = req.content, content.utf8.count < 64_000 else { return .failure("No file content.") }
            do {
                let name = try ServerStore.importServer(name: req.name ?? "server", content: content)
                servers = ServerStore.load()
                rulesChanged()
                Log.write("server imported: \(name)")
                r.servers = ServerStore.list()
            } catch {
                return .failure("\(error)")
            }
        case .removeServer:
            guard let name = req.name, ServerStore.remove(name: name) else { return .failure("Server not found.") }
            servers = ServerStore.load()
            if settings.fixedServer == name {
                settings.fixedServer = nil
                try? persist()
            }
            rulesChanged()
            Log.write("server removed: \(name)")
            r.servers = ServerStore.list()
        case .selectServer:
            if let name = req.name, !servers.contains(where: { $0.name == name }) { return .failure("Server not found.") }
            settings.fixedServer = req.name
            try? persist()
            if engine.running {
                if let name = req.name { engine.api.selectServer(name) } else { engine.api.clearFixed(MihomoConfig.vpnGroup) }
            }
            r.settings = settings
        case .pause:
            guard settings.mode == .allExceptSelected else { return .failure("Pause is only used in “all except selected” mode.") }
            let m = min(max(req.minutes ?? 10, 1), 60)
            pausedUntil = Date().addingTimeInterval(TimeInterval(m * 60))
            Log.write("pause \(m) min")
            if engine.running { applySelections() }
            status.pausedUntil = pausedUntil
            status.state = .paused
        case .resume:
            pausedUntil = nil
            Log.write("resume")
            if engine.running {
                applySelections()
                // Connections opened during the pause went out directly; end them so they reconnect through the VPN.
                engine.api.closeAll()
            }
            status.pausedUntil = nil
        case .engineLog:
            r.text = Shell.run("/usr/bin/tail", ["-n", String(min(max(req.lines ?? 50, 1), 1000)), Paths.mihomoLog]).out
        case .exitIP, .testServers:
            break
        }
        r.status = status
        return r
    }

    private func onlyAppsDiffer(_ a: Settings, _ b: Settings) -> Bool {
        a.enabled && b.enabled && a.mode == .onlySelected && b.mode == .onlySelected && a.tunnelDNS == b.tunnelDNS
    }

    private func needsEngineRestart(_ a: Settings, _ b: Settings) -> Bool {
        a.enabled != b.enabled || a.mode != b.mode || a.apps != b.apps || a.tunnelDNS != b.tunnelDNS
    }

    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        engine.stop()
        // Keep the firewall when protection is on: a stopped helper must not open a leak.
        if !settings.enabled { Firewall.flush() }
        Log.write("helper stopped")
    }
}
