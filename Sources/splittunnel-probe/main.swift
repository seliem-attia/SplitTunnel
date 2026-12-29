import Foundation
import SplitTunnelCore

// Leak probe. SplitTunnel always routes this program through the VPN, like a protected app,
// and its leak test runs it to see the internet from that point of view. Prints JSON.
let report = Probe.run()
let enc = JSONEncoder()
enc.outputFormatting = [.prettyPrinted, .sortedKeys]
if let data = try? enc.encode(report) { print(String(decoding: data, as: UTF8.self)) }
