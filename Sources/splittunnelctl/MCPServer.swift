import Foundation
import SplitTunnelCore

/// stdin/stdout loop for `splittunnelctl mcp`. Every call runs this same tool as a child
/// process, several at a time: waiting for a password does not block a status question.
final class MCPServer: @unchecked Sendable {
    private let lock = NSLock()
    private var running: [String: Process] = [:]
    private var cancelled: Set<String> = []

    func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        while let line = readLine(strippingNewline: true) {
            let data = Data(line.utf8)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if let id = MCP.cancelled(data) {
                lock.lock()
                if let p = running[id] { cancelled.insert(id); p.terminate() }
                lock.unlock()
                continue
            }
            lock.lock(); pending += 1; lock.unlock()
            Thread.detachNewThread { autoreleasepool { self.handle(data) } }
        }
        // stdin closed: the assistant is gone. Give quick calls a moment, stop the rest.
        for _ in 0..<20 where !idle { usleep(100_000) }
        lock.lock()
        running.values.forEach { $0.terminate() }
        lock.unlock()
        exit(0)
    }

    private var pending = 0
    private var idle: Bool { lock.lock(); defer { lock.unlock() }; return pending == 0 }

    private func handle(_ data: Data) {
        let id = MCP.requestID(data) ?? ""
        let answer = MCP.answer(data) { self.run($0, id: id) }
        lock.lock()
        defer { pending -= 1; lock.unlock() }
        if cancelled.remove(id) != nil { return }
        if let answer { FileHandle.standardOutput.write(answer + Data("\n".utf8)) }
    }

    private func run(_ call: MCP.Call, id: String) -> MCP.Output {
        guard let me = Bundle.main.executableURL else { return .init(code: 1, text: "cannot find splittunnelctl") }
        let p = Process()
        p.executableURL = me
        p.arguments = call.arguments
        let out = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = input
        lock.lock()
        do { try p.run() } catch { lock.unlock(); return .init(code: 1, text: "cannot start splittunnelctl") }
        running[id] = p
        lock.unlock()
        if let text = call.input { try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8)) }
        try? input.fileHandleForWriting.close()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        try? out.fileHandleForReading.close()
        lock.lock(); running[id] = nil; lock.unlock()
        return .init(code: p.terminationStatus, text: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
