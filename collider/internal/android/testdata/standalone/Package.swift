// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Beacon",
    dependencies: [
        .package(url: "https://github.com/nucleus-os/nucleus-sdk", exact: "0.0.0-candidate")
    ],
    targets: [
        .executableTarget(
            name: "Beacon",
            dependencies: [.product(name: "Nucleus", package: "nucleus-sdk")],
            swiftSettings: [.interoperabilityMode(.Cxx)])
    ],
    cxxLanguageStandard: .cxx20
)
