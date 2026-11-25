// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LidGuard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LidCore", targets: ["LidCore"])
    ],
    targets: [
        .target(name: "LidCore")
    ]
)
