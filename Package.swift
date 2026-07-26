// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Relief",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "ReliefCore", targets: ["ReliefCore"]),
        .executable(name: "Relief", targets: ["Relief"]),
        .executable(name: "ReliefAgent", targets: ["ReliefAgent"]),
        .executable(name: "ReliefScanBenchmark", targets: ["ReliefScanBenchmark"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4")
    ],
    targets: [
        .target(
            name: "ReliefCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "Relief",
            dependencies: [
                "ReliefCore",
                .product(name: "Sparkle", package: "Sparkle")
            ]
        ),
        .executableTarget(
            name: "ReliefAgent",
            dependencies: ["ReliefCore"]
        ),
        .executableTarget(
            name: "ReliefScanBenchmark",
            dependencies: ["ReliefCore"],
            path: "Tools/ReliefScanBenchmark"
        ),
        .testTarget(
            name: "ReliefCoreTests",
            dependencies: ["ReliefCore"]
        )
    ]
)
