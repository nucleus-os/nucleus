import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxControlPayloadsAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let execution: SandboxExecution

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: SandboxExecutionActionIdentity(execution))
        }
    }

    package static let kind: ActionKind = "linux.package-control-payloads"

    private let execution: SandboxExecution
    private let pipeline: SandboxExecutionPipeline
    private let payloadRoot: FilePath
    private let stageObservationReport: FilePath

    package var identity: Identity { Identity(execution: execution) }
    package var requirements: ActionRequirements { pipeline.requirements }

    package init(
        architecture: PlatformArchitecture,
        runtimeArtifactRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        payloadRoot: FilePath,
        placement: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.payloadRoot = payloadRoot
        let firstOutput = payloadRoot.appending(
            LinuxNativePackageName.controlOnly[0].rawValue)
        stageObservationReport = firstOutput.appending(
            ".control-stage-observations.json")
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
        ] {
            try appendMount(mount, to: &mounts)
        }
        for package in LinuxNativePackageName.controlOnly {
            let output = payloadRoot.appending(package.rawValue)
            try appendMount(
                SandboxMount(boundedExport: output, target: sandboxPath(output)),
                to: &mounts)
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
            hostname: "nucleus-control-payloads-\(architecture.rawValue)",
            workingDirectory: sandboxPath(firstOutput),
            hostWorkingDirectory: firstOutput,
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
                "control-payloads",
                sandboxPath(runtimeArtifactRoot),
                sandboxPath(payloadRoot),
                architecture.rawValue,
                sandboxPath(stageObservationReport),
            ],
            environment: environment,
            output: .logged)
        pipeline = try SandboxExecutionPipeline([execution])
    }

    package func execute(in context: ActionContext) async throws {
        for package in LinuxNativePackageName.controlOnly {
            try context.files.createDirectory(payloadRoot.appending(package.rawValue))
        }
        try context.files.remove(stageObservationReport)
        defer { try? context.files.remove(stageObservationReport) }
        try await context.sandbox.run(execution)
        let observations = try JSONDecoder().decode(
            [ActionStageObservation].self,
            from: Data(context.files.read(stageObservationReport)))
        let names = Set(observations.map(\.name))
        guard
            LinuxNativePackageName.controlOnly.allSatisfy({ package in
                names.contains(
                    LinuxNativePackageChildStage.payloadMaterialization
                        .observationName(package: package))
            })
        else {
            throw LinuxNativePackageExecutionFailure.invalidStageObservationReport
        }
        for observation in observations {
            context.observations.record(observation)
        }
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        for package in LinuxNativePackageName.controlOnly {
            try validateLinuxNativePackagePayloadPublication(
                payloadRoot.appending(package.rawValue),
                package: package,
                files: files)
        }
    }
}
