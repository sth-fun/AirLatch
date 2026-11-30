// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AirLatchCore",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "AirLatchProtocol",
            targets: ["AirLatchProtocol"]
        ),
        .library(
            name: "AirLatchProximity",
            targets: ["AirLatchProximity"]
        )
    ],
    targets: [
        .target(
            name: "AirLatchProtocol"
        ),
        .target(
            name: "AirLatchProximity",
            dependencies: ["AirLatchProtocol"]
        ),
        .testTarget(
            name: "AirLatchCoreTests",
            dependencies: ["AirLatchProtocol", "AirLatchProximity"]
        )
    ]
)
