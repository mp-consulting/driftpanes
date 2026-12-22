// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "driftpanes",
    platforms: [.macOS(.v14)],
    dependencies: [
        // One shared menu bar icon with the other MP Consulting menu bar apps.
        .package(url: "https://github.com/mp-consulting/menubar-kit.git", from: "0.3.2"),
    ],
    targets: [
        .target(name: "DriftCore"),
        .executableTarget(name: "DriftAgent",
                          dependencies: ["DriftCore", .product(name: "MPMenuBarKit", package: "menubar-kit")],
                          swiftSettings: [.defaultIsolation(MainActor.self)]),
        .executableTarget(name: "DriftClient",
                          dependencies: ["DriftCore", .product(name: "MPMenuBarKit", package: "menubar-kit")],
                          swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "DriftCoreTests", dependencies: ["DriftCore"]),
        .testTarget(name: "DriftClientTests", dependencies: ["DriftClient", "DriftCore"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "DriftAgentTests", dependencies: ["DriftAgent", "DriftCore"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
    ]
)
