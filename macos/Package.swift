// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Conduit",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(
            name: "ConduitCore",
            targets: ["ConduitCore"]
        ),
        .executable(
            name: "ConduitApp",
            targets: ["ConduitApp"]
        )
    ],
    targets: [
        .target(
            name: "ConduitCore",
            dependencies: [],
            path: "Core"
        ),
        .executableTarget(
            name: "ConduitApp",
            dependencies: ["ConduitCore"],
            path: ".",
            exclude: [
                "Core",
                "Tests",
                "Package.swift",
                "scripts",
                "CameraExtension",
                "Resources"
            ],
            sources: [
                "App",
                "Features",
                "Platform"
            ]
        ),
        .testTarget(
            name: "ConduitCoreTests",
            dependencies: ["ConduitCore"],
            path: "Tests"
        )
    ]
)
