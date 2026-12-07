import ColliderCore
import Foundation

/// Selects source targets from the catalog's root manifest for the SDK, which
/// one manifest serves on every platform it supports. The catalog's
/// dependency edges include every platform, so the original declarations are
/// read to carry each platform condition into the generated manifest.
///
/// Every edge into a dependency carries the dependency's whole platform set:
/// the platforms on which some path from a product reaches it through edges
/// that all include the platform. SwiftPM's swift-build backend flattens a
/// product's transitive dependencies and keeps only the condition of the
/// first edge that reaches each one, so a condition stated once, at the top
/// of a platform-specific subgraph, would not reach the targets below it
/// (swiftlang/swift-package-manager d06a0ccca, first released in 6.4.4).
/// Stating each target's platforms on every edge into it is the same graph
/// under any traversal; the closure fails if an edge's own condition says
/// otherwise.
struct SDKSourceClosure {
    static let productNames = ["Nucleus", "NucleusEngine", "NucleusFoundation"]

    /// The platforms the SDK supports, as manifests name them and as
    /// `PackageDescription` spells them.
    static let platforms: [(manifest: String, swift: String)] = [
        ("macos", ".macOS"), ("linux", ".linux"),
    ]

    /// The binary targets that carry Skia, one per platform, as the targets
    /// that link Skia depend on them.
    static let skiaBinaries: [(name: String, platform: String)] = [
        ("NucleusSkia", ".macOS"), ("NucleusSkiaLinux", ".linux"),
    ]

    let targets: [SwiftPackageSourceGraph.Target]
    /// The source declarations of the selected targets, in target order.
    let targetDeclarations: [String]
    /// The targets the products name directly: the facades games import.
    let productTargets: [String]
    /// Each target macOS builds and its dependencies on other selected
    /// targets there, for the documentation the macOS build produces.
    let macOSDependencies: [String: [String]]
    /// The packages that product dependencies name, by identity.
    let packageDependencies: [String]

    /// The manifest of a local snapshot, whose binary targets are the Skia
    /// builds committed beside the sources.
    static func snapshotManifest(
        targetDeclarations: [String], packages: [SDKPackageDependency]
    ) -> String {
        manifest(
            targetDeclarations: targetDeclarations, packages: packages,
            binaryTargets: [
                ".binaryTarget(name: \"NucleusSkia\", path: \"NucleusSkia.xcframework\")",
                ".binaryTarget(name: \"NucleusSkiaLinux\", path: \"NucleusSkiaLinux.artifactbundle\")",
            ])
    }

    /// The manifest of a published release, whose binary targets are the
    /// archives SwiftPM downloads and verifies by checksum.
    static func releaseManifest(
        targetDeclarations: [String], packages: [SDKPackageDependency],
        binaries: [(name: String, url: String, checksum: String)]
    ) -> String {
        manifest(
            targetDeclarations: targetDeclarations, packages: packages,
            binaryTargets: binaries.map {
                ".binaryTarget(name: \($0.name.debugDescription), url: \($0.url.debugDescription), "
                    + "checksum: \($0.checksum.debugDescription))"
            })
    }

    private static func manifest(
        targetDeclarations: [String], packages: [SDKPackageDependency], binaryTargets: [String]
    ) -> String {
        let products = productNames.map {
            ".library(name: \($0.debugDescription), targets: [\($0.debugDescription)])"
        }
        let entries = targetDeclarations + binaryTargets
        let dependencies = packages.map(\.swiftSource)
        return """
            // swift-tools-version: 6.4
            import PackageDescription
            let package = Package(
                name: "NucleusSDK",
                platforms: [.macOS("27")],
                products: [\(products.joined(separator: ", "))],
                dependencies: [\(dependencies.joined(separator: ", "))],
                targets: [
                    \(entries.joined(separator: ",\n        "))
                ],
                swiftLanguageModes: [.v6],
                cxxLanguageStandard: .cxx20)
            """ + "\n"
    }

    init(graph: SwiftPackageSourceGraph) throws {
        guard let package = graph.rootPackage else { throw Failure.missingManifest }
        let byName = Dictionary(uniqueKeysWithValues: package.targets.map { ($0.name, $0) })
        var pending: [String] = []
        for name in Self.productNames {
            guard let product = package.products.first(where: { $0.name == name }) else {
                throw Failure.unsupportedDeclaration(name)
            }
            pending += product.targets
        }
        productTargets = pending.sorted()

        var visited: Set<String> = []
        var declared: [String: TargetDeclaration] = [:]
        var edges: [String: [SupportedDependency]] = [:]
        var macOSEdges: [String: [String]] = [:]
        var packages: Set<String> = []
        var selected: [SwiftPackageSourceGraph.Target] = []
        while let name = pending.popLast() {
            guard visited.insert(name).inserted else { continue }
            guard let target = byName[name], !target.isTest else {
                throw Failure.unsupportedDeclaration(name)
            }
            let declaration = try JSONDecoder().decode(
                TargetDeclaration.self, from: Data(target.manifestConfiguration.utf8))
            let dependencies = try declaration.dependencies.compactMap {
                try $0.supported(owner: name)
            }
            pending += dependencies.compactMap { $0.package == nil ? $0.name : nil }
            packages.formUnion(dependencies.compactMap(\.package))
            macOSEdges[name] = dependencies.filter {
                $0.package == nil && $0.platforms.map { $0.contains(".macOS") } != false
            }.map(\.name).sorted()
            declared[name] = declaration
            edges[name] = dependencies
            selected.append(target)
        }
        let reach = try Self.platformsReached(from: productTargets, through: edges)
        var declarations: [String: String] = [:]
        for (name, declaration) in declared {
            // A dependency reached on no platform is built nowhere, and its
            // edge says nothing.
            let dependencies = (edges[name] ?? []).compactMap {
                dependency -> SupportedDependency? in
                guard let built = reach[dependency.node], !built.isEmpty else { return nil }
                return SupportedDependency(
                    name: dependency.name, package: dependency.package,
                    platforms: Self.isEveryPlatform(built)
                        ? nil : Self.platforms.map(\.swift).filter(built.contains))
            }
            declarations[name] = try declaration.swiftSource(
                name: name, dependencies: dependencies)
        }
        targets = selected.sorted { $0.name < $1.name }
        targetDeclarations = targets.compactMap { declarations[$0.name] }
        packageDependencies = packages.sorted()

        // The targets macOS builds: those the products reach through edges
        // that include macOS.
        var macOSReached: Set<String> = []
        var macOSPending = productTargets
        while let name = macOSPending.popLast() {
            guard macOSReached.insert(name).inserted else { continue }
            macOSPending += macOSEdges[name] ?? []
        }
        macOSDependencies = macOSEdges.filter { macOSReached.contains($0.key) }
    }

    /// The platforms on which each target or package product is built: the
    /// union, over paths from a product target, of the platforms every edge on
    /// the path includes. Fails if an edge's condition, on the platforms its
    /// owner builds for, differs from where its dependency is built, because
    /// stating the dependency's platforms on the edge would then change the
    /// graph.
    private static func platformsReached(
        from roots: [String], through edges: [String: [SupportedDependency]]
    ) throws -> [String: Set<String>] {
        let every = Set(platforms.map(\.swift))
        var reach = Dictionary(uniqueKeysWithValues: roots.map { ($0, every) })
        var pending = roots
        while let owner = pending.popLast() {
            let ownerPlatforms = reach[owner] ?? []
            for edge in edges[owner] ?? [] {
                let added = ownerPlatforms.intersection(edge.platforms.map(Set.init) ?? every)
                let current = reach[edge.node] ?? []
                guard !added.isSubset(of: current) else { continue }
                reach[edge.node] = current.union(added)
                pending.append(edge.node)
            }
        }
        for (owner, ownerEdges) in edges {
            let ownerPlatforms = reach[owner] ?? []
            for edge in ownerEdges {
                let stated = ownerPlatforms.intersection(edge.platforms.map(Set.init) ?? every)
                guard stated == ownerPlatforms.intersection(reach[edge.node] ?? []) else {
                    throw Failure.unsupportedDeclaration(
                        "\(owner) → \(edge.name): its condition differs from \(edge.name)'s platforms"
                    )
                }
            }
        }
        return reach
    }

    private static func isEveryPlatform(_ names: Set<String>) -> Bool {
        names == Set(platforms.map(\.swift))
    }

    /// The SDK's spelling of the platforms a manifest condition names, or nil
    /// when the condition names none: the declaration holds everywhere. An
    /// empty result means the condition holds on no SDK platform.
    private static func platforms(_ names: [String]?) -> [String]? {
        guard let names, !names.isEmpty else { return nil }
        return platforms.filter { names.contains($0.manifest) }.map(\.swift)
    }

    private static func condition(_ platforms: [String]?) -> String {
        guard let platforms else { return "" }
        return ", .when(platforms: [\(platforms.joined(separator: ", "))])"
    }

    private struct TargetDeclaration: Decodable {
        let type: String
        let dependencies: [Dependency]
        let settings: [Setting]
        let exclude: [String]
        let resources: [Resource]

        /// A resource the target declares, relative to its directory.
        struct Resource: Decodable {
            let path: String
            let rule: [String: Rule]

            /// Neither rule the SDK carries has parameters it relies on.
            struct Rule: Decodable {}

            func swiftSource(owner: String) throws -> String {
                switch rule.keys.first {
                case "process": return ".process(\(path.debugDescription))"
                case "copy": return ".copy(\(path.debugDescription))"
                default: throw Failure.unsupportedDeclaration("\(owner): resource \(path)")
                }
            }
        }

        func swiftSource(name: String, dependencies: [SupportedDependency]) throws -> String {
            // System libraries name their headers and links in their module
            // maps, which the SDK copies unchanged.
            if type == "system" { return ".systemLibrary(name: \(name.debugDescription))" }
            let skiaTargets = ["NucleusSkiaGraphiteBridge", "NucleusTextBackendNative"]
            var entries = dependencies.map(\.swiftSource)
            if skiaTargets.contains(name) {
                entries += SDKSourceClosure.skiaBinaries.map {
                    ".target(name: \($0.name.debugDescription), condition: .when(platforms: [\($0.platform)]))"
                }
            }
            var arguments = [
                "name: \(name.debugDescription)",
                "dependencies: [\(entries.joined(separator: ", "))]",
            ]
            // The SDK copies Tracy's public tree into TracyBridge, where
            // SwiftPM would compile every source in it, including
            // libbacktrace's ELF reader that only builds on Linux. The bridge
            // compiles Tracy through TracyClientShim.cpp and reaches the tree
            // only as a header search path, as the root package does.
            let exclude = name == "TracyBridge" ? exclude + ["tracy-public"] : exclude
            if !exclude.isEmpty {
                arguments.append(
                    "exclude: [\(exclude.map(\.debugDescription).joined(separator: ", "))]")
            }
            if !resources.isEmpty {
                let entries = try resources.map { try $0.swiftSource(owner: name) }
                arguments.append("resources: [\(entries.joined(separator: ", "))]")
            }
            // The targets that link Skia reach it through its binary targets,
            // so the root package's Skia source includes and archive link
            // flags have no counterpart in the SDK, and the facade's link
            // hardening belongs to the application that links it.
            let linksSkia = skiaTargets.contains(name) || name == "Nucleus"
            var grouped: [String: [String]] = [:]
            for setting in settings {
                let platforms = SDKSourceClosure.platforms(setting.condition?.platformNames)
                if platforms?.isEmpty == true { continue }
                if setting.kind["unsafeFlags"] != nil || setting.kind["headerSearchPath"] != nil,
                    linksSkia
                {
                    continue
                }
                grouped[setting.tool, default: []].append(
                    try setting.swiftSource(owner: name, platforms: platforms))
            }
            for (tool, argument) in [
                ("c", "cSettings"), ("cxx", "cxxSettings"),
                ("swift", "swiftSettings"), ("linker", "linkerSettings"),
            ] {
                if let values = grouped[tool] {
                    arguments.append("\(argument): [\(values.joined(separator: ", "))]")
                }
            }
            return ".target(\(arguments.joined(separator: ", ")))"
        }
    }

    private struct BuildCondition: Decodable {
        let platformNames: [String]?
    }

    private struct Setting: Decodable {
        let tool: String
        let condition: BuildCondition?
        let kind: [String: Arguments]

        struct Arguments: Decodable {
            let _0: String?
            let _1: String?

            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                _0 = try? values.decode(String.self, forKey: ._0)
                _1 = try values.decodeIfPresent(String.self, forKey: ._1)
            }

            private enum CodingKeys: String, CodingKey { case _0, _1 }
        }

        func swiftSource(owner: String, platforms: [String]?) throws -> String {
            guard let (key, values) = kind.first else {
                throw Failure.unsupportedDeclaration(owner)
            }
            let value = values._0 ?? ""
            let condition = SDKSourceClosure.condition(platforms)
            switch key {
            case "define":
                let parts = value.split(
                    separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    return
                        ".define(\(String(parts[0]).debugDescription), to: \(String(parts[1]).debugDescription)\(condition))"
                }
                return ".define(\(value.debugDescription)\(condition))"
            case "headerSearchPath":
                guard owner == "TracyBridge", platforms == nil else {
                    throw Failure.unsupportedDeclaration("\(owner): \(value)")
                }
                return ".headerSearchPath(\"tracy-public\")"
            case "enableUpcomingFeature", "enableExperimentalFeature", "linkedLibrary",
                "linkedFramework":
                return ".\(key)(\(value.debugDescription)\(condition))"
            case "interoperabilityMode":
                guard value == "Cxx", platforms == nil else {
                    throw Failure.unsupportedDeclaration("\(owner): \(value)")
                }
                return ".interoperabilityMode(.Cxx)"
            case "strictMemorySafety":
                guard platforms == nil else { throw Failure.unsupportedDeclaration(owner) }
                return ".strictMemorySafety()"
            case "treatAllWarnings":
                guard platforms == nil else { throw Failure.unsupportedDeclaration(owner) }
                return ".treatAllWarnings(as: .\(value))"
            case "treatWarning":
                guard platforms == nil else { throw Failure.unsupportedDeclaration(owner) }
                return ".treatWarning(\(value.debugDescription), as: .\(values._1 ?? "error"))"
            default:
                throw Failure.unsupportedDeclaration("\(owner): \(key)")
            }
        }
    }

    /// A dependency the SDK carries: a target in the closure, or a product
    /// of another package, on the SDK platforms its condition names.
    struct SupportedDependency {
        let name: String
        let package: String?
        let platforms: [String]?

        /// The dependency's node in the SDK's graph: a target by name, a
        /// product by its package and name.
        var node: String { package.map { "\($0)/\(name)" } ?? name }

        var swiftSource: String {
            let condition =
                platforms.map { ", condition: .when(platforms: [\($0.joined(separator: ", "))])" }
                ?? ""
            if let package {
                return
                    ".product(name: \(name.debugDescription), package: \(package.debugDescription)\(condition))"
            }
            return ".target(name: \(name.debugDescription)\(condition))"
        }
    }

    private struct Dependency: Decodable {
        private enum CodingKeys: String, CodingKey {
            case target, byName, product
        }

        private struct Condition: Decodable {
            let platformNames: [String]?
            let traits: [String]?
        }

        let name: String
        private let package: String?
        private let condition: Condition?
        private let isProduct: Bool

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let key = container.allKeys.first else {
                throw Failure.unsupportedDeclaration("unrecognized dependency")
            }
            var fields = try container.nestedUnkeyedContainer(forKey: key)
            name = try fields.decode(String.self)
            isProduct = key == .product
            if isProduct {
                package = try fields.decodeIfPresent(String.self)
                // The module aliases, which the SDK's dependencies never use.
                guard try fields.decodeIfPresent([String: String].self) == nil else {
                    throw Failure.unsupportedDeclaration("module aliases of \(name)")
                }
                condition = try fields.decodeIfPresent(Condition.self)
            } else {
                package = nil
                condition = try fields.decodeIfPresent(Condition.self)
            }
        }

        /// The dependency as the SDK declares it, or nil when it holds on no
        /// SDK platform.
        func supported(owner: String) throws -> SupportedDependency? {
            let platforms = SDKSourceClosure.platforms(condition?.platformNames)
            if platforms?.isEmpty == true { return nil }
            guard condition?.traits?.isEmpty != false else {
                throw Failure.unsupportedDeclaration("\(owner) → \(name)")
            }
            if isProduct {
                guard let package else {
                    throw Failure.unsupportedDeclaration("\(owner) → \(name)")
                }
                return SupportedDependency(name: name, package: package, platforms: platforms)
            }
            return SupportedDependency(name: name, package: nil, platforms: platforms)
        }
    }

    private enum Failure: Error {
        case missingManifest
        case unsupportedDeclaration(String)
    }
}

/// A package the SDK depends on, required from the version the monorepo
/// resolves, so an application's other dependencies can share it.
struct SDKPackageDependency: Hashable, Sendable {
    let url: String
    let version: String

    var swiftSource: String {
        ".package(url: \(url.debugDescription), from: \(version.debugDescription))"
    }

    /// The SDK's package dependencies as `Package.resolved` pins them.
    static func resolved(_ contents: [UInt8], identities: [String]) throws -> [Self] {
        struct Resolved: Decodable {
            struct Pin: Decodable {
                struct State: Decodable { let version: String? }
                let identity: String
                let location: String
                let state: State
            }
            let pins: [Pin]
        }
        let pins = try JSONDecoder().decode(Resolved.self, from: Data(contents)).pins
        return try identities.map { identity in
            guard let pin = pins.first(where: { $0.identity == identity }),
                let version = pin.state.version
            else { throw UnresolvedPackage(identity: identity) }
            return SDKPackageDependency(url: pin.location, version: version)
        }
    }

    struct UnresolvedPackage: Error, CustomStringConvertible {
        let identity: String
        var description: String {
            "the SDK depends on \(identity), which Package.resolved does not pin to a version"
        }
    }
}
