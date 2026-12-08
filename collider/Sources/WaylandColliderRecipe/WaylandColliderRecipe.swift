import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

public enum WaylandColliderRecipe {
    package struct ComponentArtifacts: Sendable {
        package let component: ComponentDefinition
    }

    package struct Generation: Sendable {
        package let tasks: [TaskDeclaration]
        package let task: TaskDeclaration
        package let verification: TaskDeclaration
        package let mappings: [GeneratedSourceMapping]
    }

    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "wayland"),
        canonicalName: "wayland",
        directoryName: "swift-wayland")

    package static func prepare(
        in context: RecipeContext,
        native: LinuxHostGraph
    ) throws -> ComponentArtifacts {
        let root = context.componentRoot(descriptor)
        // libwayland, its headers, and wayland-scanner are Ubuntu's
        // (libwayland-dev and libwayland-bin), the libwayland the shipped
        // packages run against; generation needs only the scanner.
        let nativeTarget = NativeLinuxTarget.builder
        let generation = try generate(
            root: root,
            generationRoot: context.cacheRoot.appending("generation/wayland"),
            environment: context.environment,
            swiftPM: context.swiftPM(.linux(nativeTarget.architecture, configuration: .release)),
            builder: native.builder)
        let tasks = generation.tasks
        let storage = [
            // What generation produces. It was staging for a publication into
            // the checkout; now it is the output itself, and the committed copy
            // is authored state no task declares itself the producer of.
            StorageDeclaration(
                id: "wayland-generated-sources",
                owner: descriptor.id,
                producers: [.task(generation.task.id)],
                storageClass: .published,
                root: context.cacheRoot.appending("generation/wayland"),
                safetyRoot: context.cacheRoot.appending("generation"),
                retentionPolicy: .singleWorkingSet)
        ]
        let component = try ComponentDefinition(
            descriptor: descriptor,
            tasks: tasks,
            entrypoints: [
                ComponentEntrypoint(id: .generate, roots: [generation.task.id]),
                ComponentEntrypoint(
                    id: .verifyGeneratedSources,
                    roots: [generation.verification.id]),
            ],
            storage: storage,
            generatedSources: generation.mappings)
        return ComponentArtifacts(component: component)
    }

    package static func generate(
        root: FilePath,
        generationRoot: FilePath,
        environment: [String: String],
        swiftPM: SwiftPMInvocation,
        builder: LinuxHostConfiguration
    ) throws -> Generation {
        let protocolsRoot = root.appending("Protocols")
        let records = try protocolRecords(under: protocolsRoot)
        let server = root.appending("Sources/WaylandServerC")
        let client = root.appending("Sources/WaylandClientC")
        let protocols = root.appending(
            "protocol-runtime/Sources/WaylandProtocolsC")
        let serverDispatchRoot = root.appending(
            "Sources/WaylandServerDispatch")
        let serverDispatch = serverDispatchRoot.appending("Generated")
        let clientDispatchRoot = root.appending(
            "Sources/WaylandClientDispatch")
        let clientDispatch = clientDispatchRoot.appending("Generated")
        let protocolTypesRoot = root.appending(
            "protocol-runtime/Sources/WaylandProtocolTypes")
        let protocolTypes = protocolTypesRoot.appending("Generated")
        let generatedDirectories = [
            server, client, protocols, protocolTypes, serverDispatch, clientDispatch,
        ]
        let generatedServer = waylandGeneratedDirectory(
            "server-c", under: generationRoot)
        let generatedClient = waylandGeneratedDirectory(
            "client-c", under: generationRoot)
        let generatedProtocols = waylandGeneratedDirectory(
            "protocols-c", under: generationRoot)
        let generatedProtocolTypes = waylandGeneratedDirectory(
            "protocol-types", under: generationRoot)
        let generatedServerDispatch = waylandGeneratedDirectory(
            "server-dispatch", under: generationRoot)
        let generatedClientDispatch = waylandGeneratedDirectory(
            "client-dispatch", under: generationRoot)
        let generatedOutputDirectories = [
            generatedServer,
            generatedClient,
            generatedProtocols,
            generatedProtocolTypes,
            generatedServerDispatch,
            generatedClientDispatch,
        ]
        // The core protocol, vendored beside wayland-protocols: generation
        // reads protocol definitions as data, never the library's sources.
        let waylandXML = protocolsRoot.appending("wayland/wayland.xml")
        var generatorBuilder = TaskBuilder(
            id: TaskID(rawValue: "wayland.generator"),
            component: descriptor.id)
        generatorBuilder.consume(builder.environmentRecord)
        let generator: ExecutableReference =
            try generatorBuilder.executableOutput(
                "executable",
                path: swiftPM.executable("SwiftWaylandGen"))
        let generatorTask = generatorBuilder.build(
            swiftProducts: [
                swiftPM.product(
                    package: "swift-wayland",
                    product: "SwiftWaylandGen",
                    packageRoot: root,
                    environment: environment,
                    compilationArtifacts: ArtifactReferenceSet(builder.nativeSysroot),
                    expectedOutputs: [
                        PathPostcondition(
                            path: generator.path,
                            validation: .executableFile)
                    ])
            ],
            locks: [.checkout("wayland")])
        let path = { (path: FilePath) in path.string }
        var scannerArguments: [String] = []
        for record in records {
            scannerArguments += [
                "server-header", path(record.path),
                path(
                    generatedServer.appending("\(record.name)-server-protocol.h")),
                "client-header", path(record.path),
                path(
                    generatedClient.appending("\(record.name)-client-protocol.h")),
                "public-code", path(record.path),
                path(
                    generatedProtocols.appending("\(record.name)-protocol.c")),
            ]
        }
        let manifests = [
            generatedServer.appending("generated-protocols.tsv"),
            generatedClient.appending("generated-protocols.tsv"),
        ]
        var task = TaskBuilder(
            id: TaskID(rawValue: "wayland.generate"),
            component: ComponentID(rawValue: "wayland"))
        task.consume(generator)
        task.consume(builder.environmentRecord)
        var generatedOutputs: [ArtifactReference] = []
        for (index, directory) in generatedOutputDirectories.enumerated() {
            let output: ArtifactReference = try task.output(
                OutputSlotID(rawValue: "generated-\(index)"),
                path: directory,
                validation: .nonEmptyDirectory)
            generatedOutputs.append(output)
        }
        let generationTask = task.build(
            inputs: [
                .sourceCheckout(root.appending("Protocols")),
                .tool(.named("wayland-scanner")),
            ],
            locks: [.checkout("wayland")],
            action:
                try AnyColliderAction(
                    GenerateWaylandSwiftSourcesAction(
                        generator: generator,
                        protocolsRoot: protocolsRoot,
                        waylandXML: waylandXML,
                        generatedDirectories: generatedDirectories,
                        generatedOutputDirectories: generatedOutputDirectories,
                        generatedProtocols: generatedProtocols,
                        commands: [
                            sourceGenerationCommand(
                                root: root,
                                generatedDirectories: generatedOutputDirectories,
                                generatorScratch: swiftPM.productsDirectory,
                                builder: builder,
                                command: [generator.path.string]
                                    + serverArguments(
                                        protocolsRoot: protocolsRoot,
                                        protocolTypes: generatedProtocolTypes,
                                        serverDispatch: generatedServerDispatch,
                                        server: generatedServer,
                                        waylandXML: waylandXML,
                                        xmlPaths: records.map(\.path)),
                                environment: environment),
                            sourceGenerationCommand(
                                root: root,
                                generatedDirectories: generatedOutputDirectories,
                                generatorScratch: swiftPM.productsDirectory,
                                builder: builder,
                                command: [
                                    "sh", "-eu", "-c",
                                    "while [ \"$#\" -ne 0 ]; do "
                                        + "wayland-scanner \"$1\" \"$2\" \"$3\"; shift 3; done",
                                    "wayland-scanner",
                                ] + scannerArguments,
                                environment: environment),
                            sourceGenerationCommand(
                                root: root,
                                generatedDirectories: generatedOutputDirectories,
                                generatorScratch: swiftPM.productsDirectory,
                                builder: builder,
                                command: [generator.path.string]
                                    + clientArguments(
                                        protocolsRoot: protocolsRoot,
                                        clientDispatch: generatedClientDispatch,
                                        client: generatedClient,
                                        waylandXML: waylandXML,
                                        xmlPaths: records.map(\.path)),
                                environment: environment),
                        ],
                        manifests: manifests))
        )
        let mappings = zip(generatedOutputDirectories, generatedDirectories).map {
            GeneratedSourceMapping(generated: $0, committed: $1)
        }
        var verifier = TaskBuilder(
            id: TaskID(rawValue: "wayland.verify-generated-sources"),
            component: descriptor.id)
        for output in generatedOutputs {
            verifier.consume(output)
        }
        let verificationTask = verifier.build(
            inputs: generatedDirectories.map { .sourceCheckout($0) },
            locks: [.checkout("wayland")],
            action:
                try AnyColliderAction(
                    VerifyWaylandGeneratedSourcesAction(mappings: mappings)))
        return Generation(
            tasks: [generatorTask, generationTask, verificationTask],
            task: generationTask,
            verification: verificationTask,
            mappings: mappings)
    }
}

enum WaylandGenerationFailure: Error {
    case mismatchedDirectorySets
    case emptyOutput(FilePath)
}

func waylandGeneratedDirectory(
    _ name: String,
    under generationRoot: FilePath
) -> FilePath {
    generationRoot.appending(name)
}

/// One source generation command, run at the checkout with the generator's
/// products as inputs.
func sourceGenerationCommand(
    root: FilePath,
    generatedDirectories: [FilePath],
    generatorScratch: FilePath,
    builder: LinuxHostConfiguration,
    command: [String],
    environment: [String: String]
) -> LinuxCommand {
    LinuxCommand(
        artifactTarget: NativeLinuxTarget.builder.artifactTarget,
        environmentRecord: builder.environmentRecordPath,
        executable: .named(command[0]),
        arguments: Array(command.dropFirst()),
        workingDirectory: root,
        environment: builder.commandEnvironment(environment),
        inputs: [root, generatorScratch],
        outputs: generatedDirectories)
}

func serverArguments(
    protocolsRoot: FilePath,
    protocolTypes: FilePath,
    serverDispatch: FilePath,
    server: FilePath,
    waylandXML: FilePath,
    xmlPaths: [FilePath]
) -> [String] {
    let path = { (path: FilePath) in path.string }
    return [
        "--mode", "server",
        "--module", "WaylandServerC",
        "--search-dir", path(protocolsRoot.appending("protocols")),
        "--search-dir", path(protocolsRoot.appending("wayland-protocols")),
        "--types", path(protocolTypes),
        "--dispatch", path(serverDispatch),
        path(server),
        path(waylandXML),
    ] + xmlPaths.map(path)
}

func clientArguments(
    protocolsRoot: FilePath,
    clientDispatch: FilePath,
    client: FilePath,
    waylandXML: FilePath,
    xmlPaths: [FilePath]
) -> [String] {
    let path = { (path: FilePath) in path.string }
    return [
        "--mode", "client",
        "--module", "WaylandClientC",
        "--search-dir", path(protocolsRoot.appending("protocols")),
        "--search-dir", path(protocolsRoot.appending("wayland-protocols")),
        "--dispatch", path(clientDispatch),
        path(client),
        path(waylandXML),
    ] + xmlPaths.map(path)
}

struct WaylandProtocolRecord {
    let name: String
    let path: FilePath
}

let excludedProtocolSuffixes = [
    // The core protocol: libwayland itself provides its interfaces and
    // headers, so only the Swift generator reads it.
    "wayland/wayland.xml",
    "wayland-protocols/unstable/tablet/tablet-unstable-v2.xml",
    "wayland-protocols/unstable/xdg-shell/xdg-shell-unstable-v5.xml",
    "wayland-protocols/unstable/linux-dmabuf/linux-dmabuf-unstable-v1.xml",
    "protocols/presentation-time.xml",
]

func protocolRecords(
    under protocolsRoot: FilePath
) throws -> [WaylandProtocolRecord] {
    let manager = FileManager.default
    guard
        let enumerator = manager.enumerator(
            at: URL(fileURLWithPath: protocolsRoot.string),
            includingPropertiesForKeys: [.isRegularFileKey])
    else {
        throw WaylandRecipeFailure.cannotEnumerate(protocolsRoot)
    }
    var records: [WaylandProtocolRecord] = []
    for case let url as URL in enumerator where url.pathExtension == "xml" {
        if url.lastPathComponent == "wayland.xml"
            || excludedProtocolSuffixes.contains(where: { url.path.hasSuffix($0) })
        {
            continue
        }
        let source = try String(contentsOf: url, encoding: .utf8)
        guard let match = source.firstMatch(of: /<protocol\s+name\s*=\s*"([^"]+)"/)
        else { continue }
        records.append(
            WaylandProtocolRecord(
                name: String(match.1),
                path: FilePath(url.path(percentEncoded: false))))
    }
    return records.sorted { $0.path.string < $1.path.string }
}

public enum WaylandRecipeFailure: Error, CustomStringConvertible {
    case cannotEnumerate(FilePath)

    public var description: String {
        switch self {
        case .cannotEnumerate(let path):
            "cannot enumerate vendored Wayland protocols at \(path)"
        }
    }
}
