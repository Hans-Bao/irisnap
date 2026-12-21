// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Irisnap",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Irisnap", path: "Sources/Irisnap")
    ]
)
