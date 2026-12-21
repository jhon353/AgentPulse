// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AgentPulse",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "AgentPulse", targets: ["AgentPulse"])],
    targets: [
        .target(name: "PulseCore"),
        .executableTarget(name: "AgentPulse", dependencies: ["PulseCore"]),
        .testTarget(name: "PulseCoreTests", dependencies: ["PulseCore"])
    ]
)
