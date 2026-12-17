// swift-tools-version: 6.4
import PackageDescription

#if os(Linux)
let shaderPlugins: [Target.PluginUsage] = [.plugin(name: "NucleusShaders", package: "nucleus-sdk")]
let linuxTargets: [Target] = [
    .executableTarget(
        name: "DesktopConsumer",
        dependencies: [
            .product(name: "NucleusDesktop", package: "nucleus-sdk"),
            .product(name: "NucleusSessionProtocol", package: "nucleus-sdk"),
        ],
        swiftSettings: [.interoperabilityMode(.Cxx)])
]
#else
let shaderPlugins: [Target.PluginUsage] = []
let linuxTargets: [Target] = []
#endif

// SwiftPM places dynamic frameworks beside command-line products.
let runtime: [LinkerSetting] = [
    .unsafeFlags(
        ["-Xlinker", "-rpath", "-Xlinker", "@executable_path"], .when(platforms: [.macOS]))
]

let package = Package(
    name: "SDKConsumer",
    platforms: [.macOS("27")],
    dependencies: [
        .package(url: "https://github.com/nucleus-os/nucleus-sdk", from: "0.1.0")
    ],
    targets: [
        .executableTarget(
            name: "RetainedLayoutConsumer",
            dependencies: [
                .product(name: "Nucleus", package: "nucleus-sdk"),
                .product(name: "Aufbau", package: "nucleus-sdk"),
            ],
            swiftSettings: [.interoperabilityMode(.Cxx)],
            linkerSettings: runtime),
        .executableTarget(
            name: "LayoutHostConsumer",
            dependencies: [.product(name: "AufbauCore", package: "nucleus-sdk")],
            linkerSettings: runtime),
        .executableTarget(
            name: "LayoutTreeConsumer",
            dependencies: [.product(name: "Aufbau", package: "nucleus-sdk")],
            linkerSettings: runtime),
        .executableTarget(
            name: "LayoutCombinedConsumer",
            dependencies: [
                .product(name: "AufbauCore", package: "nucleus-sdk"),
                .product(name: "Aufbau", package: "nucleus-sdk"),
            ],
            linkerSettings: runtime),
        .executableTarget(
            name: "FoundationConsumer",
            dependencies: [.product(name: "NucleusFoundation", package: "nucleus-sdk")],
            linkerSettings: runtime),
        .target(
            name: "PortableAuthoringClient",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)]),
        .executableTarget(
            name: "SDKConsumer",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)],
            linkerSettings: runtime),
        .executableTarget(
            name: "GPUConsumer",
            dependencies: [.product(name: "NucleusGPU", package: "nucleus-sdk")],
            exclude: ["Shaders"],
            swiftSettings: [.interoperabilityMode(.Cxx)],
            linkerSettings: runtime, plugins: shaderPlugins),
    ] + linuxTargets,
    cxxLanguageStandard: .cxx20)
