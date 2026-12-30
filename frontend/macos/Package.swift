// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Clipora",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CliporaCore", targets: ["CliporaCore"]),
        .executable(name: "Clipora", targets: ["Clipora"])
    ],
    targets: [
        .target(
            name: "CliporaCore",
            path: "Sources/CliporaCore"
        ),
        .executableTarget(
            name: "Clipora",
            dependencies: ["CliporaCore"],
            path: "Sources/Clipora"
        ),
        .testTarget(
            name: "CliporaCoreTests",
            dependencies: ["CliporaCore"],
            path: "Tests/CliporaCoreTests"
        ),
        .testTarget(name: "CliporaTests", dependencies: ["Clipora", "CliporaCore"]),
        .testTarget(
            name: "ServicesTests",
            dependencies: ["CliporaCore"],
            path: "Tests/ServicesTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
