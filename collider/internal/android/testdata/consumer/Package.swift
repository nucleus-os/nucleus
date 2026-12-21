// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SDKConsumer",
    products: [.library(name: "Probe", type: .static, targets: ["Probe"])],
    targets: [.target(name: "Probe", swiftSettings: [.interoperabilityMode(.Cxx)])],
    cxxLanguageStandard: .cxx20
)
