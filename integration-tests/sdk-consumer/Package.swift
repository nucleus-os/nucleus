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
        ])
]
let viewShaders: (exclude: [String], resources: [Resource]) = (["Shaders", "Metal"], [])
#else
let shaderPlugins: [Target.PluginUsage] = []
let linuxTargets: [Target] = []
let viewShaders: (exclude: [String], resources: [Resource]) = (["Shaders"], [.process("Metal")])
#endif

#if os(Windows)
// Windows has an application of its own, which its SDK package qualifies with.
let products: [Product] = []
let targets: [Target] = [
    .executableTarget(
        name: "WindowsAppConsumer",
        dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")]),
    .executableTarget(
        name: "WindowsConsumer",
        dependencies: [
            .product(name: "Nucleus", package: "nucleus-sdk"),
            .product(name: "NucleusGPUView", package: "nucleus-sdk"),
        ]),
]
#else
let products: [Product] = [
    // A package can offer a library built on Nucleus.
    .library(name: "PortableAuthoringClient", targets: ["PortableAuthoringClient"])
]
let targets: [Target] =
    [
        .executableTarget(
            name: "RetainedLayoutConsumer",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")]),
        .executableTarget(
            name: "FoundationConsumer",
            dependencies: [.product(name: "NucleusFoundation", package: "nucleus-sdk")]),
        .target(
            name: "PortableAuthoringClient",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")]),
        .executableTarget(
            name: "SDKConsumer",
            dependencies: [
                "GPUViewConsumer", "Renderer", .product(name: "Nucleus", package: "nucleus-sdk"),
            ]),
        // An application's module can share its name with one inside Nucleus.
        .target(name: "Renderer"),
        .executableTarget(
            name: "GPUConsumer",
            dependencies: [.product(name: "NucleusGPU", package: "nucleus-sdk")],
            exclude: ["Shaders"],
            plugins: shaderPlugins),
        .target(
            name: "GPUViewConsumer",
            dependencies: [.product(name: "NucleusGPUView", package: "nucleus-sdk")],
            exclude: viewShaders.exclude, resources: viewShaders.resources,
            plugins: shaderPlugins),
    ] + linuxTargets
#endif

let package = Package(
    name: "SDKConsumer",
    platforms: [.macOS("27")],
    products: products,
    dependencies: [
        .package(url: "https://github.com/nucleus-os/nucleus-sdk", exact: "0.0.0-candidate")
    ],
    targets: targets)
