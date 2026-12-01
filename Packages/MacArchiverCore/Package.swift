// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacArchiverCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "EngineHost", targets: ["EngineHost"]),
        .library(name: "ArchiveKit", targets: ["ArchiveKit"]),
        .library(name: "UpdateKit", targets: ["UpdateKit"]),
    ],
    targets: [
        .target(
            name: "Domain",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "EngineHost",
            dependencies: ["Domain"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "ArchiveKit",
            dependencies: ["Domain", "EngineHost"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "UpdateKit",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "DomainTests",
            dependencies: ["Domain"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "EngineHostTests",
            dependencies: ["EngineHost", "Domain"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "ArchiveKitTests",
            dependencies: ["ArchiveKit", "EngineHost", "Domain"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "UpdateKitTests",
            dependencies: ["UpdateKit"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
    ]
)
