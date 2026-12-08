import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxRuntimeAdapterAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let execution: SandboxExecution
        let payloadPublicationRoot: FilePath

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: SandboxExecutionActionIdentity(execution))
            encoder.append(path: payloadPublicationRoot)
        }
    }

    package static let kind: ActionKind = "linux.package-runtime-adapter"

    private let execution: SandboxExecution
    private let pipeline: SandboxExecutionPipeline
    private let payloadPublicationRoot: FilePath
    private let outputRoot: FilePath
    private let payloadView: FilePath
    private let stageObservationReport: FilePath
    private let family: LinuxDistributionFamily
    private let package: LinuxNativePackageName

    package var identity: Identity {
        Identity(
            execution: execution,
            payloadPublicationRoot: payloadPublicationRoot)
    }

    package var requirements: ActionRequirements {
        var effects = pipeline.requirements.effects
        effects.append(
            ActionEffect(.read, scope: .input(payloadPublicationRoot)))
        return ActionRequirements(
            effects: effects,
            lane: pipeline.requirements.lane,
            executionPlatform: pipeline.requirements.executionPlatform,
            artifactTarget: pipeline.requirements.artifactTarget)
    }

    package init(
        architecture: PlatformArchitecture,
        family: LinuxDistributionFamily,
        package: LinuxNativePackageName,
        runtimeArtifactRoot: FilePath,
        payloadPublicationRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        outputRoot: FilePath,
        placement: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.payloadPublicationRoot = payloadPublicationRoot
        self.outputRoot = outputRoot
        self.family = family
        self.package = package
        payloadView = outputRoot.appending(".payload-view")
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
            hostname:
                "na-\(architecture.rawValue)-\(family.rawValue.prefix(1))-"
                + package.rawValue,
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
                "adapter",
                sandboxPath(runtimeArtifactRoot),
                sandboxPath(payloadView),
                sandboxPath(outputRoot),
                architecture.rawValue,
                family.rawValue,
                package.rawValue,
                sandboxPath(assembler),
                sandboxPath(stageObservationReport),
            ],
            environment: environment,
            output: .logged)
        pipeline = try SandboxExecutionPipeline([execution])
    }

    package func execute(in context: ActionContext) async throws {
        try validateLinuxNativePackagePayloadPublication(
            payloadPublicationRoot,
            package: package,
            files: context.files)
        let target = try context.files.readSymbolicLink(
            payloadPublicationRoot.appending("current"))
        let payload = payloadPublicationRoot.appending(target)
        let payloadByteCount = try linuxNativePackageLogicalByteCount(
            at: payload,
            files: context.files)
        try context.files.createDirectory(outputRoot)
        try context.files.remove(payloadView)
        try context.files.remove(stageObservationReport)
        let viewStart = ContinuousClock().now
        try context.files.copyTree(from: payload, to: payloadView)
        context.observations.record(
            ActionStageObservation(
                name: LinuxNativePackageChildStage.familyViewConstruction
                    .observationName(package: package, family: family),
                durationNanoseconds: elapsedNanoseconds(since: viewStart),
                inputByteCount: payloadByteCount,
                outputByteCount: payloadByteCount))
        defer {
            try? context.files.remove(payloadView)
            try? context.files.remove(stageObservationReport)
        }
        try await context.sandbox.run(execution)
        let observations = try JSONDecoder().decode(
            [ActionStageObservation].self,
            from: Data(context.files.read(stageObservationReport)))
        let expectedTopLevel = [
            family.assemblyStage.observationName,
            family.validationStage.observationName,
        ]
        guard observations.prefix(2).map(\.name) == expectedTopLevel else {
            throw LinuxNativePackageExecutionFailure.invalidStageObservationReport
        }
        for observation in observations {
            context.observations.record(observation)
        }
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        try validateLinuxNativePackageAdapterPublication(
            outputRoot,
            family: family,
            package: package,
            files: files)
    }
}
