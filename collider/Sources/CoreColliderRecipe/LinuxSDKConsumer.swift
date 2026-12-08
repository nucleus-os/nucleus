import ColliderCore
import Foundation
import SandboxColliderRecipe
import SystemPackage

/// Builds the SDK consumer fixture on Linux the way an application developer
/// does: the official Swift toolchain's own `swift build`, no Swift SDK, and the
/// distribution's development packages, against the exported SDK. Dependencies
/// resolve on the host, which reaches the network; the arm64 builder then
/// builds offline from that resolution and runs the engine client.
struct LinuxSDKConsumer {
    let tasks: [TaskDeclaration]

    init(
        component: ComponentID,
        fixture: FilePath,
        snapshot: ArtifactReference,
        workspace: FilePath,
        builder: NativeSandboxConfiguration,
        lock: TaskLock
    ) throws {
        let hostSwift = ArtifactInput.tool(.path("/usr/bin/swift"))
        let prepared = workspace.appending("input")
        var resolve = TaskBuilder(
            id: TaskID(rawValue: "sdk.consumer-resolve.linux"), component: component)
        resolve.consume(snapshot)
        let input: ArtifactReference = try resolve.output(
            "input", path: prepared, validation: .nonEmptyDirectory)
        let resolveTask = resolve.build(
            inputs: [.sourceCheckout(fixture), hostSwift],
            locks: [lock],
            action: try AnyColliderAction(
                ResolveSDKConsumerAction(
                    fixture: fixture, snapshot: snapshot.path, workspace: prepared)))

        let export = workspace.appending("build-linux-arm64")
        var build = TaskBuilder(
            id: TaskID(rawValue: "sdk.consumer.linux-arm64"), component: component)
        build.consume(input)
        build.consume(builder.environmentRecord)
        let _: ArtifactReference = try build.output(
            "build", path: export, validation: .nonEmptyDirectory)
        let swift = "/opt/swift/usr/bin/swift"
        let paths = ["--package-path", "/consumer", "--scratch-path", "/export/scratch"]
        func execution(_ arguments: [String]) -> SandboxExecution {
            SandboxExecution(
                executionPlatform: .linuxBuild,
                artifactTarget: .linuxBuild,
                environmentRecord: builder.environmentRecordPath,
                hostname: "sdk-consumer",
                workingDirectory: "/consumer",
                hostWorkingDirectory: prepared,
                mounts: [
                    SandboxMount(
                        source: prepared.appending(ResolveSDKConsumerAction.package),
                        target: "/consumer", access: .readOnly),
                    SandboxMount(
                        source: prepared.appending(ResolveSDKConsumerAction.resolved),
                        target: "/resolved", access: .readOnly),
                    SandboxMount(boundedExport: export, target: "/export"),
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                sandboxEnvironment: [
                    "NUCLEUS_SWIFTPM_INPUT": "/resolved",
                    "NUCLEUS_SWIFTPM_SCRATCH": "/export/scratch",
                    "NUCLEUS_SWIFTPM_PRODUCTS": "/export/products",
                    "NUCLEUS_SWIFTPM_HOST_PRODUCTS": "/export/products",
                ],
                command: ["swiftpm", swift] + arguments,
                environment: builder.base.environment,
                output: .logged)
        }
        let buildTask = build.build(
            locks: [lock],
            action: try AnyColliderAction(
                RunSkiaBuildAction(
                    executions: [
                        execution(["build"] + paths + ["--disable-automatic-resolution"]),
                        execution(["run"] + paths + ["--skip-build", "EngineConsumer"]),
                    ],
                    exportDirectory: export)))
        tasks = [resolveTask, buildTask]
    }
}

/// Copies the consumer fixture, points the SDK's URL at the exported snapshot,
/// and resolves its dependencies into a directory the builder's `swiftpm` mode
/// copies into its scratch path.
struct ResolveSDKConsumerAction: ColliderAction, ColliderActionIdentity {
    static let kind: ActionKind = "core.resolve-sdk-consumer"
    static let package = "package"
    static let resolved = "resolved"
    private static let swift = CommandSpec.Executable.path("/usr/bin/swift")
    private static let sdkURL = "https://github.com/nucleus-os/nucleus-sdk"
    /// SwiftPM clones by running `git` from the search path; the system
    /// directories hold the Xcode `git` shim and nothing the account installed.
    private static let environment = ["PATH": "/usr/bin:/bin"]

    let fixture: FilePath
    let snapshot: FilePath
    let workspace: FilePath

    var identity: Self { self }

    func encode(into encoder: inout IdentityEncoder) {
        encoder.append(path: fixture)
        encoder.append(path: snapshot)
        encoder.append(path: workspace)
        encoder.append(Self.sdkURL)
        for (name, value) in Self.environment.sorted(by: { $0.key < $1.key }) {
            encoder.append(name)
            encoder.append(value)
        }
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [ActionToolRequirement("swift", executable: Self.swift, role: .semantic)],
            effects: [
                ActionEffect(.read, scope: .input(fixture)),
                ActionEffect(.read, scope: .input(snapshot)),
                ActionEffect(.readWrite, scope: .output(workspace)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        if try context.files.metadataWithoutFollowingSymlinks(for: workspace) != nil {
            try context.files.remove(workspace)
        }
        let package = workspace.appending(Self.package)
        let resolved = workspace.appending(Self.resolved)
        try context.files.createDirectory(package)
        try context.files.copy(
            from: fixture.appending("Package.swift"), to: package.appending("Package.swift"))
        try context.files.copyTree(
            from: fixture.appending("Sources"), to: package.appending("Sources"))
        let mirror = URL(fileURLWithPath: snapshot.appending("nucleus-sdk.git").string)
        try await swift(
            [
                "package", "config", "set-mirror", "--original", Self.sdkURL, "--mirror",
                mirror.absoluteString,
            ],
            in: package, context: context)
        let state = workspace.appending(".swiftpm-state")
        try await swift(
            [
                "package", "resolve", "--scratch-path", resolved.string,
                "--disable-dependency-cache",
                "--security-path", state.appending("security").string,
                "--cache-path", state.appending("cache").string,
            ],
            in: package, context: context)
        try context.files.remove(state)
        // The builder copies the resolution into its scratch path when this
        // marker differs from the one already there.
        try context.files.createDirectory(resolved.appending(".collider"))
        try context.files.copy(
            from: package.appending("Package.resolved"),
            to: resolved.appending(".collider/dependencies-resolved"))
    }

    private func swift(
        _ arguments: [String], in directory: FilePath, context: ActionContext
    ) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: Self.swift, arguments: arguments, workingDirectory: directory,
                environment: Self.environment, output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Linux SDK consumer resolution failed")
        }
    }
}
