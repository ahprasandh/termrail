// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TermRail",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "TermRail", path: "Sources/TermRail")
    ]
)
