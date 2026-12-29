// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SelfControlLimits",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "LimitsCore"),
        .executableTarget(name: "SelfControlLimits", dependencies: ["LimitsCore"]),
        .executableTarget(name: "LimitsBlocker", dependencies: ["LimitsCore"]),
        .testTarget(name: "LimitsCoreTests", dependencies: ["LimitsCore"]),
    ]
)
