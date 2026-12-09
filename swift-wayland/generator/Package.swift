// swift-tools-version: 6.4
//
// The Wayland binding generator: it reads the vendored protocol XML and
// writes the committed Swift and C sources the root package compiles. It is
// its own package so that building it resolves only swift-syntax, not the
// root package's graph and system libraries.

import PackageDescription

let uniformSwiftSettings: [SwiftSetting] = [
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
    .treatWarning("StrictLanguageFeatures", as: .error),
]

let package = Package(
    name: "swift-wayland-generator",
    platforms: [.macOS("27")],
    products: [.executable(name: "SwiftWaylandGen", targets: ["SwiftWaylandGen"])],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0")
    ],
    targets: [
        .target(name: "WaylandProtocolModel", swiftSettings: uniformSwiftSettings),
        .target(
            name: "SwiftWaylandGenerator",
            dependencies: [
                "WaylandProtocolModel",
                .product(name: "SwiftBasicFormat", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
            ], swiftSettings: uniformSwiftSettings),
        .executableTarget(
            name: "SwiftWaylandGen", dependencies: ["SwiftWaylandGenerator"],
            swiftSettings: uniformSwiftSettings),
        .testTarget(
            name: "WaylandProtocolModelTests", dependencies: ["WaylandProtocolModel"],
            swiftSettings: uniformSwiftSettings),
        .testTarget(
            name: "SwiftWaylandGeneratorTests",
            dependencies: ["SwiftWaylandGenerator", "WaylandProtocolModel"],
            swiftSettings: uniformSwiftSettings),
    ],
    swiftLanguageModes: [.v6])
