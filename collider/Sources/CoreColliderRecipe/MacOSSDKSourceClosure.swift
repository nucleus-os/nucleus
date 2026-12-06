import ColliderCore
import Foundation

/// Selects source targets from the catalog's root manifest for the macOS
/// export. The catalog's dependency edges include every platform, so use the
/// original declarations to evaluate the platform conditions here.
struct MacOSSDKSourceClosure {
    static let productNames = ["Nucleus", "NucleusEngine", "NucleusFoundation"]

    let targets: [SwiftPackageSourceGraph.Target]
    /// The source declarations of the selected targets, in target order.
    let targetDeclarations: [String]
    /// The targets the products name directly: the facades games import.
    let productTargets: [String]
    /// Each selected target's dependencies on other selected targets, with
    /// platform conditions evaluated for macOS.
    let dependencies: [String: [String]]

    /// The manifest of a local snapshot, whose binary target is the
    /// XCFramework committed beside the sources.
    var manifest: String {
        Self.manifest(
            targetDeclarations: targetDeclarations,
            binaryTarget: ".binaryTarget(name: \"NucleusSkia\", path: \"NucleusSkia.xcframework\")")
    }

    /// The manifest of a published release, whose binary target is the
    /// XCFramework zip SwiftPM downloads and verifies by checksum.
    static func releaseManifest(
        targetDeclarations: [String], url: String, checksum: String
    ) -> String {
        manifest(
            targetDeclarations: targetDeclarations,
            binaryTarget:
                ".binaryTarget(name: \"NucleusSkia\", url: \(url.debugDescription), "
                + "checksum: \(checksum.debugDescription))")
    }

    private static func manifest(targetDeclarations: [String], binaryTarget: String) -> String {
        let products = productNames.map {
            ".library(name: \($0.debugDescription), targets: [\($0.debugDescription)])"
        }
        let entries = targetDeclarations + [binaryTarget]
        return """
            // swift-tools-version: 6.4
            import PackageDescription
            let package = Package(
                name: "NucleusSDK",
                platforms: [.macOS("27")],
                products: [\(products.joined(separator: ", "))],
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
        var declarations: [String: String] = [:]
        var edges: [String: [String]] = [:]
        var selected: [SwiftPackageSourceGraph.Target] = []
        while let name = pending.popLast() {
            guard visited.insert(name).inserted else { continue }
            guard let target = byName[name], !target.isTest else {
                throw Failure.unsupportedDeclaration(name)
            }
            let declaration = try JSONDecoder().decode(
                TargetDeclaration.self, from: Data(target.manifestConfiguration.utf8))
            let dependencies = try declaration.dependencies.flatMap {
                try $0.macOSTargets(owner: name)
            }
            pending.append(contentsOf: dependencies)
            edges[name] = dependencies.sorted()
            declarations[name] = try declaration.swiftSource(name: name, dependencies: dependencies)
            selected.append(target)
        }
        targets = selected.sorted { $0.name < $1.name }
        targetDeclarations = targets.compactMap { declarations[$0.name] }
        dependencies = edges
    }

    private struct TargetDeclaration: Decodable {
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

        func swiftSource(name: String, dependencies: [String]) throws -> String {
            let skiaTargets = ["NucleusSkiaGraphiteBridge", "NucleusTextBackendNative"]
            var dependencies = dependencies
            if skiaTargets.contains(name) { dependencies.append("NucleusSkia") }
            var arguments = [
                "name: \(name.debugDescription)",
                "dependencies: [\(dependencies.map(\.debugDescription).joined(separator: ", "))]",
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
            var grouped: [String: [String]] = [:]
            for setting in settings where setting.condition?.includesMacOS != false {
                // The SDK's Skia targets reach Skia through the xcframework,
                // so the root package's Skia source includes and archive link
                // flags have no counterpart in it.
                if setting.kind["unsafeFlags"] != nil || setting.kind["headerSearchPath"] != nil,
                    skiaTargets.contains(name)
                {
                    continue
                }
                grouped[setting.tool, default: []].append(try setting.swiftSource(owner: name))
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

        var includesMacOS: Bool {
            guard let platformNames, !platformNames.isEmpty else { return true }
            return platformNames.contains("macos")
        }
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

        func swiftSource(owner: String) throws -> String {
            guard let (key, values) = kind.first else {
                throw Failure.unsupportedDeclaration(owner)
            }
            let value = values._0 ?? ""
            switch key {
            case "define":
                let parts = value.split(
                    separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    return
                        ".define(\(String(parts[0]).debugDescription), to: \(String(parts[1]).debugDescription))"
                }
                return ".define(\(value.debugDescription))"
            case "headerSearchPath":
                guard owner == "TracyBridge" else {
                    throw Failure.unsupportedDeclaration("\(owner): \(value)")
                }
                return ".headerSearchPath(\"tracy-public\")"
            case "enableUpcomingFeature", "enableExperimentalFeature", "linkedLibrary",
                "linkedFramework":
                return ".\(key)(\(value.debugDescription))"
            case "interoperabilityMode":
                guard value == "Cxx" else { throw Failure.unsupportedDeclaration(value) }
                return ".interoperabilityMode(.Cxx)"
            case "strictMemorySafety":
                return ".strictMemorySafety()"
            case "treatAllWarnings":
                return ".treatAllWarnings(as: .\(value))"
            case "treatWarning":
                return ".treatWarning(\(value.debugDescription), as: .\(values._1 ?? "error"))"
            default:
                throw Failure.unsupportedDeclaration("\(owner): \(key)")
            }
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
        private let condition: Condition?
        let isProduct: Bool

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let key = container.allKeys.first else {
                throw Failure.unsupportedDeclaration("unrecognized dependency")
            }
            var fields = try container.nestedUnkeyedContainer(forKey: key)
            name = try fields.decode(String.self)
            isProduct = key == .product
            if isProduct {
                condition = nil
            } else {
                condition = try fields.decodeIfPresent(Condition.self)
            }
        }

        func macOSTargets(owner: String) throws -> [String] {
            if let platforms = condition?.platformNames, !platforms.isEmpty,
                !platforms.contains("macos")
            {
                return []
            }
            guard !isProduct, condition?.traits?.isEmpty != false else {
                throw Failure.unsupportedDeclaration("\(owner) → \(name)")
            }
            return [name]
        }
    }

    private enum Failure: Error {
        case missingManifest
        case unsupportedDeclaration(String)
    }
}
