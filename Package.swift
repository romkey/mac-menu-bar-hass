// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "HassMenu",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "HassMenu",
            path: "Sources/HassMenu",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "HassMenuTests",
            dependencies: ["HassMenu"],
            path: "Tests/HassMenuTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
