// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SplitTunnel",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "SplitTunnelCore"),
        .executableTarget(name: "splittunnel-helper", dependencies: ["SplitTunnelCore"]),
        .executableTarget(name: "SplitTunnel", dependencies: ["SplitTunnelCore"]),
        .executableTarget(name: "splittunnelctl", dependencies: ["SplitTunnelCore"]),
        .executableTarget(name: "splittunnel-probe", dependencies: ["SplitTunnelCore"]),
        .testTarget(name: "SplitTunnelCoreTests", dependencies: ["SplitTunnelCore"]),
    ],
    swiftLanguageModes: [.v5]
)
