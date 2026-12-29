import Darwin
import Foundation

public enum Shell {
    /// Exit code when the program could not be started at all.
    public static let notStarted: Int32 = 127

    /// Runs a program and returns exit code and stdout. Never through a shell.
    ///
    /// The helper calls this several times a second for weeks. Everything is released before
    /// it returns: a thread of its own has no autorelease pool, and every pipe left open would
    /// bring the process closer to its limit of open files.
    @discardableResult
    public static func run(_ path: String, _ args: [String], timeout: TimeInterval = 15) -> (code: Int32, out: String) {
        autoreleasepool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let pipe = Pipe()
            defer {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return (notStarted, "") }
            let deadline = Date().addingTimeInterval(timeout)
            final class Box: @unchecked Sendable { var data = Data() }
            let box = Box()
            let done = DispatchSemaphore(value: 0)
            let fd = dup(pipe.fileHandleForReading.fileDescriptor)
            DispatchQueue.global().async {
                let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                autoreleasepool { box.data = h.readDataToEndOfFile() }
                try? h.close()
                done.signal()
            }
            while p.isRunning && Date() < deadline { usleep(5_000) }
            if p.isRunning { p.terminate(); usleep(200_000); if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
            let finished = done.wait(timeout: .now() + 2) == .success
            p.waitUntilExit()
            return (p.terminationStatus, finished ? String(decoding: box.data, as: UTF8.self) : "")
        }
    }
}
