// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "JoolzJamzSync",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "JoolzJamzSync", path: "Sources/JoolzJamzSync")
    ]
)
