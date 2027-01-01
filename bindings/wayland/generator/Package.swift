// swift-tools-version: 6.4
//
// The Wayland binding generator: it reads the vendored protocol XML and
// writes the committed Swift and C sources Bitmeadow's Wayland frameworks
// compile. Collider builds it as its own package, staged beside the
// swift-syntax revision its task pins.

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
        .package(path: "../swift-syntax")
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
