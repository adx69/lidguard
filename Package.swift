// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LidGuard",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LidGuard", targets: ["LidGuard"]),
        .executable(name: "LidGuardDaemon", targets: ["LidGuardDaemon"])
    ],
    targets: [
        .target(name: "LidCore"),
        .target(name: "LidSystem", dependencies: ["LidCore"]),
        .executableTarget(name: "LidGuard", dependencies: ["LidCore", "LidSystem"]),
        .executableTarget(name: "LidGuardDaemon", dependencies: ["LidCore", "LidSystem"]),
        .testTarget(name: "LidCoreTests", dependencies: ["LidCore", "LidSystem"])
    ]
)
