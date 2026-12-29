import Foundation

/// "Only selected" mode: when nobody uses the VPN, the connection to the server goes to sleep.
/// Only the connection sleeps. Rules, firewall and tunnel interface stay as they are, so the
/// first packet of a selected app goes into the tunnel and wakes it; there is no gap.
public struct SleepTimer: Sendable {
    public enum Change: Equatable, Sendable { case none, fellAsleep, wokeUp }

    /// So long without use before it falls asleep.
    public static let delay: TimeInterval = 120

    public private(set) var asleep = false
    private var lastUse: Date

    public init(now: Date = Date()) { lastUse = now }

    /// `ready`: the tunnel was tested and works. Never falls asleep with an open problem.
    public mutating func update(inUse: Bool, ready: Bool, now: Date) -> Change {
        if inUse {
            lastUse = now
            guard asleep else { return .none }
            asleep = false
            return .wokeUp
        }
        // The clock was set back.
        if lastUse > now { lastUse = now }
        guard !asleep, ready, now.timeIntervalSince(lastUse) >= Self.delay else { return .none }
        asleep = true
        return .fellAsleep
    }

    /// Was the VPN used between two looks at its connections (id: bytes so far)? A new connection
    /// or new bytes count. One that is merely open does not: programs leave dead ones behind.
    public static func used(before: [String: Int64], now: [String: Int64]) -> Bool {
        now.contains { id, bytes in before[id].map { bytes > $0 } ?? true }
    }

    /// New rules, new engine or another mode: start over, awake.
    public mutating func reset(now: Date) {
        asleep = false
        lastUse = now
    }
}
