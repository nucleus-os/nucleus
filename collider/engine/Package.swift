// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "engine",
    platforms: [.macOS("27")],
    products: [
        .library(
            name: "ColliderAppleContainer",
            targets: ["ColliderAppleContainer"]),
        .library(name: "ColliderCore", targets: ["ColliderCore"]),
        .library(name: "ColliderEngine", targets: ["ColliderEngine"]),
        .library(name: "ColliderPersistence", targets: ["ColliderPersistence"]),
        .library(name: "ColliderPlanning", targets: ["ColliderPlanning"]),
        .library(name: "ColliderProcess", targets: ["ColliderProcess"]),
        .library(name: "ColliderRuntime", targets: ["ColliderRuntime"]),
        .library(name: "ColliderTesting", targets: ["ColliderTesting"]),
    ],
    dependencies: [
        .package(path: "../../third-party/container"),
        .package(url: "https://github.com/apple/containerization.git", exact: "0.54.0"),
        .package(url: "https://github.com/apple/swift-system.git", exact: "1.9.0"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", exact: "1.0.2"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"),
        .package(url: "https://github.com/apple/swift-log.git", exact: "1.17.2"),
    ],
    targets: [
        .target(
            name: "ColliderAppleContainer",
            dependencies: [
                "ColliderCore",
                "ColliderRuntime",
                .product(
                    name: "ContainerAPIClient", package: "container",
                    condition: .when(platforms: [.macOS])),
                .product(
                    name: "ContainerBuild", package: "container",
                    condition: .when(platforms: [.macOS])),
                .product(
                    name: "ContainerCommands", package: "container",
                    condition: .when(platforms: [.macOS])),
                .product(
                    name: "ContainerResource", package: "container",
                    condition: .when(platforms: [.macOS])),
                .product(
                    name: "Containerization", package: "containerization",
                    condition: .when(platforms: [.macOS])),
                .product(
                    name: "ContainerizationOCI",
                    package: "containerization",
                    condition: .when(platforms: [.macOS])),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]),
        .target(
            name: "ColliderCore",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]),
        .target(
            name: "ColliderPlanning",
            dependencies: ["ColliderCore"]),
        .target(
            name: "ColliderPersistence",
            dependencies: [
                "ColliderCore",
                "ColliderPlatformC",
                "ColliderProcess",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]),
        .target(
            name: "ColliderProcess",
            dependencies: [
                "ColliderCore",
                .product(
                    name: "Subprocess",
                    package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]),
        .target(
            name: "ColliderDownloads",
            dependencies: [
                "ColliderCore",
                "ColliderPlatformC",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]),
        .target(
            name: "ColliderEngine",
            dependencies: [
                "ColliderCore",
                "ColliderPersistence",
                "ColliderPlanning",
                "ColliderRuntime",
            ]),
        .target(
            name: "ColliderPlatformC",
            path: "Sources/ColliderPlatformC",
            publicHeadersPath: "include"),
        .target(
            name: "ColliderRuntime",
            dependencies: [
                "ColliderCore",
                "ColliderDownloads",
                "ColliderPersistence",
                "ColliderPlatformC",
                "ColliderProcess",
                .product(
                    name: "Subprocess",
                    package: "swift-subprocess"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]),
        .target(
            name: "ColliderTesting",
            dependencies: ["ColliderCore"]),
        .testTarget(
            name: "ColliderCoreTests",
            dependencies: [
                .target(name: "ColliderAppleContainer", condition: .when(platforms: [.macOS])),
                "ColliderCore", "ColliderDownloads",
                "ColliderEngine",
                "ColliderPersistence", "ColliderPlanning", "ColliderRuntime",
            ],
            resources: [
                .copy("Resources/ToolchainValidationFixtures")
            ]),
        .testTarget(
            name: "ColliderPersistenceTests",
            dependencies: ["ColliderCore", "ColliderPersistence"]),
        .testTarget(
            name: "ColliderPlanningTests",
            dependencies: [
                "ColliderCore", "ColliderPersistence", "ColliderPlanning",
            ]),
        .testTarget(
            name: "ColliderProcessTests",
            dependencies: ["ColliderProcess"]),
    ]
)

for target in package.targets {
    target.swiftSettings =
        (target.swiftSettings ?? []) + [
            .strictMemorySafety(),
            .unsafeFlags(["-warnings-as-errors"]),
            .unsafeFlags(["-Werror", "StrictLanguageFeatures"]),
        ]
    target.cSettings = (target.cSettings ?? []) + [.unsafeFlags(["-Werror"])]
}
