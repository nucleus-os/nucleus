// swift-tools-version: 6.4
import PackageDescription

#if os(Linux)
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
let linuxTargets: [Target] = []
#endif

let package = Package(
    name: "SDKConsumer",
    platforms: [.macOS("27")],
    dependencies: [
        .package(url: "https://github.com/nucleus-os/nucleus-sdk", from: "0.1.0")
    ],
    targets: [
        .executableTarget(
            name: "FoundationConsumer",
            dependencies: [.product(name: "NucleusFoundation", package: "nucleus-sdk")]),
        .target(
            name: "PortableAuthoringClient",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)]),
        .executableTarget(
            name: "SDKConsumer",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)]),
        .executableTarget(
            name: "GPUConsumer",
            dependencies: [.product(name: "NucleusGPU", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)]),
    ] + linuxTargets,
    cxxLanguageStandard: .cxx20)
