import ColliderCore
import ColliderPersistence
import ColliderRuntime
import Foundation
import SystemPackage

/// The host build of the pinned SwiftPM fork the launcher produced for this
/// account, from the revision the Linux overlay carries.
///
/// The launcher is the only producer. It builds the executable before Collider
/// starts and describes it -- path, the fingerprint of the sources it was built
/// from, the fork revision, and the toolchain it compiles manifests with -- in a
/// file keyed by this account and this clone, the same key its own build state
/// uses, and names that file in `NUCLEUS_HOST_SWIFTPM_DRIVER_DESCRIPTOR`.
/// Collider never looks for a SwiftPM of its own, so the host and the
/// containers answer package-graph questions with one implementation.
///
/// The driver is a tool of the Collider process, like its compiler, rather
/// than a property of the workspace a context describes: a fixture workspace
/// is described with the driver of the clone running Collider.
package struct HostSwiftPMDriver: Hashable, Sendable {
    private struct Descriptor: Decodable {
        let executable: String
        let fingerprint: String
        let revision: String
        let toolchainBinary: String
    }

    package let executable: FilePath
    package let fingerprint: String
    package let revision: String
    package let toolchainBinary: FilePath

    package init(processEnvironment: [String: String]) throws {
        let descriptor: FilePath
        if let named = processEnvironment["NUCLEUS_HOST_SWIFTPM_DRIVER_DESCRIPTOR"],
            !named.isEmpty
        {
            descriptor = FilePath(named)
        } else {
            descriptor = Self.descriptor(
                workspaceRoot: try resolveWorkspaceRoot(environment: processEnvironment))
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: descriptor.string))
        } catch {
            throw WorkspaceFailure.message(
                "no host SwiftPM driver is described at \(descriptor): the workspace "
                    + "launcher builds it, so run Collider through the installed "
                    + "`collider` command once")
        }
        let decoded = try JSONDecoder().decode(Descriptor.self, from: data)
        executable = FilePath(decoded.executable)
        fingerprint = decoded.fingerprint
        revision = decoded.revision
        toolchainBinary = FilePath(decoded.toolchainBinary)
    }

    /// Where the launcher describes the driver it built for this account and
    /// clone. The clone is keyed exactly as the launcher keys it: the first
    /// sixteen hexadecimal digits of the SHA-256 of the workspace root path.
    static func descriptor(workspaceRoot: FilePath) -> FilePath {
        let home = FilePath(FileManager.default.homeDirectoryForCurrentUser.path)
        #if os(macOS)
        let applicationSupport = home.appending(
            "Library/Application Support/Nucleus/Collider")
        #else
        let configuration =
            ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            .flatMap { $0.isEmpty ? nil : FilePath($0) }
            ?? home.appending(".config")
        let applicationSupport = configuration.appending("nucleus/collider")
        #endif
        let clone = ArtifactDigest.sha256(Array(workspaceRoot.string.utf8))
            .hexadecimal.prefix(16)
        return applicationSupport.appending("launcher/swiftpm-driver-\(clone).json")
    }
}

/// Loads every package root the catalog builds from in one driver process.
///
/// The roots are fixed for a workspace, so one document serves every graph a
/// command asks for, and the catalog stage that produces it is reused across
/// commands until a file the load read changes.
package actor SwiftPackageGraphs {
    private let roots: [FilePath]
    private let graphRoot: FilePath
    private let identityPathMap: IdentityPathMap
    private let environment: [String: String]
    private let runtime: ColliderRuntime
    private let phases: HostPhaseRecorder
    private var document: Task<[FilePath: SwiftPackageSourceGraph], any Error>?

    /// Only the roots with a manifest are loaded, so a fixture workspace that
    /// is one package is described as that package alone.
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
        }
        self.graphRoot = graphRoot
        self.identityPathMap = identityPathMap
        self.environment = environment
        self.runtime = runtime
        self.phases = phases
    }

    package func graph(packageRoot: FilePath) async throws -> SwiftPackageSourceGraph {
        let task =
            document
            ?? Task { try await materialize() }
        document = task
        let graphs = try await task.value
        guard let graph = graphs[canonical(packageRoot)] else {
            throw SwiftPackageGraphFailure.unknownRoot(packageRoot, roots)
        }
        return graph
    }

    /// The scratch a root's workspace resolves into, named by the root's
    /// canonical placement so two checkouts of one revision share it.
    package nonisolated func scratch(for packageRoot: FilePath) -> FilePath {
        graphRoot.appending("package-graph/scratch").appending(
            ArtifactDigest.sha256(
                Array(identityPathMap.canonicalize(canonical(packageRoot).string).utf8)
            ).hexadecimal)
    }

    /// One query per set of absolute roots. The document names absolute
    /// paths, so two checkouts -- or a fixture workspace beside the real one --
    /// each own their query and its task state instead of invalidating one
    /// another's on every command.
    private var selection: String {
        String(
            ArtifactDigest.sha256(
                Array(roots.map { canonical($0).string }.joined(separator: "\n").utf8)
            ).hexadecimal.prefix(16))
    }

    private func materialize() async throws -> [FilePath: SwiftPackageSourceGraph] {
        let selection = selection
        let action = try SwiftPackageGraphQueryAction(
            driver: HostSwiftPMDriver(
                processEnvironment: ProcessInfo.processInfo.environment),
            roots: roots.map {
                SwiftPackageGraphQueryAction.Root(
                    packagePath: canonical($0), scratchPath: scratch(for: $0))
            },
            cachePath: graphRoot.appending("package-graph/cache"),
            workRoot: graphRoot.appending("query").appending(selection),
            environment: environment)
        try await runtime.materializeCatalogStage(
            action,
            task: TaskID(rawValue: "catalog.swift-package-graph.\(selection)"),
            stateRoot: graphRoot.appending("state/tasks"),
            identityPathMap: identityPathMap,
            run: phases.run,
            registry: phases.registry)
        let document: SwiftPackageGraphDocument
        do {
            document = try JSONDecoder().decode(
                SwiftPackageGraphDocument.self,
                from: Data(contentsOf: URL(fileURLWithPath: action.output.string)))
        } catch {
            throw SwiftPackageGraphFailure.invalidDocument(action.output, error)
        }
        return try document.sourceGraphs(keyedBy: canonical)
    }

    private nonisolated func canonical(_ path: FilePath) -> FilePath {
        canonicalPackagePath(path)
    }
}

/// A package root as the file system resolves it. Foundation's symlink
/// resolution keeps `/var` where the system resolves `/private/var`, and SwiftPM
/// reports the latter, so the system's answer is the one both sides compare.
func canonicalPackagePath(_ path: FilePath) -> FilePath {
    guard let resolved = unsafe realpath(path.string, nil) else {
        return path.lexicallyNormalized()
    }
    defer { unsafe free(resolved) }
    return FilePath(unsafe String(cString: resolved))
}

/// Asks the host SwiftPM driver for the package graph of a set of roots.
///
/// Its declared identity is the driver build, the request, and each root's
/// resolution file. Everything else the answer depends on -- every manifest
/// the load evaluated, local or checked out -- is reported as a discovered
/// input, so the catalog stage reruns exactly when one of them changes.
package struct SwiftPackageGraphQueryAction: ColliderAction {
    package struct Root: Hashable, Sendable {
        package let packagePath: FilePath
        package let scratchPath: FilePath
    }

    package struct Identity: ColliderActionIdentity {
        let driverFingerprint: String
        let roots: [Root]
        let cachePath: FilePath
        let output: FilePath
        let resolutions: [ArtifactDigest?]

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(driverFingerprint)
            encoder.appendSequence(zip(roots, resolutions).map { $0 }) { entry, root in
                entry.append(path: root.0.packagePath)
                entry.append(path: root.0.scratchPath)
                entry.appendOptional(root.1) { $0.append(bytes: $1.bytes) }
            }
            encoder.append(path: cachePath)
            encoder.append(path: output)
        }
    }

    package static let kind: ActionKind = "swiftpm.graph-query"

    let driver: HostSwiftPMDriver
    let roots: [Root]
    let cachePath: FilePath
    let workRoot: FilePath
    let commandEnvironment: [String: String]
    private let resolutions: [ArtifactDigest?]

    package var output: FilePath { workRoot.appending("graph.json") }

    package init(
        driver: HostSwiftPMDriver,
        roots: [Root],
        cachePath: FilePath,
        workRoot: FilePath,
        environment: [String: String]
    ) throws {
        self.driver = driver
        self.roots = roots
        self.cachePath = cachePath
        self.workRoot = workRoot
        commandEnvironment = environment
        resolutions = try roots.map { root in
            let lock = root.packagePath.appending("Package.resolved")
            return FileManager.default.fileExists(atPath: lock.string)
                ? try ArtifactHasher.digest(file: lock) : nil
        }
    }

    package var identity: Identity {
        Identity(
            driverFingerprint: driver.fingerprint,
            roots: roots,
            cachePath: cachePath,
            output: output,
            resolutions: resolutions)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.readWrite, scope: .output(workRoot)),
                ActionEffect(.readWrite, scope: .scratch(cachePath)),
            ]
                + roots.flatMap {
                    [
                        ActionEffect(.read, scope: .input($0.packagePath)),
                        ActionEffect(.readWrite, scope: .scratch($0.scratchPath)),
                    ]
                },
            executionPlatform: .macOSARM64Native)
    }

    package func execute(in context: ActionContext) async throws {
        let request = workRoot.appending("request.json")
        let events = workRoot.appending("events.jsonl")
        try context.files.createDirectory(workRoot)
        try context.files.write(
            Array(
                JSONEncoder.sortedWithoutEscapingSlashes.encode(
                    GraphRequest(
                        graph: .init(
                            roots: roots.map {
                                .init(
                                    packagePath: $0.packagePath.string,
                                    scratchPath: $0.scratchPath.string)
                            },
                            outputPath: output.string),
                        packagePath: roots[0].packagePath.string,
                        scratchPath: roots[0].scratchPath.string,
                        cachePath: cachePath.string))),
            to: request)
        var driverEnvironment = commandEnvironment
        driverEnvironment["SWIFTPM_EXEC_NAME"] = "swift-nucleus-driver"
        driverEnvironment["SWIFTPM_CUSTOM_BIN_DIR"] = driver.toolchainBinary.string
        driverEnvironment["GIT_TERMINAL_PROMPT"] = "0"
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .path(driver.executable),
                arguments: [
                    "--request-path", request.string, "--events-path", events.string,
                ],
                workingDirectory: workRoot,
                environment: driverEnvironment,
                output: .logged))
        guard result.status == 0 else {
            throw WorkspaceFailure.message(
                "the host SwiftPM driver could not load the package graph "
                    + "(status \(result.status)); its output is in this task's log")
        }
        let document = try JSONDecoder().decode(
            SwiftPackageGraphDocument.self,
            from: Data(context.files.read(output)))
        context.observations.record(
            discoveredInputs: document.loadedFiles.map { FilePath($0) })
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        guard try files.metadata(for: output)?.type == .regular else {
            throw WorkspaceFailure.message(
                "the package graph document is missing: \(output)")
        }
    }
}

/// The driver request for a `graph` operation. The build fields are the
/// request's required shape; a graph load reads none of them.
private struct GraphRequest: Encodable {
    struct Graph: Encodable {
        struct Root: Encodable {
            let packagePath: String
            let scratchPath: String
        }

        let roots: [Root]
        let outputPath: String
    }

    let operation = "graph"
    let graph: Graph
    let packagePath: String
    let scratchPath: String
    let cachePath: String
    let buildSystem = "swiftbuild"
    let configuration = "debug"
    let jobs: UInt32 = 1
    let toolsetPaths: [String] = []
    let staticSwiftStandardLibrary = false
    let forceResolvedVersions = true
    let traits: [String] = []
    let swiftCompilerFlags: [String] = []
    let cCompilerFlags: [String] = []
    let cxxCompilerFlags: [String] = []
    let linkerFlags: [String] = []
}

/// The driver's `graph` document, decoded exactly as written.
struct SwiftPackageGraphDocument: Decodable {
    struct Root: Decodable {
        let path: String
        let packages: [String]
        let dependencies: [String: [String]]
    }

    struct Package: Decodable {
        let identity: String
        let name: String
        let path: String
        let isLocal: Bool
        let configuration: String
        let products: [Product]
        let targets: [Target]
    }

    struct Product: Decodable {
        let name: String
        let targets: [String]
        let configuration: String
    }

    struct Target: Decodable {
        let name: String
        let type: String
        let path: String
        let targetDependencies: [String]
        let productDependencies: [String]
        let headerSearchPaths: [String]
        let configuration: String
    }

    let roots: [Root]
    let packages: [Package]
    let loadedFiles: [String]

    /// One source graph per root, each holding exactly that root's closure.
    func sourceGraphs(
        keyedBy key: (FilePath) -> FilePath
    ) throws -> [FilePath: SwiftPackageSourceGraph] {
        let packageByPath = Dictionary(
            uniqueKeysWithValues: packages.map { ($0.path, $0) })
        var graphs: [FilePath: SwiftPackageSourceGraph] = [:]
        for root in roots {
            graphs[key(FilePath(root.path))] = SwiftPackageSourceGraph(
                root: FilePath(root.path),
                packages: try root.packages.map { path in
                    guard let package = packageByPath[path] else {
                        throw SwiftPackageGraphFailure.missingPackage(path)
                    }
                    return SwiftPackageSourceGraph.Package(
                        identity: package.name,
                        root: FilePath(package.path),
                        isLocal: package.isLocal,
                        dependencyRoots: (root.dependencies[path] ?? []).map { FilePath($0) },
                        products: package.products.map {
                            SwiftPackageSourceGraph.Product(
                                name: $0.name,
                                targets: $0.targets,
                                manifestConfiguration: $0.configuration)
                        },
                        targets: package.targets.map {
                            SwiftPackageSourceGraph.Target(
                                name: $0.name,
                                path: FilePath($0.path),
                                targetDependencies: $0.targetDependencies,
                                productDependencies: $0.productDependencies,
                                isTest: $0.type == "test",
                                headerSearchPaths: $0.headerSearchPaths.map { FilePath($0) },
                                manifestConfiguration: $0.configuration)
                        },
                        manifestConfiguration: package.configuration)
                })
        }
        return graphs
    }
}

package enum SwiftPackageGraphFailure: Error, CustomStringConvertible {
    case unknownRoot(FilePath, [FilePath])
    case invalidDocument(FilePath, any Error)
    case missingPackage(String)

    package var description: String {
        switch self {
        case .unknownRoot(let root, let roots):
            "\(root) is not one of the package roots the catalog loads: "
                + roots.map(\.string).joined(separator: ", ")
        case .invalidDocument(let path, let error):
            "the host SwiftPM driver wrote an unreadable package graph at \(path): \(error)"
        case .missingPackage(let path):
            "the package graph names \(path) in a root's closure but does not describe it"
        }
    }
}

extension JSONEncoder {
    fileprivate static var sortedWithoutEscapingSlashes: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
