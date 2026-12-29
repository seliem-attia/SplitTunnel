import Darwin
import Foundation

/// Minimal blocking Unix domain socket helpers for the app ↔ helper channel.
public enum UnixSocket {
    public enum Failure: Error, CustomStringConvertible {
        case system(String, Int32)
        case notRunning
        case tooLarge
        case badResponse

        public var description: String {
            switch self {
            case .system(let what, let code): return "\(what): \(String(cString: strerror(code)))"
            case .notRunning: return "The helper is not running."
            case .tooLarge: return "Message too large."
            case .badResponse: return "The helper sent an unreadable answer."
            }
        }
    }

    public static let maxMessage = 4 * 1024 * 1024

    static func address(_ path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.prefix(raw.count - 1).enumerated() { raw[i] = b }
        }
        return addr
    }

    public static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            var sent = 0
            while sent < buf.count {
                let n = Darwin.write(fd, buf.baseAddress!.advanced(by: sent), buf.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Failure.system("write", errno)
                }
                sent += n
            }
        }
    }

    /// Reads one line (up to "\n") or until the peer closes.
    public static func readLine(_ fd: Int32) throws -> Data {
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw Failure.system("read", errno)
            }
            if n == 0 { break }
            if let nl = chunk[0..<n].firstIndex(of: 0x0A) {
                out.append(contentsOf: chunk[0..<nl])
                break
            }
            out.append(contentsOf: chunk[0..<n])
            if out.count > maxMessage { throw Failure.tooLarge }
        }
        return out
    }

    /// Sends one request and returns the answer. Used by the menu bar app.
    public static func call(_ request: HelperRequest, path: String = Paths.socket, timeout: Int = 20) throws -> HelperResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.system("socket", errno) }
        defer { close(fd) }
        setTimeout(fd, seconds: timeout)
        var addr = address(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            if errno == ENOENT || errno == ECONNREFUSED { throw Failure.notRunning }
            throw Failure.system("connect", errno)
        }
        var data = try HelperCoding.encoder().encode(request)
        data.append(0x0A)
        try writeAll(fd, data)
        let answer = try readLine(fd)
        guard let resp = try? HelperCoding.decoder().decode(HelperResponse.self, from: answer) else {
            throw Failure.badResponse
        }
        return resp
    }

    /// Creates a listening socket at path with the given file mode.
    public static func listen(path: String, mode: mode_t) throws -> Int32 {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.system("socket", errno) }
        var addr = address(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { close(fd); throw Failure.system("bind", errno) }
        chmod(path, mode)
        guard Darwin.listen(fd, 16) == 0 else { close(fd); throw Failure.system("listen", errno) }
        return fd
    }
}
