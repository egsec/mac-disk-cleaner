// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gust",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Gust", path: "Sources/Gust"),
        .testTarget(name: "GustTests", dependencies: ["Gust"], path: "Tests/GustTests"),
    ]
)
