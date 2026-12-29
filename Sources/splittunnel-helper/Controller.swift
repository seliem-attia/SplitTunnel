import Darwin
import Foundation
import SplitTunnelCore

/// All decisions of the helper. Every public method takes the lock; the main loop calls
/// tick() once a second, the control socket calls handle() from its own threads.
final class Controller: @unchecked Sendable {
    private let lock = NSLock()
    private var settings = Settings.load(from: Paths.settingsFile)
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
    private var pausedUntil: Date?
    private var lastStats = Date.distantPast
    private var connBytes: [String: Int64] = [:]
    private var totalBytes: Int64 = 0
    // DNS redirect into the tunnel: checked after every engine start, switched off for this
    // run of the engine if lookups stop working (names then use the normal resolver).
    private var dnsRedirectBroken = false
    private var dnsCheckDue = true
    private var dnsCheckRunning = false
    private var wantDNSRedirect: Bool { settings.tunnelDNS && !dnsRedirectBroken }

    // Tunables
    private let testInterval: TimeInterval = 60
    private let testAfterFailure: TimeInterval = 15
    private let failsUntilDegraded = 2
    private let failsUntilRestart = 5
    private let restartSpacing: TimeInterval = 600

    init() {
        servers = ServerStore.load()
    }

    // MARK: - Main loop

    func tick() {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        // Woke from sleep (loop stood still): test the tunnel again soon.
        if now.timeIntervalSince(lastTick) > 20 { nextTunnelTest = now.addingTimeInterval(8) }
        lastTick = now
        if let p = pausedUntil, p <= now {
            pausedUntil = nil
            Log.write("pause ended")
            if engine.running { applySelections(); engine.api.closeAll() }
        }

        guard settings.enabled else { tickOff(); return }
        guard !servers.isEmpty else {
            stopEngine()
            Firewall.flush()
            enforceUnprotected()
            publish(.needsServer, message: "Import a WireGuard configuration to start.")
            return
        }

        // Firewall first: nothing leaves outside the tunnel while the engine (re)starts.
        if !failedOpen && (!Firewall.active() || Firewall.loadedDNSRedirect != wantDNSRedirect) {
            if !Firewall.load(dnsRedirect: wantDNSRedirect) {
                enforceUnprotected()
                publish(.degraded, message: "The firewall could not be enabled.")
                return
            }
            Log.write("firewall on")
        }

        if needsRestart || !engine.running {
            if !engine.running && !needsRestart { Log.write("engine exited, restarting") }
            needsRestart = false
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
                if Firewall.load(dnsRedirect: wantDNSRedirect) {
                    failedOpen = false
                    Log.write("engine back, firewall on again")
                }
            }
            applySelections()
            scheduleTunnelTest(now)
            scheduleDNSCheck()
            updateStats(now)
        } else {
            unhealthySince = unhealthySince ?? now
            let down = now.timeIntervalSince(unhealthySince!)
            if settings.mode == .onlySelected && settings.failOpenAfterSeconds > 0 && !failedOpen
                && down > TimeInterval(settings.failOpenAfterSeconds) {
                // Selected apps first, then give the rest of the Mac its connection back.
                quitSelected(reason: "tunnel engine down")
                Firewall.flush()
                failedOpen = true
                Log.write("engine down \(Int(down)) s: firewall lifted, selected apps kept closed")
            }
        }

        if failedOpen { enforceUnprotected() }

        let state: ProtectionState
        var message: String?
        if failedOpen {
            state = .failedOpen
            message = settings.quitAppsWhenUnprotected
                ? "The tunnel engine is down. Selected apps stay closed, the rest of the Mac uses the normal connection."
                : "The tunnel engine is down. Selected apps are NOT protected right now."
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

    /// Kill loop for the time the selected apps are not protected. Runs often, cheap.
    func enforceFast() {
        lock.lock()
        defer { lock.unlock() }
        if shouldBlockSelected() { quitSelected(reason: "not protected") }
    }

    private func shouldBlockSelected() -> Bool {
        guard settings.mode == .onlySelected, settings.quitAppsWhenUnprotected, !settings.apps.isEmpty else { return false }
        // Switched off by the user: leave the apps alone, that is a conscious choice.
        return settings.enabled && (servers.isEmpty || failedOpen)
    }

    private func enforceUnprotected() {
        if shouldBlockSelected() { quitSelected(reason: "not protected") }
    }

    private func tickOff() {
        if engine.running { stopEngine() }
        if Firewall.active() { Firewall.flush(); Log.write("firewall off") }
        failedOpen = false
        unhealthySince = nil
        pausedUntil = nil
        status.tunnelOK = nil
        enforceUnprotected()
        publish(.off, message: nil)
    }

    private func stopEngine() {
        engine.stop()
        needsRestart = true
        connBytes = [:]
        status.vpnRateDown = 0
        status.vpnRateUp = 0
        status.vpnApps = []
        status.currentServer = nil
    }

    private func quitSelected(reason: String) {
        let names = Processes.quitSelected(settings)
        if !names.isEmpty {
            status.lastQuit = names.joined(separator: ", ")
            status.lastQuitAt = Date()
            Log.write("quit \(status.lastQuit!) (\(reason))")
        }
    }

    /// Fixed server and the pause switch, re-applied after every engine start.
    private func applySelections() {
        let api = engine.api
        if let fixed = settings.fixedServer, servers.contains(where: { $0.name == fixed }) {
            if api.now(of: MihomoConfig.vpnGroup) != fixed { api.select(MihomoConfig.vpnGroup, fixed) }
        }
        if settings.mode == .allExceptSelected {
            let want = pausedUntil != nil ? "DIRECT" : MihomoConfig.vpnGroup
            if api.now(of: MihomoConfig.restGroup) != want { api.select(MihomoConfig.restGroup, want) }
        }
        status.currentServer = api.now(of: MihomoConfig.vpnGroup)
    }

    private func scheduleTunnelTest(_ now: Date) {
        guard !tunnelTestRunning, now >= nextTunnelTest else { return }
        tunnelTestRunning = true
        let api = engine.api
        Thread.detachNewThread { [weak self] in
            let delays = api.groupDelay(MihomoConfig.vpnGroup)
            let ok = delays.values.contains { $0 > 0 }
            let line = ok ? true : Network.directLineWorks()
            self?.finishTunnelTest(ok: ok, directLineOK: line)
        }
    }

    /// Looks up a fresh name through the system resolver. With the redirect working, the engine
    /// answers with an address from its fake-ip range. No answer: lookups would be stuck, so
    /// the redirect is dropped (fail safe for usability; addresses still only leave per rule).
    private func scheduleDNSCheck() {
        guard Firewall.loadedDNSRedirect, dnsCheckDue, !dnsCheckRunning else { return }
        dnsCheckRunning = true
        dnsCheckDue = false
        Thread.detachNewThread { [weak self] in
            let name = "dnscheck-\(UInt32.random(in: 100_000...999_999)).splittunnel.invalid"
            var result: [String] = []
            for _ in 0..<3 {
                result = Network.lookup(name: name, timeout: 5)
                if !result.isEmpty { break }
            }
            self?.finishDNSCheck(result)
        }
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
            Log.write("dns redirect gave \(addresses.isEmpty ? "no answer" : addresses.joined(separator: ",")): switched off until the next engine start")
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
        }
        connBytes = seen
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
        status.engineRunning = engine.running
        status.firewallActive = settings.enabled && !failedOpen && state != .needsServer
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
            do { try new.save(to: Paths.settingsFile) } catch { return .failure("Cannot save settings: \(error)") }
            chmod(Paths.settingsFile, 0o644)
            settings = new
            if needsEngineRestart(old, new) && new.enabled { needsRestart = true }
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
                needsRestart = true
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
                try? settings.save(to: Paths.settingsFile)
            }
            needsRestart = true
            Log.write("server removed: \(name)")
            r.servers = ServerStore.list()
        case .selectServer:
            if let name = req.name, !servers.contains(where: { $0.name == name }) { return .failure("Server not found.") }
            settings.fixedServer = req.name
            try? settings.save(to: Paths.settingsFile)
            if engine.running {
                if let name = req.name { engine.api.select(MihomoConfig.vpnGroup, name) } else { engine.api.clearFixed(MihomoConfig.vpnGroup) }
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
        case .exitIP, .testServers:
            break
        }
        r.status = status
        return r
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
