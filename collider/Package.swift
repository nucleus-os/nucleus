// swift-tools-version: 6.4
import PackageDescription

var packageDependencies: [Package.Dependency] = [
    .package(path: "engine"),
    .package(url: "https://github.com/apple/swift-async-algorithms.git", exact: "1.1.7"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
]

let package = Package(
    name: "collider-cli",
    platforms: [.macOS("27")],
    products: [
        .executable(name: "collider", targets: ["Collider"]),
        .executable(
            name: "nucleus-linux-assembler",
            targets: ["NucleusLinuxAssembler"]),
        .executable(
            name: "nucleus-linux-runtime-publisher",
            targets: ["NucleusLinuxRuntimePublisher"]),
        .executable(
            name: "nucleus-linux-package-qualifier",
            targets: ["NucleusLinuxPackageQualifier"]),
    ],
    dependencies: packageDependencies,
    targets: [
        .executableTarget(
            name: "Collider",
            dependencies: ["ColliderCLI"]),
        .executableTarget(
            name: "NucleusLinuxAssembler",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                "LinuxPackageAssembly",
                "LinuxPackageContracts",
            ]),
        .executableTarget(
            name: "NucleusLinuxRuntimePublisher",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                "ShellColliderRecipe",
            ]),
        .executableTarget(
            name: "NucleusLinuxPackageQualifier",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                "LinuxPackageAssembly",
                "LinuxPackageContracts",
            ]),
        .target(
            name: "ColliderCLI",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AsyncAlgorithms", package: "swift-async-algorithms"),
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                .product(name: "ColliderProcess", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                "ColliderWorkspaceCommands",
                .target(
                    name: "ColliderLinuxOperations",
                    condition: .when(platforms: [.linux])),
            ]),
        .target(
            name: "ColliderWorkspaceCommands",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderEngine", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                .product(name: "ColliderProcess", package: "engine"),
                .product(name: "ColliderPlanning", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                "ColliderSwiftPM",
                "CEFColliderRecipe",
                "CompositorColliderRecipe",
                "CoreColliderRecipe",
                "LinuxColliderRecipe",
                "LinuxPackageContracts",
                "LinuxHostColliderRecipe",
                "ReactNativeColliderRecipe",
                "ReleaseGateColliderRecipe",
                "ShellColliderRecipe",
                "SwiftAndroidSDKColliderRecipe",
                "VulkanColliderRecipe",
                "WaylandColliderRecipe",
                "NativeDependencyColliderRecipe",
            ]),
        .target(
            name: "ColliderLinuxOperations",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                "ColliderWorkspaceCommands",
                "ShellColliderRecipe",
            ]),
        .target(
            name: "ColliderSwiftPM",
            dependencies: [.product(name: "ColliderCore", package: "engine")]),
        .target(
            name: "CEFColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxHostColliderRecipe",
            ]),
        .target(
            name: "CompositorColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxHostColliderRecipe",
            ]),
        .target(
            name: "CoreColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxHostColliderRecipe",
                "NativeDependencyColliderRecipe",
            ]),
        .target(
            name: "LinuxColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                "LinuxPackageAssembly",
                "LinuxPackageContracts",
                "LinuxHostColliderRecipe",
                "ShellColliderRecipe",
                "WaylandColliderRecipe",
            ]),
        .target(
            name: "LinuxPackageAssembly",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                "LinuxPackageContracts",
            ]),
        .target(
            name: "LinuxPackageContracts",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
            ]),
        .target(
            name: "LinuxHostColliderRecipe",
            dependencies: [.product(name: "ColliderCore", package: "engine")]),
        .target(
            name: "NativeDependencyColliderRecipe",
            dependencies: [.product(name: "ColliderCore", package: "engine")]),
        .target(
            name: "ReactNativeColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxHostColliderRecipe",
                "NativeDependencyColliderRecipe",
            ]),
        .target(
            name: "ReleaseGateColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxHostColliderRecipe",
            ]),
        .target(
            name: "ShellColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxPackageContracts",
                "LinuxHostColliderRecipe",
            ]),
        .target(
            name: "SwiftAndroidSDKColliderRecipe",
            dependencies: [.product(name: "ColliderCore", package: "engine")]),
        .target(
            name: "VulkanColliderRecipe",
            dependencies: [.product(name: "ColliderCore", package: "engine")]),
        .target(
            name: "WaylandColliderRecipe",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxHostColliderRecipe",
            ]),
        .testTarget(
            name: "CEFColliderRecipeTests",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "CEFColliderRecipe",
                "LinuxHostColliderRecipe",
            ]),
        .testTarget(
            name: "ColliderCLITests",
            dependencies: [
                "ColliderCLI",
                "ColliderWorkspaceCommands",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .target(
                    name: "ColliderLinuxOperations",
                    condition: .when(platforms: [.linux])),
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
            ]),
        .testTarget(
            name: "ColliderWorkspaceCommandsTests",
            dependencies: [
                "ColliderWorkspaceCommands",
                "CEFColliderRecipe",
                "CompositorColliderRecipe",
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderEngine", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                .product(name: "ColliderPlanning", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                .product(name: "ColliderTesting", package: "engine"),
                "CoreColliderRecipe",
                "LinuxColliderRecipe",
                "LinuxHostColliderRecipe",
                "ReactNativeColliderRecipe",
                "ReleaseGateColliderRecipe",
                "SwiftAndroidSDKColliderRecipe",
                "VulkanColliderRecipe",
                "WaylandColliderRecipe",
            ]),
        .testTarget(
            name: "ColliderLinuxOperationsTests",
            dependencies: [
                .target(
                    name: "ColliderLinuxOperations",
                    condition: .when(platforms: [.linux])),
                "ColliderWorkspaceCommands",
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
            ]),
        .testTarget(
            name: "CoreColliderRecipeTests",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                .product(name: "ColliderTesting", package: "engine"),
                "CoreColliderRecipe",
            ]),
        .testTarget(
            name: "NativeDependencyColliderRecipeTests",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                "NativeDependencyColliderRecipe",
            ]),
        .testTarget(
            name: "ColliderSwiftPMTests",
            dependencies: [
                "ColliderSwiftPM",
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderEngine", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
            ]),
        .testTarget(
            name: "LinuxColliderRecipeTests",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                .product(name: "ColliderPersistence", package: "engine"),
                .product(name: "ColliderRuntime", package: "engine"),
                .product(name: "ColliderTesting", package: "engine"),
                "LinuxColliderRecipe",
                "LinuxPackageAssembly",
                "LinuxPackageContracts",
                "ShellColliderRecipe",
            ]),
        .testTarget(
            name: "ShellColliderRecipeTests",
            dependencies: [
                .product(name: "ColliderCore", package: "engine"),
                "LinuxPackageContracts",
                "LinuxHostColliderRecipe",
                "ShellColliderRecipe",
            ]),
    ]
)

for target in package.targets {
    switch target.type {
    case .regular, .executable, .test:
        break
    default:
        continue
    }
    var swiftSettings =
        (target.swiftSettings ?? []) + [
            .interoperabilityMode(.Cxx),
            .strictMemorySafety(),
            .unsafeFlags(["-warnings-as-errors"]),
            .unsafeFlags(["-Werror", "StrictLanguageFeatures"]),
        ]
    if let feature = Context.environment["NUCLEUS_SWIFT_DIAGNOSTIC_FEATURE"] {
        swiftSettings.append(.unsafeFlags(["-enable-upcoming-feature", feature]))
    }
    target.swiftSettings = swiftSettings
    target.cSettings =
        (target.cSettings ?? []) + [
            .unsafeFlags(["-Werror"])
        ]
    target.cxxSettings =
        (target.cxxSettings ?? []) + [
            .unsafeFlags(["-Werror"])
        ]
}
