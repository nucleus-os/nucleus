import ColliderCore
import SystemPackage

package struct PublishLinuxRuntimeArtifactAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        package let execution: SandboxExecution

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: SandboxExecutionActionIdentity(execution))
        }
    }

    package static let kind: ActionKind = "linux.publish-runtime-artifact"

    private let execution: SandboxExecution
    private let pipeline: SandboxExecutionPipeline
    private let artifactRoot: FilePath

    package var identity: Identity { Identity(execution: execution) }
    package var requirements: ActionRequirements { pipeline.requirements }

    package init(
        runtimeSwiftPM: SwiftPMInvocation,
        assemblerSwiftPM: SwiftPMInvocation,
        architecture: PlatformArchitecture,
        targetLibraryRoots: [FilePath],
        artifactRoot: FilePath,
        generationsRoot: FilePath,
        packageManifestsRoot: FilePath,
        rollbackGenerationCount: UInt32,
        sessionPackage: FilePath,
        placement: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.artifactRoot = artifactRoot
        guard case .sandbox(let runtimeSandbox) = runtimeSwiftPM.context.execution,
            case .sandbox(let assemblerSandbox) = assemblerSwiftPM.context.execution,
            runtimeSandbox.environmentRecord == assemblerSandbox.environmentRecord
        else {
            throw PublishLinuxRuntimeArtifactFailure.incompatibleBuildContexts
        }

        // Every path this execution names is the path the container sees.
        // These inputs live under declared placement roots, so naming them by
        // their host locations would make one artifact's identity depend on
        // where this checkout and cache happen to sit.
        let sandboxPath = placement.executionPath
        var mounts = runtimeSandbox.mounts.filter {
            $0.target != sandboxPath(runtimeSwiftPM.context.packageRoot)
        }
        let runtimeProducts = SandboxMount(
            source: runtimeSwiftPM.productsDirectory,
            target: sandboxPath(runtimeSwiftPM.productsDirectory),
            access: .readOnly)
        guard !mounts.contains(where: { $0.target == runtimeProducts.target }) else {
            throw PublishLinuxRuntimeArtifactFailure.conflictingMount(
                runtimeProducts.target)
        }
        mounts.append(runtimeProducts)
        let assemblerProducts = SandboxMount(
            source: assemblerSwiftPM.productsDirectory,
            target: sandboxPath(assemblerSwiftPM.productsDirectory),
            access: .readOnly)
        guard !mounts.contains(where: { $0.target == assemblerProducts.target }) else {
            throw PublishLinuxRuntimeArtifactFailure.conflictingMount(
                assemblerProducts.target)
        }
        mounts.append(assemblerProducts)
        let sessionMount = SandboxMount(
            source: sessionPackage,
            target: sandboxPath(sessionPackage),
            access: .readOnly)
        guard !mounts.contains(where: { $0.target == sessionMount.target }) else {
            throw PublishLinuxRuntimeArtifactFailure.conflictingMount(sessionMount.target)
        }
        mounts.append(sessionMount)
        let artifactMount = SandboxMount(
            boundedExport: artifactRoot,
            target: sandboxPath(artifactRoot))
        guard !mounts.contains(where: { $0.target == artifactMount.target }) else {
            throw PublishLinuxRuntimeArtifactFailure.conflictingMount(
                artifactMount.target)
        }
        mounts.append(artifactMount)

        var sandboxEnvironment = runtimeSandbox.sandboxEnvironment
        sandboxEnvironment["PATH"] =
            "/opt/swift/usr/bin:/usr/local/sbin:/usr/local/bin:"
            + "/usr/sbin:/usr/bin:/sbin:/bin"
        sandboxEnvironment["LD_LIBRARY_PATH"] =
            assemblerSandbox.sandboxEnvironment["LD_LIBRARY_PATH"]

        execution = SandboxExecution(
            executionPlatform: .linuxBuild,
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: architecture,
                abi: "glibc"),
            environmentRecord: runtimeSandbox.environmentRecordPath,
            hostname: "nucleus-runtime-artifact-\(architecture.rawValue)",
            workingDirectory: sandboxPath(artifactRoot),
            hostWorkingDirectory: artifactRoot,
            mounts: mounts,
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: .build,
            sandboxEnvironment: sandboxEnvironment,
            command: assemblerSandbox.commandPrefix + [
                sandboxPath(
                    assemblerSwiftPM.executable("nucleus-linux-runtime-publisher")),
                sandboxPath(runtimeSwiftPM.productsDirectory),
                sandboxPath(artifactRoot.appending("current")),
                sandboxPath(generationsRoot),
                sandboxPath(packageManifestsRoot),
                String(rollbackGenerationCount),
                sandboxPath(sessionPackage),
                "release",
                architecture.rawValue,
                // The sysroot the payload is assembled from, in search order.
                // Named rather than inherited from the build environment: what
                // a package ships is not what the build linked against.
                targetLibraryRoots.map(\.string).joined(separator: ":"),
            ],
            environment: environment,
            output: .logged)
        pipeline = try SandboxExecutionPipeline([execution])
    }

    package func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(artifactRoot)
        try await context.sandbox.run(execution)
    }
}

package enum PublishLinuxRuntimeArtifactFailure: Error,
    CustomStringConvertible, Sendable
{
    case incompatibleBuildContexts
    case conflictingMount(String)

    package var description: String {
        switch self {
        case .incompatibleBuildContexts:
            "runtime products and the assembler must use one Sandbox builder image"
        case .conflictingMount(let target):
            "Linux runtime artifact assembly has conflicting Sandbox mount '\(target)'"
        }
    }
}
