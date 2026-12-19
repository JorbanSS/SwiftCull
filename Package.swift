// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SwiftCull",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SwiftCullKit", targets: ["SwiftCullKit"]),
        .executable(name: "SwiftCull", targets: ["SwiftCull"])
    ],
    targets: [
        .target(name: "SwiftCullKit"),
        .executableTarget(name: "SwiftCull", dependencies: ["SwiftCullKit"]),
        .testTarget(name: "SwiftCullTests", dependencies: ["SwiftCullKit"])
    ]
)
