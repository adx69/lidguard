// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LidGuard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LidCore", targets: ["LidCore"]),
        .library(name: "LidSystem", targets: ["LidSystem"])
    ],
    targets: [
        .target(name: "LidCore"),
        .target(name: "LidSystem", dependencies: ["LidCore"])
    ]
)
