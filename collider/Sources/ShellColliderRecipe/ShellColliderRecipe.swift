import ColliderCore
import SystemPackage

/// The development runtime `collider run` builds: the build that produces its
/// products, and the directory the assembled runtime is written to.
public struct ShellDevelopmentRuntimeConfiguration: RecipeConfiguration {
    public let swiftPM: SwiftPMInvocation
    /// The runtime prefix `collider run` launches, a build output the shell
    /// owns. Its parent directory is the shell's runtime storage.
    public let runtime: FilePath
    public let sessionPackage: FilePath
    public let buildMetadata: String
    public let environment: [String: String]

    public init(
        swiftPM: SwiftPMInvocation,
        runtime: FilePath,
        sessionPackage: FilePath,
        buildMetadata: String,
        environment: [String: String]
    ) {
        self.swiftPM = swiftPM
        self.runtime = runtime
        self.sessionPackage = sessionPackage
        self.buildMetadata = buildMetadata
        self.environment = environment
    }
}

/// The shell's development-runtime entrypoint: the runtime `collider run`
/// builds and launches. It is a build output, not an installation of the
/// product, which native packages own.
package enum ShellEntrypoints {
    package static let developmentRuntime = ComponentEntrypointID(
        rawValue: "development-runtime")
}

public enum ShellColliderRecipe: ColliderComponent {
    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "shell"),
        canonicalName: "shell",
        directoryName: "shell")

    public static func makeComponent(
        in context: RecipeContext
    ) throws -> ComponentDefinition {
        #if os(Linux)
        let tracy = try tracyReceiversTask(in: context)
        var tasks = [tracy]
        var entrypoints = [ComponentEntrypoint(id: .bootstrap, roots: [tracy.id])]
        var storage = [
            StorageDeclaration(
                id: "shell-tracy-receivers",
                owner: descriptor.id,
                producers: [.task(tracy.id)],
                storageClass: .incremental,
                root: context.repositoryRoot.appending("compositor/.tracy-build"),
                safetyRoot: context.repositoryRoot.appending("compositor"),
                retentionPolicy: .singleWorkingSet)
        ]
        // Only `collider run` configures a development runtime; every other
        // catalog plans none.
        if let configuration = try context.configurationIfPresent(
            ShellDevelopmentRuntimeConfiguration.self,
            for: descriptor.id)
        {
            let runtime = try developmentRuntimeTask(
                configuration: configuration,
                repositoryRoot: context.repositoryRoot)
            tasks.append(runtime)
            entrypoints.append(
                ComponentEntrypoint(
                    id: ShellEntrypoints.developmentRuntime, roots: [runtime.id]))
            let root = configuration.runtime.removingLastComponent()
            storage.append(
                StorageDeclaration(
                    id: "shell-development-runtime",
                    owner: descriptor.id,
                    producers: [.task(runtime.id)],
                    storageClass: .incremental,
                    root: root,
                    safetyRoot: root.removingLastComponent(),
                    retentionPolicy: .singleWorkingSet))
        }
        return try ComponentDefinition(
            descriptor: descriptor,
            tasks: tasks,
            entrypoints: entrypoints,
            storage: storage)
        #else
        return try ComponentDefinition(
            descriptor: descriptor,
            tasks: [],
            entrypoints: [])
        #endif
    }

    #if os(Linux)
    private static func developmentRuntimeTask(
        configuration: ShellDevelopmentRuntimeConfiguration,
        repositoryRoot: FilePath
    ) throws -> TaskDeclaration {
        let products = [
            "NucleusCompositor",
            "NucleusSessionSupervisor",
            "NucleusConfigService",
            "NucleusControlService",
            "NucleusShell",
            "NucleusShellPamHelper",
            "nucleus",
        ]
        let requirements = products.map { product in
            configuration.swiftPM.product(
                package: "nucleus",
                product: product,
                packageRoot: repositoryRoot,
                environment: configuration.environment,
                expectedOutputs: [
                    PathPostcondition(
                        path: configuration.swiftPM.executable(product),
                        validation: .executableFile)
                ])
        }
        var inputs: [ArtifactInput] = [configuration.swiftPM.identityInput]
        inputs.append(
            contentsOf: RuntimeHostIntegration.sourceFiles.map {
                .file(configuration.sessionPackage.appending($0))
            })
        var builder = TaskBuilder(
            id: TaskID(rawValue: "shell.development-runtime"),
            component: descriptor.id)
        let _: ArtifactReference = try builder.output(
            "runtime",
            path: configuration.runtime,
            validation: .nonEmptyDirectory)
        return builder.build(
            swiftProducts: requirements,
            inputs: inputs,
            locks: [.checkout("shell-development-runtime")],
            action: try AnyColliderAction(
                AssembleDevelopmentRuntimeAction(configuration: configuration)))
    }

    private static func tracyReceiversTask(
        in context: RecipeContext
    ) throws -> TaskDeclaration {
        let source = context.repositoryRoot.appending(
            "swift-tracy/third-party/tracy")
        let build = context.repositoryRoot.appending(
            "compositor/.tracy-build")
        var environment = context.environment
        environment["CPM_SOURCE_CACHE"] = build.appending(".cpm-cache").string
        var builder = TaskBuilder(
            id: TaskID(rawValue: "shell.tracy-receivers"),
            component: descriptor.id)
        let _: ExecutableReference = try builder.executableOutput(
            "tracy-capture",
            path: build.appending("tracy-capture"))
        let _: ExecutableReference = try builder.executableOutput(
            "tracy-csvexport",
            path: build.appending("tracy-csvexport"))
        return builder.build(
            inputs: [
                .sourceCheckout(source),
                .tool(.named("cmake")),
            ],
            locks: [.checkout("shell-tracy-receivers")],
            action:
                try AnyColliderAction(
                    BuildTracyReceiversAction(
                        source: source,
                        build: build,
                        workingDirectory: context.repositoryRoot,
                        environment: environment)))
    }
    #endif
}

#if os(Linux)
private struct BuildTracyReceiversAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let source: FilePath
        let build: FilePath
        let workingDirectory: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: source)
            encoder.append(path: build)
            encoder.append(path: workingDirectory)
            encoder.append("tracy-capture\0capture")
            encoder.append("tracy-csvexport\0csvexport")
        }
    }

    static let kind: ActionKind = "shell.build-tracy-receivers"

    let source: FilePath
    let build: FilePath
    let workingDirectory: FilePath
    let environment: [String: String]

    var identity: Identity {
        Identity(
            source: source,
            build: build,
            workingDirectory: workingDirectory)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "cmake",
                    executable: .named("cmake"),
                    role: .semantic)
            ],
            effects: [
                ActionEffect(.read, scope: .checkout(source)),
                ActionEffect(.readWrite, scope: .output(build)),
            ],
            executionPlatform: .linuxX86_64Native,
            artifactTarget: .linuxX86_64)
    }

    func execute(in context: ActionContext) async throws {
        for directory in [
            "source", "build-tracy-capture", "build-tracy-csvexport",
        ] {
            try context.files.remove(build.appending(directory))
        }
        try context.files.createDirectory(build)
        for (name, subdirectory) in [
            ("tracy-capture", "capture"),
            ("tracy-csvexport", "csvexport"),
        ] {
            let toolBuild = build.appending("build-submodule-\(name)")
            try await run(
                [
                    "-S", source.appending(subdirectory).string,
                    "-B", toolBuild.string,
                    "-DCMAKE_BUILD_TYPE=Release",
                    "-DDOWNLOAD_CAPSTONE=ON",
                ],
                context: context)
            try await run(
                [
                    "--build", toolBuild.string, "--parallel",
                    "--target", name,
                ],
                context: context)
            try context.files.copy(
                from: toolBuild.appending(name),
                to: build.appending(name))
        }
    }

    private func run(
        _ arguments: [String],
        context: ActionContext
    ) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .named("cmake"),
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Tracy receiver build failed")
        }
    }
}

#endif
