import Darwin
import Foundation
import SplitTunnelCore

/// Imported WireGuard files, root-only.
enum ServerStore {
    static func ensureDir() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Paths.serversDir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        chmod(Paths.serversDir, 0o700)
    }

    static func load() -> [(name: String, config: WireGuardConfig)] {
        ensureDir()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Paths.serversDir)) ?? []
        var out: [(String, WireGuardConfig)] = []
        for f in files.sorted() where f.hasSuffix(".conf") {
            let path = Paths.serversDir + "/" + f
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            do {
                out.append((String(f.dropLast(5)), try WireGuardConfig.parse(text)))
            } catch {
                Log.write("server \(f) skipped: \(error)")
            }
        }
        return out
    }

    static func list() -> [ServerInfo] {
        load().map { ServerInfo(name: $0.name, endpoint: "\($0.config.endpointHost):\($0.config.endpointPort)") }
    }

    static func importServer(name raw: String, content: String) throws -> String {
        let config = try WireGuardConfig.parse(content)
        ensureDir()
        guard Engine.accepts(config) else {
            throw WireGuardConfig.ParseError.invalid("The WireGuard file (the tunnel engine refuses it)")
        }
        var name = ServerInfo.sanitizedName(raw)
        let existing = Set(list().map(\.name))
        if existing.contains(name) {
            var k = 2
            while existing.contains("\(name)-\(k)") { k += 1 }
            name = "\(name)-\(k)"
        }
        let path = Paths.serversDir + "/" + name + ".conf"
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw UnixSocket.Failure.system("open", errno) }
        defer { close(fd) }
        try UnixSocket.writeAll(fd, Data(content.utf8))
        return name
    }

    static func remove(name: String) -> Bool {
        // Only names that exist: never a path from outside.
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Paths.serversDir)) ?? []
        guard files.contains(name + ".conf") else { return false }
        return (try? FileManager.default.removeItem(atPath: Paths.serversDir + "/" + name + ".conf")) != nil
    }
}

/// The mihomo process, supervised by the helper.
final class Engine: @unchecked Sendable {
    private var process: Process?
    private(set) var startedAt: Date?
    let api = MihomoAPI()

    var running: Bool { process?.isRunning ?? false }

    /// Lets mihomo check a configuration with only this server. One bad server would otherwise
    /// stop the whole engine, and with it the internet connection.
    static func accepts(_ wg: WireGuardConfig) -> Bool {
        var s = Settings()
        s.enabled = true
        let path = Paths.mihomoDir + "/check.json"
        try? FileManager.default.createDirectory(atPath: Paths.mihomoDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let data = try? MihomoConfig.render(MihomoConfig.build(settings: s, servers: [("check", wg)], secret: "check")) else { return false }
        unlink(path)
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        defer { unlink(path) }
        let written = (try? UnixSocket.writeAll(fd, data)) != nil
        close(fd)
        return written && Shell.run(Paths.mihomoBinary, ["-t", "-d", Paths.mihomoDir, "-f", path]).code == 0
    }

    private func writeConfig(settings: Settings, servers: [(name: String, config: WireGuardConfig)], secret: String) -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: Paths.mihomoDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try MihomoConfig.render(MihomoConfig.build(settings: settings, servers: servers, secret: secret))
            let fd = open(Paths.mihomoConfig, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            guard fd >= 0 else { Log.write("cannot write mihomo config"); return false }
            defer { close(fd) }
            try UnixSocket.writeAll(fd, data)
            return true
        } catch {
            Log.write("cannot write mihomo config: \(error)")
            return false
        }
    }

    /// Exchanges the rules of the running engine. The tunnel interface stays, so programs that
    /// have nothing to do with the change keep their connections. True once the new rules apply.
    func reload(settings: Settings, servers: [(name: String, config: WireGuardConfig)]) -> Bool {
        guard running, writeConfig(settings: settings, servers: servers, secret: api.secret) else { return false }
        return api.request("PUT", "/configs", body: ["path": Paths.mihomoConfig], timeout: 5).0 == 204
    }

    /// Writes a fresh config with a new secret and starts mihomo.
    func start(settings: Settings, servers: [(name: String, config: WireGuardConfig)]) -> Bool {
        stop()
        killStrays()
        var bytes = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&bytes, bytes.count)
        let secret = bytes.map { String(format: "%02x", $0) }.joined()
        guard writeConfig(settings: settings, servers: servers, secret: secret) else { return false }
        api.secret = secret

        rotateLog()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Paths.mihomoBinary)
        p.arguments = ["-d", Paths.mihomoDir, "-f", Paths.mihomoConfig]
        if let h = FileHandle(forWritingAtPath: Paths.mihomoLog) {
            h.seekToEndOfFile()
            p.standardOutput = h
            p.standardError = h
        }
        do {
            try p.run()
        } catch {
            Log.write("cannot start mihomo: \(error)")
            return false
        }
        process = p
        startedAt = Date()
        Log.write("engine started (pid \(p.processIdentifier), \(servers.count) servers, mode \(settings.mode.rawValue))")
        return true
    }

    func stop() {
        guard let p = process else { return }
        if p.isRunning {
            p.terminate() // SIGTERM: mihomo removes its routes and the TUN interface
            let deadline = Date().addingTimeInterval(5)
            while p.isRunning && Date() < deadline { usleep(50_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
            Log.write("engine stopped")
        }
        process = nil
        startedAt = nil
    }

    /// mihomo left over from a helper crash.
    private func killStrays() {
        for (pid, path) in Processes.all() where path == Paths.mihomoBinary {
            kill(pid, SIGTERM)
            usleep(500_000)
            kill(pid, SIGKILL)
            Log.write("stopped leftover engine \(pid)")
        }
    }

    private func rotateLog() {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: Paths.mihomoLog))?[.size] as? Int, size > 5_000_000 {
            try? fm.removeItem(atPath: Paths.mihomoLog + ".1")
            try? fm.moveItem(atPath: Paths.mihomoLog, toPath: Paths.mihomoLog + ".1")
        }
        if !fm.fileExists(atPath: Paths.mihomoLog) {
            fm.createFile(atPath: Paths.mihomoLog, contents: nil, attributes: [.posixPermissions: 0o600])
        }
    }
}
