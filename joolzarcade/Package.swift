// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "JoolzArcade",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "JoolzArcade", path: "Sources/JoolzArcade",
                          linkerSettings: [.linkedLibrary("sqlite3")])
    ]
)
