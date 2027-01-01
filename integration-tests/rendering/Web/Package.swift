// swift-tools-version: 6.4
import PackageDescription

// The browser check of what the window's renderer composes, built as an
// application outside the SDK.
let package = Package(
    name: "WebRenderingCheck",
    platforms: [.macOS("27")],
    dependencies: [
        .package(url: "https://github.com/bitmeadowhq/bitmeadow-sdk", exact: "0.0.0-candidate")
    ],
    targets: [
        .executableTarget(
            name: "WebRenderingCheck",
            dependencies: [.product(name: "Bitmeadow", package: "bitmeadow-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)])
    ],
    cxxLanguageStandard: .cxx20
)
