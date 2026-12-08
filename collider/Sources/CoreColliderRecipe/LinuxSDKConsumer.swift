import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// Builds the SDK consumer fixture on Linux the way an application developer
/// does: the official Swift toolchain's own `swift build`, no Swift SDK, and the
/// distribution's development packages, against the exported SDK. Dependencies
/// resolve on the host, which reaches the network; the Linux role then builds
/// offline from that resolution and runs the engine client.
struct LinuxSDKConsumer {
    let tasks: [TaskDeclaration]

    init(
        component: ComponentID,
        fixture: FilePath,
        snapshot: ArtifactReference,
        workspace: FilePath,
        builder: LinuxHostConfiguration,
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

        let export = workspace.appending("build-linux-x86_64")
        var build = TaskBuilder(
            id: TaskID(rawValue: "sdk.consumer.linux-x86_64"), component: component)
        build.consume(input)
        build.consume(builder.environmentRecord)
        let _: ArtifactReference = try build.output(
            "build", path: export, validation: .nonEmptyDirectory)
        let package = prepared.appending(ResolveSDKConsumerAction.package)
        let resolved = prepared.appending(ResolveSDKConsumerAction.resolved)
        let scratch = export.appending("scratch")
        let paths = ["--package-path", package.string, "--scratch-path", scratch.string]
        func command(_ executable: CommandSpec.Executable, _ arguments: [String]) -> LinuxCommand {
            LinuxCommand(
                artifactTarget: .linuxBuild,
                environmentRecord: builder.environmentRecordPath,
                executable: executable,
                arguments: arguments,
                workingDirectory: package,
                environment: builder.commandEnvironment(builder.base.environment),
                inputs: [package, resolved],
                outputs: [export])
        }
        let swift = CommandSpec.Executable.path(
            NativeLinuxTarget.swiftToolchainRoot.appending("usr/bin/swift"))
        let buildTask = build.build(
            locks: [lock],
            action: try AnyColliderAction(
                RunSkiaBuildAction(
                    commands: [
                        // The host resolved the dependencies; the build reads
                        // them from its scratch path and never resolves.
                        command(
                            .named("bash"),
                            [
                                "-euc",
                                #"input="$1"; scratch="$2"; mkdir -p "$scratch"; "#
                                    + #"for name in artifacts checkouts repositories workspace-state.json; do "#
                                    + #"rm -rf "$scratch/$name"; "#
                                    + #"if [ -e "$input/$name" ]; then cp -a "$input/$name" "$scratch/$name"; fi; done"#,
                                "seed-resolution", resolved.string, scratch.string,
                            ]),
                        command(swift, ["build"] + paths + ["--disable-automatic-resolution"]),
                        command(swift, ["run"] + paths + ["--skip-build", "EngineConsumer"]),
                    ],
                    exportDirectory: export)))
        tasks = [resolveTask, buildTask]
    }
}

/// Copies the consumer fixture, points the SDK's URL at the exported snapshot,
/// and resolves its dependencies into a directory the build seeds its scratch
/// path from.
struct ResolveSDKConsumerAction: ColliderAction, ColliderActionIdentity {
    static let kind: ActionKind = "core.resolve-sdk-consumer"
    static let package = "package"
    static let resolved = "resolved"
    /// The pinned toolchain's `swift` on Linux, Xcode's on macOS.
    private static let swift = CommandSpec.Executable.path(
        RunnerPlatform.current.operatingSystem == .linux
            ? "/opt/swift/usr/bin/swift" : "/usr/bin/swift")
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
            // Resolution clones the dependencies the fixture's lockfile pins.
            networkAccess: .contentAddressed,
            executionPlatform: .host)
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
