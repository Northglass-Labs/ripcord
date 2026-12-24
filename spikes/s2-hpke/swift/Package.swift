// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "s2swift",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "s2swift")
    ]
)
