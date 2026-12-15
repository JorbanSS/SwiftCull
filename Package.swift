// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SwiftCull",
    platforms: [.macOS("27.0")],
    targets: [
        .executableTarget(name: "SwiftCull"),
        .testTarget(name: "SwiftCullTests", dependencies: ["SwiftCull"])
    ]
)
