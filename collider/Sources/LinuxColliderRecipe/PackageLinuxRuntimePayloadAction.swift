import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxRuntimePayloadAction: ColliderAction {
    package static let kind: ActionKind = "linux.package-runtime-payload"

    private let command: LinuxCommand
    private let outputRoot: FilePath
    private let stageObservationReport: FilePath
    private let package: LinuxNativePackageName

    package var identity: LinuxCommandIdentity { LinuxCommandIdentity(command) }
    package var requirements: ActionRequirements { command.requirements }

    package init(
        architecture: PlatformArchitecture,
        package: LinuxNativePackageName,
        runtimeArtifactRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        outputRoot: FilePath,
        environmentRecord: FilePath,
        environment: [String: String]
    ) throws {
        self.outputRoot = outputRoot
        self.package = package
        stageObservationReport = outputRoot.appending(".stage-observations.json")
        command = linuxAssemblerCommand(
            assemblerSwiftPM,
            arguments: [
                "payload",
                runtimeArtifactRoot.string,
                outputRoot.string,
                architecture.rawValue,
                package.rawValue,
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
        try context.files.createDirectory(outputRoot)
        try context.files.remove(stageObservationReport)
        try await context.run(command)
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
