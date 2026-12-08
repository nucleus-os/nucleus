import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxControlPayloadsAction: ColliderAction {
    package static let kind: ActionKind = "linux.package-control-payloads"

    private let command: LinuxCommand
    private let payloadRoot: FilePath
    private let stageObservationReport: FilePath

    package var identity: LinuxCommandIdentity { LinuxCommandIdentity(command) }
    package var requirements: ActionRequirements { command.requirements }

    package init(
        architecture: PlatformArchitecture,
        runtimeArtifactRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        payloadRoot: FilePath,
        environmentRecord: FilePath,
        environment: [String: String]
    ) throws {
        self.payloadRoot = payloadRoot
        let firstOutput = payloadRoot.appending(
            LinuxNativePackageName.controlOnly[0].rawValue)
        stageObservationReport = firstOutput.appending(
            ".control-stage-observations.json")
        command = linuxAssemblerCommand(
            assemblerSwiftPM,
            arguments: [
                "control-payloads",
                runtimeArtifactRoot.string,
                payloadRoot.string,
                architecture.rawValue,
                stageObservationReport.string,
            ],
            architecture: architecture,
            workingDirectory: firstOutput,
            environmentRecord: environmentRecord,
            environment: environment,
            inputs: [runtimeArtifactRoot],
            outputs: LinuxNativePackageName.controlOnly.map { payloadRoot.appending($0.rawValue) })
    }

    package func execute(in context: ActionContext) async throws {
        for package in LinuxNativePackageName.controlOnly {
            try context.files.createDirectory(payloadRoot.appending(package.rawValue))
        }
        try context.files.remove(stageObservationReport)
        defer { try? context.files.remove(stageObservationReport) }
        try await context.run(command)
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
