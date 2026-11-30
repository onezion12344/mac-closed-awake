// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "MacClosedAwake",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MCACore", targets: ["MCACore"]),
        .executable(name: "MacClosedAwake", targets: ["MacClosedAwake"]),
        .executable(name: "mca-helper", targets: ["mca-helper"])
    ],
    targets: [
        .target(name: "MCACore"),
        .executableTarget(
            name: "MacClosedAwake",
            dependencies: ["MCACore"]
        ),
        .executableTarget(
            name: "mca-helper",
            dependencies: ["MCACore"]
        ),
        .testTarget(
            name: "MCACoreTests",
            dependencies: ["MCACore"]
        )
    ]
)
