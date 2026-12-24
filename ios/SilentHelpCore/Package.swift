// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SilentHelpCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SilentHelpCore", targets: ["SilentHelpCore"]),
    ],
    targets: [
        .target(
            name: "SilentHelpCore",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "SilentHelpCoreTests",
            dependencies: ["SilentHelpCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
