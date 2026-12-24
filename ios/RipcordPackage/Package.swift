// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RipcordPackage",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "RipcordCore", targets: ["RipcordCore"]),
        .library(name: "RipcordKit", targets: ["RipcordKit"]),
        .library(name: "RipcordSample", targets: ["RipcordSample"]),
    ],
    targets: [
        .target(name: "RipcordCore"),
        .target(name: "RipcordKit", dependencies: ["RipcordCore"]),
        .target(name: "RipcordSample"),
        .testTarget(name: "RipcordCoreTests", dependencies: ["RipcordCore", "RipcordKit"]),
        .testTarget(name: "RipcordKitTests", dependencies: ["RipcordKit", "RipcordCore"]),
        .testTarget(name: "RipcordE2ETests", dependencies: ["RipcordKit", "RipcordCore"]),
        .testTarget(name: "RipcordSampleTests", dependencies: ["RipcordSample"]),
    ]
)
