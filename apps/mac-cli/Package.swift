// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "sundeck-cli",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "SunDeckCLICore",
            targets: ["SunDeckCLICore"]
        ),
        .executable(
            name: "sundeck-cli",
            targets: ["sundeck-cli"]
        )
    ],
    targets: [
        .target(
            name: "SunDeckCLICore",
            path: "Sources/SunDeckCLICore"
        ),
        .executableTarget(
            name: "sundeck-cli",
            dependencies: ["SunDeckCLICore"],
            path: "Sources/sundeck-cli"
        ),
        .testTarget(
            name: "SunDeckCLITests",
            dependencies: ["SunDeckCLICore"],
            path: "Tests/SunDeckCLITests"
        )
    ]
)
