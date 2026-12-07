// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WeekWidget",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "WeekWidget", path: "Sources/WeekWidget")
    ]
)
