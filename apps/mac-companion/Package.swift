// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SunDeckMacCompanion",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "SunDeckCore",
            targets: ["SunDeckCore"]
        ),
        .executable(
            name: "SunDeckMacCompanion",
            targets: ["SunDeckMacCompanion"]
        )
    ],
    targets: [
        .target(
            name: "CGVirtualDisplayBridge",
            path: "Bridge",
            sources: ["CGVirtualDisplayBridge.m"],
            publicHeadersPath: ".",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(
            name: "SunDeckCore",
            dependencies: ["CGVirtualDisplayBridge"],
            path: "Core",
            exclude: [
                "Power",
                "Sunshine",
                "SyncServer",
                "License"
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ColorSync"),
                .linkedFramework("Foundation"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "SunDeckMacCompanion",
            dependencies: ["SunDeckCore"],
            path: "UI",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "SunDeckCoreTests",
            dependencies: ["SunDeckCore"],
            path: "Tests/SunDeckCoreTests"
        )
    ]
)
