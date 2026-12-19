// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "baton",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "BatonCore"),
        .executableTarget(name: "baton", dependencies: ["BatonCore"]),
        .testTarget(name: "BatonCoreTests", dependencies: ["BatonCore"]),
    ]
)
