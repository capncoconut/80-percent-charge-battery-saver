// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EightyPercent",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "EightyPercentCore", targets: ["EightyPercentCore"]),
        .library(name: "EightyPercentSystem", targets: ["EightyPercentSystem"]),
        .executable(name: "EightyPercentHelper", targets: ["EightyPercentHelper"]),
        .executable(name: "EightyPercentApp", targets: ["EightyPercentApp"])
    ],
    targets: [
        .target(
            name: "EightyPercentCore"
        ),
        .target(
            name: "EightyPercentSystem",
            dependencies: ["EightyPercentCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "EightyPercentHelper",
            dependencies: ["EightyPercentCore", "EightyPercentSystem"],
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "EightyPercentApp",
            dependencies: ["EightyPercentCore", "EightyPercentSystem"],
            linkerSettings: [
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "EightyPercentCoreTests",
            dependencies: ["EightyPercentCore"]
        )
    ]
)
