import Darwin
import Foundation
import SplitTunnelCore

// SplitTunnel helper: runs as root (LaunchDaemon), owns the firewall anchor and the
// mihomo tunnel engine, and answers the menu bar app on a local socket.

// Dry run for tests and debugging, no root needed:
//   splittunnel-helper --render-config settings.json server1.conf [server2.conf ...]
if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--render-config" {
    let args = CommandLine.arguments
    guard case .ok(let s) = Settings.load(from: args[2]) else {
        FileHandle.standardError.write(Data("\(args[2]): not a settings file\n".utf8))
        exit(1)
    }
    var servers: [(name: String, config: WireGuardConfig)] = []
    for path in args[3...] {
        do {
            let text = try String(contentsOfFile: path, encoding: .utf8)
            servers.append((ServerInfo.sanitizedName((path as NSString).lastPathComponent), try WireGuardConfig.parse(text)))
        } catch {
            FileHandle.standardError.write(Data("\(path): \(error)\n".utf8))
            exit(1)
        }
    }
    let data = try MihomoConfig.render(MihomoConfig.build(settings: s, servers: servers, secret: "dry-run"))
    FileHandle.standardOutput.write(data)
    exit(0)
}

guard getuid() == 0 else {
    FileHandle.standardError.write(Data("splittunnel-helper must run as root (it is started by launchd).\n".utf8))
    exit(1)
}

if CommandLine.arguments.contains("--version") {
    print(Paths.version)
    exit(0)
}

umask(0o022)
Log.open()
Log.write("helper \(Paths.version) starting")

let controller = Controller()

/// Owner of /dev/console = the user logged in at the screen.
func consoleUID() -> uid_t? {
    var st = stat()
    return stat("/dev/console", &st) == 0 ? st.st_uid : nil
}

func serve(_ fd: Int32) {
    defer { close(fd) }
    UnixSocket.setTimeout(fd, seconds: 30)
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0 else { return }
    let allowed = uid == 0 || uid == consoleUID()
    var response: HelperResponse
    if !allowed {
        response = .failure("Only the user at the screen may control SplitTunnel.")
    } else if let line = try? UnixSocket.readLine(fd),
              let req = try? HelperCoding.decoder().decode(HelperRequest.self, from: line) {
        response = controller.handle(req)
    } else {
        response = .failure("Unreadable request.")
    }
    if var data = try? HelperCoding.encoder().encode(response) {
        data.append(0x0A)
        try? UnixSocket.writeAll(fd, data)
    }
}

let listener: Int32
do {
    listener = try UnixSocket.listen(path: Paths.socket, mode: 0o666)
} catch {
    Log.write("cannot open control socket: \(error)")
    exit(1)
}

Thread.detachNewThread {
    while true {
        let fd = accept(listener, nil, nil)
        if fd < 0 { if errno == EINTR { continue }; usleep(100_000); continue }
        Thread.detachNewThread { autoreleasepool { serve(fd) } }
    }
}

// Fast kill loop for selected apps while they are not protected.
Thread.detachNewThread {
    while true {
        autoreleasepool { controller.enforceFast() }
        usleep(300_000)
    }
}

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
    src.setEventHandler {
        controller.shutdown()
        unlink(Paths.socket)
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

Thread.detachNewThread {
    while true {
        autoreleasepool { controller.tick() }
        _ = controller.wake.wait(timeout: .now() + 1)
    }
}

dispatchMain()
