// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FrameCastCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "FrameCastCore", targets: ["FrameCastCore"])],
    targets: [
        .target(name: "FrameCastCore", path: "Sources/FrameCastCore", resources: [.process("DeviceCatalog.json")]),
        .testTarget(name: "FrameCastCoreTests", dependencies: ["FrameCastCore"], path: "Tests/FrameCastCoreTests")
    ]
)
