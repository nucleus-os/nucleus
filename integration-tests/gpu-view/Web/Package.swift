// swift-tools-version: 6.4
import PackageDescription

// The browser check of `GPUView`, built as an application outside the SDK.
// Its lane adds the renderer the native checks draw with, and the shaders.
let package = Package(
    name: "WebGPUViewCheck",
    platforms: [.macOS("27")],
    dependencies: [
        .package(url: "https://github.com/bitmeadowhq/bitmeadow-sdk", exact: "0.0.0-candidate")
    ],
    targets: [
        .executableTarget(
            name: "WebGPUViewCheck",
            dependencies: [.product(name: "BitmeadowGPUView", package: "bitmeadow-sdk")],
            exclude: ["Shaders"],
            swiftSettings: [.interoperabilityMode(.Cxx)],
            plugins: [.plugin(name: "BitmeadowShaders", package: "bitmeadow-sdk")])
    ],
    cxxLanguageStandard: .cxx20
)
