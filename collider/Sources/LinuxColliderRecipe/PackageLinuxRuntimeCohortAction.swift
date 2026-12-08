import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxRuntimeCohortAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let execution: SandboxExecution

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: SandboxExecutionActionIdentity(execution))
        }
    }

    package static let kind: ActionKind = "linux.package-runtime-cohort"

    private let execution: SandboxExecution
    private let pipeline: SandboxExecutionPipeline
    private let outputRoot: FilePath
    private let stageObservationReport: FilePath
    private let architecture: PlatformArchitecture

    package var identity: Identity { Identity(execution: execution) }
    package var requirements: ActionRequirements { pipeline.requirements }

    package init(
        architecture: PlatformArchitecture,
        sourceSnapshot: FilePath,
        runtimeArtifactRoot: FilePath,
        adapterRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        outputRoot: FilePath,
        producingTask: TaskID,
        producerRunner: RunnerPlatform,
        placement: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.outputRoot = outputRoot
        stageObservationReport = outputRoot.appending(
            ".package-stage-observations.json")
        self.architecture = architecture
        guard case .sandbox(let assemblerSandbox) = assemblerSwiftPM.context.execution else {
            throw LinuxNativePackageExecutionFailure.requiresSandbox
        }
        // Every path this execution names is the path the container sees.
        let sandboxPath = placement.executionPath
        let repositoryRoot = assemblerSwiftPM.context.packageRoot
            .removingLastComponent()
        var mounts = assemblerSandbox.mounts.filter {
            $0.target != sandboxPath(repositoryRoot)
        }
        let sourceSnapshotRoot = sourceSnapshot.removingLastComponent()
        try appendMount(
            SandboxMount(
                source: sourceSnapshotRoot,
                target: sandboxPath(sourceSnapshotRoot),
                access: .readOnly),
            to: &mounts)
        try appendMount(
            SandboxMount(
                source: assemblerSwiftPM.productsDirectory,
                target: sandboxPath(assemblerSwiftPM.productsDirectory),
                access: .readOnly),
            to: &mounts)
        try appendMount(
            SandboxMount(
                source: runtimeArtifactRoot,
                target: sandboxPath(runtimeArtifactRoot),
                access: .readOnly),
            to: &mounts)
        try appendMount(
            SandboxMount(
                source: adapterRoot,
                target: sandboxPath(adapterRoot),
                access: .readOnly),
            to: &mounts)
        try appendMount(
            SandboxMount(
                source: sandboxIdentityMountRoot(assemblerSandbox.environmentRecordPath),
                target: sandboxPath(
                    sandboxIdentityMountRoot(assemblerSandbox.environmentRecordPath)),
                access: .readOnly),
            to: &mounts)
        try appendMount(
            SandboxMount(boundedExport: outputRoot, target: sandboxPath(outputRoot)),
            to: &mounts)
        var sandboxEnvironment = assemblerSandbox.sandboxEnvironment
        sandboxEnvironment["PATH"] =
            "/opt/swift/usr/bin:/usr/local/sbin:/usr/local/bin:"
            + "/usr/sbin:/usr/bin:/sbin:/bin"
        sandboxEnvironment["LD_LIBRARY_PATH"] = [
            assemblerSandbox.sandboxEnvironment["LD_LIBRARY_PATH"],
            "/opt/swift/usr/lib/swift/linux",
        ].compactMap { $0 }.joined(separator: ":")
        let assembler = assemblerSwiftPM.executable(
            "nucleus-linux-assembler")
        execution = SandboxExecution(
            executionPlatform: .linuxBuild,
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: architecture,
                abi: "glibc"),
            environmentRecord: assemblerSandbox.environmentRecordPath,
            hostname: "nucleus-package-\(architecture.rawValue)",
            workingDirectory: sandboxPath(outputRoot),
            hostWorkingDirectory: outputRoot,
            mounts: mounts,
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: .build,
            sandboxEnvironment: sandboxEnvironment,
            command: assemblerSandbox.commandPrefix + [
                sandboxPath(assembler),
                "packages",
                sandboxPath(sourceSnapshot),
                sandboxPath(runtimeArtifactRoot),
                sandboxPath(adapterRoot),
                sandboxPath(outputRoot),
                architecture.rawValue,
                sandboxPath(assembler),
                producerRunner.operatingSystem.rawValue,
                producerRunner.architecture.rawValue,
                sandboxPath(assemblerSandbox.environmentRecordPath),
                producingTask.rawValue,
                sandboxPath(stageObservationReport),
            ],
            environment: environment,
            output: .logged)
        pipeline = try SandboxExecutionPipeline([execution])
    }

    package func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(outputRoot)
        try context.files.remove(stageObservationReport)
        try await context.sandbox.run(execution)
        let observations = try JSONDecoder().decode(
            [ActionStageObservation].self,
            from: Data(context.files.read(stageObservationReport)))
        let names = observations.map(\.name)
        guard
            names.contains(
                LinuxNativePackageStage.productEnvelopeConstruction
                    .observationName),
            names.contains(
                LinuxNativePackageStage.generationPublication.observationName)
        else {
            throw LinuxNativePackageExecutionFailure.invalidStageObservationReport
        }
        try context.files.remove(stageObservationReport)
        for observation in observations {
            context.observations.record(observation)
        }
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        try validateLinuxNativePackagePublication(
            architecture: architecture,
            outputRoot: outputRoot,
            files: files)
    }
}

package func sandboxIdentityMountRoot(_ environmentRecord: FilePath) -> FilePath {
    environmentRecord.removingLastComponent()
}

package func appendMount(
    _ mount: SandboxMount,
    to mounts: inout [SandboxMount]
) throws {
    if let existing = mounts.first(where: { $0.target == mount.target }) {
        guard existing == mount else {
            throw LinuxNativePackageExecutionFailure.conflictingMount(mount.target)
        }
        return
    }
    mounts.append(mount)
}

package enum LinuxNativePackageExecutionFailure: Error,
    CustomStringConvertible, Sendable
{
    case requiresSandbox
    case conflictingMount(String)
    case invalidStageObservationReport

    package var description: String {
        switch self {
        case .requiresSandbox:
            "Linux native package assembly requires the Linux Sandbox builder"
        case .conflictingMount(let target):
            "Linux native package assembly has conflicting Sandbox mount '\(target)'"
        case .invalidStageObservationReport:
            "Linux native package assembly produced an incomplete stage observation report"
        }
    }
}
