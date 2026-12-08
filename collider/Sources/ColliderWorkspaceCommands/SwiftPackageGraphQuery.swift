import ColliderCore
import ColliderPersistence
import ColliderRuntime
import Foundation
import SystemPackage

/// The source graphs of the package roots the catalog builds from, read from
/// their manifests with the toolchain's own `swift package dump-package`.
///
/// Only local packages are described: each root and every package it reaches
/// through a path dependency. Dumping a manifest evaluates it and resolves
/// nothing, so the query needs no network, no checkouts, and no package
/// manager beyond the toolchain's. Remote dependencies are fixed by each
/// root's `Package.resolved`, which a target reaching one reads instead.
///
/// The roots are fixed for a workspace, so one query serves every graph a
/// command asks for, and the catalog stage that produces it is reused across
/// commands until a manifest changes.
package actor SwiftPackageGraphs {
    private let roots: [FilePath]
    private let graphRoot: FilePath
    private let identityPathMap: IdentityPathMap
    private let environment: [String: String]
    private let runtime: ColliderRuntime
    private let phases: HostPhaseRecorder
    private var document: Task<[FilePath: SwiftPackageSourceGraph], any Error>?

    /// Only the roots with a manifest are described, so a fixture workspace
    /// that is one package is described as that package alone.
    package init(
        roots: [FilePath],
        graphRoot: FilePath,
        identityPathMap: IdentityPathMap,
        environment: [String: String],
        runtime: ColliderRuntime,
        phases: HostPhaseRecorder
    ) {
        self.roots = roots.filter {
            FileManager.default.fileExists(atPath: $0.appending("Package.swift").string)
        }.map(canonicalPackagePath)
        self.graphRoot = graphRoot
        self.identityPathMap = identityPathMap
        self.environment = environment
        self.runtime = runtime
        self.phases = phases
    }

    package func graph(packageRoot: FilePath) async throws -> SwiftPackageSourceGraph {
        let task = document ?? Task { try await materialize() }
        document = task
        let graphs = try await task.value
        guard let graph = graphs[canonicalPackagePath(packageRoot)] else {
            throw SwiftPackageGraphFailure.unknownRoot(packageRoot, roots)
        }
        return graph
    }

    /// One query per set of absolute roots. Graphs name absolute paths, so two
    /// checkouts -- or a fixture workspace beside the real one -- each own
    /// their query and its task state instead of invalidating one another's.
    private var selection: String {
        String(
            ArtifactDigest.sha256(Array(roots.map(\.string).joined(separator: "\n").utf8))
                .hexadecimal.prefix(16))
    }

    private func materialize() async throws -> [FilePath: SwiftPackageSourceGraph] {
        let selection = selection
        let action = SwiftPackageManifestQueryAction(
            roots: roots,
            workRoot: graphRoot.appending("query").appending(selection),
            environment: environment)
        try await runtime.materializeCatalogStage(
            action,
            task: TaskID(rawValue: "catalog.swift-package-graph.\(selection)"),
            stateRoot: graphRoot.appending("state/tasks"),
            identityPathMap: identityPathMap,
            run: phases.run,
            registry: phases.registry)
        let manifests: SwiftPackageManifests
        do {
            manifests = try SwiftPackageManifests(
                document: Data(contentsOf: URL(fileURLWithPath: action.output.string)))
        } catch {
            throw SwiftPackageGraphFailure.invalidDocument(action.output, error)
        }
        var graphs: [FilePath: SwiftPackageSourceGraph] = [:]
        for root in roots {
            graphs[root] = try manifests.sourceGraph(
                root: root,
                directoryExists: { path in
                    (try? FileManager.default.attributesOfItem(atPath: path.string))?[.type]
                        as? FileAttributeType == .typeDirectory
                },
                fileExists: { FileManager.default.fileExists(atPath: $0.string) })
        }
        return graphs
    }
}

/// A package root as the file system resolves it. Foundation's symlink
/// resolution keeps `/var` where the system resolves `/private/var`, and the
/// manifests name the latter, so the system's answer is the one both sides
/// compare.
func canonicalPackagePath(_ path: FilePath) -> FilePath {
    guard let resolved = unsafe realpath(path.string, nil) else {
        return path.lexicallyNormalized()
    }
    defer { unsafe free(resolved) }
    return FilePath(unsafe String(cString: resolved))
}

/// Dumps the manifest of every local package the roots reach.
///
/// Its identity is the roots and the toolchain, a semantic tool. Every
/// manifest file it evaluated is a discovered input, so the catalog stage
/// reruns exactly when one of them changes.
package struct SwiftPackageManifestQueryAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let roots: [FilePath]
        let output: FilePath

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.appendSequence(roots) { $0.append(path: $1) }
            encoder.append(path: output)
        }
    }

    package static let kind: ActionKind = "swiftpm.manifest-query"

    let roots: [FilePath]
    let workRoot: FilePath
    let commandEnvironment: [String: String]

    package var output: FilePath { workRoot.appending("manifests.json") }

    package init(roots: [FilePath], workRoot: FilePath, environment: [String: String]) {
        self.roots = roots
        self.workRoot = workRoot
        commandEnvironment = environment
    }

    package var identity: Identity { Identity(roots: roots, output: output) }

    package var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement("swift", executable: .named("swift"), role: .semantic)
            ],
            effects: [ActionEffect(.readWrite, scope: .output(workRoot))]
                + roots.map { ActionEffect(.read, scope: .input($0)) },
            executionPlatform: ExecutionPlatform(
                operatingSystem: RunnerPlatform.current.operatingSystem,
                architecture: RunnerPlatform.current.architecture))
    }

    package func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(workRoot)
        var manifests: [String: String] = [:]
        var pending = roots
        var loadedFiles: [FilePath] = []
        while let package = pending.popLast() {
            guard manifests[package.string] == nil else { continue }
            let scratch = workRoot.appending("scratch").appending(
                ArtifactDigest.sha256(Array(package.string.utf8)).hexadecimal)
            let result = try await context.commands.execute(
                CommandSpec(
                    executable: .named("swift"),
                    arguments: [
                        "package", "--package-path", package.string,
                        "--scratch-path", scratch.string, "dump-package",
                    ],
                    workingDirectory: workRoot,
                    environment: commandEnvironment,
                    output: .captured(limit: 64 << 20)))
            guard result.status == 0 else {
                throw WorkspaceFailure.message(
                    "swift package dump-package failed for \(package) "
                        + "(status \(result.status)); its output is in this task's log")
            }
            let manifest = result.standardOutput
            manifests[package.string] = manifest
            pending += try SwiftPackageManifests.localDependencies(
                of: Data(manifest.utf8), at: package)
            loadedFiles += Self.manifestFiles(in: package)
        }
        try context.files.write(
            Array(
                JSONSerialization.data(
                    withJSONObject: manifests,
                    options: [.sortedKeys, .withoutEscapingSlashes])),
            to: output)
        context.observations.record(discoveredInputs: loadedFiles)
    }

    /// The package's manifest and every tools-version-specific variant of it:
    /// SwiftPM chooses among them, so each is a file the answer depends on.
    private static func manifestFiles(in package: FilePath) -> [FilePath] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: package.string)) ?? []
        return names.filter {
            $0 == "Package.swift" || ($0.hasPrefix("Package@swift-") && $0.hasSuffix(".swift"))
        }.sorted().map { package.appending($0) }
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        guard try files.metadata(for: output)?.type == .regular else {
            throw WorkspaceFailure.message("the package manifest document is missing: \(output)")
        }
    }
}

/// Dumped manifests of local packages, keyed by package path, and the source
/// graphs they describe.
///
/// Each target, product, and the package itself is identified by its own
/// declaration in the encoding `dump-package` prints, serialized canonically,
/// so a consumer that keys work on one changes exactly when that declaration
/// does.
package struct SwiftPackageManifests {
    private let manifests: [FilePath: [String: Any]]

    package init(document: Data) throws {
        guard
            let object = try JSONSerialization.jsonObject(with: document) as? [String: String]
        else {
            throw SwiftPackageGraphFailure.malformed("the document is not a map of manifests")
        }
        var manifests: [FilePath: [String: Any]] = [:]
        for (path, text) in object {
            manifests[FilePath(path)] = try Self.object(Data(text.utf8), at: FilePath(path))
        }
        self.manifests = manifests
    }

    /// The packages a manifest depends on by path.
    package static func localDependencies(of manifest: Data, at package: FilePath) throws
        -> [FilePath]
    {
        try Self.dependencies(of: object(manifest, at: package)).compactMap(\.path)
    }

    package func sourceGraph(
        root: FilePath,
        directoryExists: (FilePath) -> Bool,
        fileExists: (FilePath) -> Bool
    ) throws -> SwiftPackageSourceGraph {
        var packages: [SwiftPackageSourceGraph.Package] = []
        var visited: Set<FilePath> = []
        var pending = [root]
        var readsPins = false
        while let path = pending.popLast() {
            guard visited.insert(path).inserted else { continue }
            guard let manifest = manifests[path] else {
                throw SwiftPackageGraphFailure.missingPackage(path)
            }
            let dependencies = try Self.dependencies(of: manifest)
            let local = dependencies.compactMap(\.path)
            pending += local
            let package = try Self.package(
                manifest,
                at: path,
                isRoot: path == root,
                dependencies: dependencies,
                localProducts: { dependencyPath in
                    guard let declared = manifests[dependencyPath] else { return nil }
                    return Set(
                        ((declared["products"] as? [[String: Any]]) ?? [])
                            .compactMap { $0["name"] as? String })
                },
                directoryExists: directoryExists)
            readsPins = readsPins || package.targets.contains(where: \.readsPinnedDependencies)
            packages.append(package)
        }
        let pins = root.appending("Package.resolved")
        if readsPins && !fileExists(pins) {
            throw SwiftPackageGraphFailure.malformed(
                "\(root) depends on remote packages but has no Package.resolved")
        }
        return SwiftPackageSourceGraph(
            root: root, packages: packages, pins: fileExists(pins) ? pins : nil)
    }

    private struct Dependency {
        let identity: String
        /// The name a target's `.product(package:)` may use instead of the
        /// identity: for a path dependency, its manifest's name.
        let name: String?
        let path: FilePath?

        func isNamed(_ package: String) -> Bool {
            identity == package.lowercased() || name?.lowercased() == package.lowercased()
        }
    }

    private static func object(_ data: Data, at package: FilePath) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SwiftPackageGraphFailure.malformed("the manifest of \(package) is not an object")
        }
        return object
    }

    private static func dependencies(of manifest: [String: Any]) throws -> [Dependency] {
        try ((manifest["dependencies"] as? [[String: Any]]) ?? []).map { entry in
            guard let (kind, value) = entry.first,
                let fields = (value as? [Any])?.first as? [String: Any],
                let identity = fields["identity"] as? String
            else {
                throw SwiftPackageGraphFailure.malformed("unreadable dependency \(entry)")
            }
            let name = fields["nameForTargetDependencyResolutionOnly"] as? String
            guard kind == "fileSystem" else {
                return Dependency(identity: identity, name: name, path: nil)
            }
            guard let path = fields["path"] as? String else {
                throw SwiftPackageGraphFailure.malformed("path dependency \(identity) has no path")
            }
            return Dependency(
                identity: identity, name: name, path: canonicalPackagePath(FilePath(path)))
        }
    }

    /// The default source directories SwiftPM searches, in its order.
    private static func defaultParents(forType type: String) -> [String] {
        switch type {
        case "test": ["Tests", "Sources", "Source", "src", "srcs"]
        case "plugin": ["Plugins"]
        default: ["Sources", "Source", "src", "srcs"]
        }
    }

    private static func package(
        _ manifest: [String: Any],
        at root: FilePath,
        isRoot: Bool,
        dependencies: [Dependency],
        localProducts: (FilePath) -> Set<String>?,
        directoryExists: (FilePath) -> Bool
    ) throws -> SwiftPackageSourceGraph.Package {
        let name = manifest["name"] as? String ?? root.lastComponent?.string ?? ""
        var packageDeclaration = manifest
        let targets = packageDeclaration.removeValue(forKey: "targets") as? [[String: Any]] ?? []
        let products = packageDeclaration.removeValue(forKey: "products") as? [[String: Any]] ?? []
        packageDeclaration.removeValue(forKey: "dependencies")
        packageDeclaration.removeValue(forKey: "packageKind")
        let targetNames = Set(targets.compactMap { $0["name"] as? String })
        let localDependencyProducts = dependencies.compactMap { dependency in
            dependency.path.flatMap(localProducts)
        }.reduce(into: Set<String>()) { $0.formUnion($1) }

        var describedTargets: [SwiftPackageSourceGraph.Target] = []
        for target in targets {
            guard let targetName = target["name"] as? String,
                let type = target["type"] as? String
            else {
                throw SwiftPackageGraphFailure.malformed("a target of \(root) has no name or type")
            }
            if type == "binary" { continue }
            let path: FilePath
            if let declared = target["path"] as? String {
                path = root.appending(declared)
            } else if let found = defaultParents(forType: type).map({
                root.appending($0).appending(targetName)
            }).first(where: directoryExists) {
                path = found
            } else {
                throw SwiftPackageGraphFailure.malformed(
                    "\(root) declares target \(targetName) with no source directory")
            }
            var targetDependencies: [String] = []
            var productDependencies: [String] = []
            var readsPins = false
            // A plugin a target uses is a product dependency like any other.
            let pluginUsages = ((target["pluginUsages"] as? [[String: Any]]) ?? []).map {
                usage -> [String: Any] in
                guard let (_, value) = usage.first else { return usage }
                return ["product": value]
            }
            for entry in ((target["dependencies"] as? [[String: Any]]) ?? []) + pluginUsages {
                guard let (kind, value) = entry.first, let fields = value as? [Any],
                    let dependencyName = fields.first as? String
                else {
                    throw SwiftPackageGraphFailure.malformed(
                        "unreadable dependency of \(targetName) in \(root)")
                }
                switch kind {
                case "target":
                    targetDependencies.append(dependencyName)
                case "byName" where targetNames.contains(dependencyName):
                    targetDependencies.append(dependencyName)
                case "byName":
                    if localDependencyProducts.contains(dependencyName) {
                        productDependencies.append(dependencyName)
                    } else {
                        readsPins = true
                    }
                case "product":
                    let package = fields.count > 1 ? fields[1] as? String : nil
                    let local = dependencies.first {
                        $0.path != nil && package.map($0.isNamed) ?? false
                    }
                    if let path = local?.path,
                        localProducts(path)?.contains(dependencyName) == true
                    {
                        productDependencies.append(dependencyName)
                    } else if package == nil, localDependencyProducts.contains(dependencyName) {
                        productDependencies.append(dependencyName)
                    } else {
                        readsPins = true
                    }
                default:
                    throw SwiftPackageGraphFailure.malformed(
                        "unknown dependency kind \(kind) of \(targetName) in \(root)")
                }
            }
            let headerSearchPaths = ((target["settings"] as? [[String: Any]]) ?? []).compactMap {
                setting -> FilePath? in
                guard let kind = setting["kind"] as? [String: Any],
                    let header = kind["headerSearchPath"] as? [String: Any],
                    let relative = header["_0"] as? String
                else { return nil }
                return path.appending(relative).lexicallyNormalized()
            }
            describedTargets.append(
                SwiftPackageSourceGraph.Target(
                    name: targetName,
                    path: path,
                    targetDependencies: targetDependencies,
                    productDependencies: productDependencies,
                    isTest: type == "test",
                    readsPinnedDependencies: readsPins,
                    headerSearchPaths: headerSearchPaths,
                    manifestConfiguration: try canonical(target)))
        }

        var describedProducts = try products.map { product in
            guard let productName = product["name"] as? String else {
                throw SwiftPackageGraphFailure.malformed("a product of \(root) has no name")
            }
            return SwiftPackageSourceGraph.Product(
                name: productName,
                targets: product["targets"] as? [String] ?? [],
                manifestConfiguration: try canonical(product))
        }
        // SwiftPM gives a root's executable target a product of its own when no
        // declared product already contains it.
        if isRoot {
            let contained = Set(describedProducts.flatMap(\.targets))
            for target in targets
            where target["type"] as? String == "executable"
                && !contained.contains(target["name"] as? String ?? "")
            {
                let targetName = target["name"] as? String ?? ""
                describedProducts.append(
                    SwiftPackageSourceGraph.Product(
                        name: targetName,
                        targets: [targetName],
                        manifestConfiguration: try canonical([
                            "name": targetName, "targets": [targetName],
                            "type": ["executable": NSNull()],
                        ])))
            }
        }
        return SwiftPackageSourceGraph.Package(
            identity: name,
            root: root,
            dependencyRoots: dependencies.compactMap(\.path),
            products: describedProducts,
            targets: describedTargets,
            manifestConfiguration: try canonical(packageDeclaration))
    }

    private static func canonical(_ value: Any) throws -> String {
        String(
            decoding: try JSONSerialization.data(
                withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
            as: UTF8.self)
    }
}

package enum SwiftPackageGraphFailure: Error, CustomStringConvertible {
    case unknownRoot(FilePath, [FilePath])
    case invalidDocument(FilePath, any Error)
    case missingPackage(FilePath)
    case malformed(String)

    package var description: String {
        switch self {
        case .unknownRoot(let root, let roots):
            "\(root) is not one of the package roots the catalog loads: "
                + roots.map(\.string).joined(separator: ", ")
        case .invalidDocument(let path, let error):
            "the package manifest document at \(path) is unreadable: \(error)"
        case .missingPackage(let path):
            "a package graph reaches \(path) but its manifest was not dumped"
        case .malformed(let message):
            "unexpected package manifest: \(message)"
        }
    }
}
