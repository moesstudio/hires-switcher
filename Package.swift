// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HiResSwitcher",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "HiResDesignSystem",
            targets: ["HiResDesignSystem"]
        ),
        .library(
            name: "HiResCore",
            targets: ["HiResCore"]
        ),
        .executable(
            name: "HiResSwitcher",
            targets: ["HiResSwitcher"]
        )
    ],
    targets: [
        .target(
            name: "HiResDesignSystem"
        ),
        .target(
            name: "HiResCore",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ServiceManagement"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "HiResSwitcher",
            dependencies: ["HiResCore", "HiResDesignSystem"],
            exclude: ["Support"],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "HiResDesignSystemTests",
            dependencies: ["HiResDesignSystem"]
        ),
        .testTarget(
            name: "HiResCoreTests",
            dependencies: ["HiResCore"]
        ),
        .testTarget(
            name: "HiResSwitcherTests",
            dependencies: ["HiResSwitcher", "HiResCore", "HiResDesignSystem"]
        )
    ]
)
