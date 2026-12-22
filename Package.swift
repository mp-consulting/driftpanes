// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "driftpane",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DriftCore"),
        .executableTarget(name: "DriftAgent", dependencies: ["DriftCore"],
                          swiftSettings: [.defaultIsolation(MainActor.self)]),
        .executableTarget(name: "DriftClient", dependencies: ["DriftCore"],
                          swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "DriftCoreTests", dependencies: ["DriftCore"]),
        .testTarget(name: "DriftClientTests", dependencies: ["DriftClient", "DriftCore"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "DriftAgentTests", dependencies: ["DriftAgent", "DriftCore"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
    ]
)
