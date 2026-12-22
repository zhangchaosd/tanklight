// swift-tools-version: 6.2
import PackageDescription

// The whole app runs on the main actor: traffic is a few small messages per second at most.
let settings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "TankLight",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "TankLight", swiftSettings: settings),
        .testTarget(name: "TankLightTests", dependencies: ["TankLight"], swiftSettings: settings),
    ]
)
