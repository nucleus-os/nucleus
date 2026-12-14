// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SDKConsumer",
    platforms: [.macOS("27")],
    dependencies: [
        .package(url: "https://github.com/nucleus-os/nucleus-sdk", from: "0.1.0")
    ],
    targets: [
        .target(
            name: "PortableAuthoringClient",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)]),
        .executableTarget(
            name: "SDKConsumer",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)]),
        .executableTarget(
            name: "EngineConsumer",
            dependencies: [.product(name: "NucleusEngine", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)]),
    ],
    cxxLanguageStandard: .cxx20)
