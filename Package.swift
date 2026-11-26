// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LidGuard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LidCore", targets: ["LidCore"]),
        .library(name: "LidSystem", targets: ["LidSystem"]),
        .executable(name: "LidGuardDaemon", targets: ["LidGuardDaemon"]),
        .executable(name: "LidGuard", targets: ["LidGuard"])
    ],
    targets: [
        .target(name: "LidCore"),
        .target(name: "LidSystem", dependencies: ["LidCore"]),
        .executableTarget(name: "LidGuardDaemon", dependencies: ["LidCore", "LidSystem"]),
        .executableTarget(name: "LidGuard", dependencies: ["LidCore", "LidSystem"])
    ]
)
