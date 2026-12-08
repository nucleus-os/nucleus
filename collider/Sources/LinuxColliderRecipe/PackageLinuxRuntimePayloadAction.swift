import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxRuntimePayloadAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let execution: SandboxExecution

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: SandboxExecutionActionIdentity(execution))
        }
    }

    package static let kind: ActionKind = "linux.package-runtime-payload"

    private let execution: SandboxExecution
    private let pipeline: SandboxExecutionPipeline
    private let outputRoot: FilePath
    private let stageObservationReport: FilePath
    private let package: LinuxNativePackageName

    package var identity: Identity { Identity(execution: execution) }
    package var requirements: ActionRequirements { pipeline.requirements }

    package init(
        architecture: PlatformArchitecture,
        package: LinuxNativePackageName,
        runtimeArtifactRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        outputRoot: FilePath,
        placement: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.outputRoot = outputRoot
        self.package = package
        stageObservationReport = outputRoot.appending(".stage-observations.json")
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
        for mount in [
            SandboxMount(
                source: assemblerSwiftPM.productsDirectory,
                target: sandboxPath(assemblerSwiftPM.productsDirectory),
                access: .readOnly),
            SandboxMount(
                source: runtimeArtifactRoot,
                target: sandboxPath(runtimeArtifactRoot),
                access: .readOnly),
            SandboxMount(boundedExport: outputRoot, target: sandboxPath(outputRoot)),
        ] {
            try appendMount(mount, to: &mounts)
        }
        var sandboxEnvironment = assemblerSandbox.sandboxEnvironment
        sandboxEnvironment["PATH"] =
            "/opt/swift/usr/bin:/usr/local/sbin:/usr/local/bin:"
            + "/usr/sbin:/usr/bin:/sbin:/bin"
        sandboxEnvironment["LD_LIBRARY_PATH"] = [
            assemblerSandbox.sandboxEnvironment["LD_LIBRARY_PATH"],
            "/opt/swift/usr/lib/swift/linux",
        ].compactMap { $0 }.joined(separator: ":")
        let assembler = assemblerSwiftPM.executable("nucleus-linux-assembler")
        execution = SandboxExecution(
            executionPlatform: .linuxBuild,
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: architecture,
                abi: "glibc"),
            environmentRecord: assemblerSandbox.environmentRecordPath,
            hostname: "nucleus-payload-\(architecture.rawValue)-\(package.rawValue)",
            workingDirectory: sandboxPath(outputRoot),
            hostWorkingDirectory: outputRoot,
            mounts: mounts,
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: SandboxResourceLimits(
                cpuCount: 2,
                memoryBytes: 8 * 1_024 * 1_024 * 1_024,
                processCount: 2_048),
            sandboxEnvironment: sandboxEnvironment,
            command: assemblerSandbox.commandPrefix + [
                sandboxPath(assembler),
                "payload",
                sandboxPath(runtimeArtifactRoot),
                sandboxPath(outputRoot),
                architecture.rawValue,
                package.rawValue,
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
        guard
            observations.map(\.name) == [
                LinuxNativePackageStage.payloadMaterialization.observationName,
                LinuxNativePackageChildStage.payloadMaterialization.observationName(
                    package: package),
            ]
        else {
            throw LinuxNativePackageExecutionFailure.invalidStageObservationReport
        }
        try context.files.remove(stageObservationReport)
        for observation in observations {
            context.observations.record(observation)
        }
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        try validateLinuxNativePackagePayloadPublication(
            outputRoot,
            package: package,
            files: files)
    }
}
