// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Startup",
    dependencies: [
        .package(url: "https://github.com/bitmeadowhq/bitmeadow-sdk", exact: "0.0.0-candidate")
    ],
    targets: [
        .executableTarget(
            name: "Startup",
            dependencies: [.product(name: "Bitmeadow", package: "bitmeadow-sdk")])
    ])
