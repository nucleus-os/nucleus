// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "LayoutConsumer",
    platforms: [.macOS("27")],
    dependencies: [.package(path: "../Aufbau")],
    targets: [
        .executableTarget(
            name: "LayoutHostConsumer",
            dependencies: [.product(name: "AufbauCore", package: "Aufbau")]),
        .executableTarget(
            name: "LayoutTreeConsumer",
            dependencies: [.product(name: "Aufbau", package: "Aufbau")]),
        .executableTarget(
            name: "LayoutCombinedConsumer",
            dependencies: [
                .product(name: "AufbauCore", package: "Aufbau"),
                .product(name: "Aufbau", package: "Aufbau"),
            ]),
    ])
