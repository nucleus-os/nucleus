// swift-tools-version: 6.4
import PackageDescription

#if os(Linux)
let shaderPlugins: [Target.PluginUsage] = [.plugin(name: "NucleusShaders", package: "nucleus-sdk")]
let linuxTargets: [Target] = [
    .executableTarget(
        name: "DesktopConsumer",
        dependencies: [
            "Renderer",
            .product(name: "NucleusDesktop", package: "nucleus-sdk"),
            .product(name: "NucleusSessionProtocol", package: "nucleus-sdk"),
        ]),
    // An application's module can share its name with one inside Nucleus.
    .target(name: "Renderer"),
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
        .package(url: "https://github.com/nucleus-os/nucleus-sdk", from: "0.0.1")
    ],
    targets: [
        .executableTarget(
            name: "RetainedLayoutConsumer",
            dependencies: [
                .product(name: "Nucleus", package: "nucleus-sdk")
            ],
            linkerSettings: runtime),
        .executableTarget(
            name: "FoundationConsumer",
            dependencies: [.product(name: "NucleusFoundation", package: "nucleus-sdk")],
            linkerSettings: runtime),
        .target(
            name: "PortableAuthoringClient",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")]),
        .executableTarget(
            name: "SDKConsumer",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            linkerSettings: runtime),
        .executableTarget(
            name: "GPUConsumer",
            dependencies: [.product(name: "NucleusGPU", package: "nucleus-sdk")],
            exclude: ["Shaders"],
            linkerSettings: runtime, plugins: shaderPlugins),
    ] + linuxTargets)
