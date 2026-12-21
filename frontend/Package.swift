// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "BlumeFrontend",
    products: [
        .library(name: "BlumeCore", targets: ["BlumeCore"]),
        .executable(name: "blume", targets: ["blume"]),
    ],
    targets: [
        .target(
            name: "BlumeCore",
            path: "Sources/BlumeCore"
        ),
        .executableTarget(
            name: "blume",
            dependencies: ["BlumeCore"],
            path: "Sources/blume"
        ),
        .testTarget(
            name: "BlumeCoreTests",
            dependencies: ["BlumeCore"],
            path: "Tests/BlumeCoreTests"
        ),
    ]
)
