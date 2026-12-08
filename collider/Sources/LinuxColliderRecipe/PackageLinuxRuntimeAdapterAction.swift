import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxRuntimeAdapterAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let command: LinuxCommand
        let payloadPublicationRoot: FilePath

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: LinuxCommandIdentity(command))
            encoder.append(path: payloadPublicationRoot)
        }
    }

    package static let kind: ActionKind = "linux.package-runtime-adapter"

    private let command: LinuxCommand
    private let payloadPublicationRoot: FilePath
    private let outputRoot: FilePath
    private let payloadView: FilePath
    private let stageObservationReport: FilePath
    private let family: LinuxDistributionFamily
    private let package: LinuxNativePackageName

    package var identity: Identity {
        Identity(
            command: command,
            payloadPublicationRoot: payloadPublicationRoot)
    }

    package var requirements: ActionRequirements {
        var effects = command.requirements.effects
        effects.append(
            ActionEffect(.read, scope: .input(payloadPublicationRoot)))
        return ActionRequirements(
            effects: effects,
            lane: command.requirements.lane,
            executionPlatform: command.requirements.executionPlatform,
            artifactTarget: command.requirements.artifactTarget)
    }

    package init(
        architecture: PlatformArchitecture,
        family: LinuxDistributionFamily,
        package: LinuxNativePackageName,
        runtimeArtifactRoot: FilePath,
        payloadPublicationRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        outputRoot: FilePath,
        environmentRecord: FilePath,
        environment: [String: String]
    ) throws {
        self.payloadPublicationRoot = payloadPublicationRoot
        self.outputRoot = outputRoot
        self.family = family
        self.package = package
        payloadView = outputRoot.appending(".payload-view")
        stageObservationReport = outputRoot.appending(".stage-observations.json")
        let assembler = assemblerSwiftPM.executable("nucleus-linux-assembler")
        command = linuxAssemblerCommand(
            assemblerSwiftPM,
            arguments: [
                "adapter",
                runtimeArtifactRoot.string,
                payloadView.string,
                outputRoot.string,
                architecture.rawValue,
                family.rawValue,
                package.rawValue,
                assembler.string,
                stageObservationReport.string,
            ],
            architecture: architecture,
            workingDirectory: outputRoot,
            environmentRecord: environmentRecord,
            environment: environment,
            inputs: [runtimeArtifactRoot],
            outputs: [outputRoot])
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
        try await context.run(command)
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
