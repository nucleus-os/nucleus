import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxRuntimeCohortAction: ColliderAction {
    package static let kind: ActionKind = "linux.package-runtime-cohort"

    private let command: LinuxCommand
    private let outputRoot: FilePath
    private let stageObservationReport: FilePath
    private let architecture: PlatformArchitecture

    package var identity: LinuxCommandIdentity { LinuxCommandIdentity(command) }
    package var requirements: ActionRequirements { command.requirements }

    package init(
        architecture: PlatformArchitecture,
        sourceSnapshot: FilePath,
        runtimeArtifactRoot: FilePath,
        adapterRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        outputRoot: FilePath,
        producingTask: TaskID,
        producerRunner: RunnerPlatform,
        environmentRecord: FilePath,
        environment: [String: String]
    ) throws {
        self.outputRoot = outputRoot
        stageObservationReport = outputRoot.appending(
            ".package-stage-observations.json")
        self.architecture = architecture
        let assembler = assemblerSwiftPM.executable("nucleus-linux-assembler")
        command = linuxAssemblerCommand(
            assemblerSwiftPM,
            arguments: [
                "packages",
                sourceSnapshot.string,
                runtimeArtifactRoot.string,
                adapterRoot.string,
                outputRoot.string,
                architecture.rawValue,
                assembler.string,
                producerRunner.operatingSystem.rawValue,
                producerRunner.architecture.rawValue,
                environmentRecord.string,
                producingTask.rawValue,
                stageObservationReport.string,
            ],
            architecture: architecture,
            workingDirectory: outputRoot,
            environmentRecord: environmentRecord,
            environment: environment,
            inputs: [sourceSnapshot.removingLastComponent(), runtimeArtifactRoot, adapterRoot],
            outputs: [outputRoot])
    }

    package func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(outputRoot)
        try context.files.remove(stageObservationReport)
        try await context.run(command)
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

/// The Linux assembler, or another tool the assembler package builds, run
/// natively for one packaging step.
package func linuxAssemblerCommand(
    _ assemblerSwiftPM: SwiftPMInvocation,
    product: String = "nucleus-linux-assembler",
    arguments: [String],
    architecture: PlatformArchitecture,
    workingDirectory: FilePath,
    environmentRecord: FilePath,
    environment: [String: String],
    inputs: [FilePath],
    outputs: [FilePath],
    additions: [String: String] = [:]
) -> LinuxCommand {
    var commandEnvironment = environment
    commandEnvironment["PATH"] =
        "/opt/swift/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    commandEnvironment["LD_LIBRARY_PATH"] = [
        assemblerSwiftPM.context.execution.environment["LD_LIBRARY_PATH"],
        "/opt/swift/usr/lib/swift/linux",
    ].compactMap { $0 }.joined(separator: ":")
    return assemblerSwiftPM.executableCommand(
        assemblerSwiftPM.executable(product),
        arguments: arguments,
        workingDirectory: workingDirectory,
        environment: commandEnvironment.merging(additions) { $1 },
        artifactTarget: ArtifactTarget(
            operatingSystem: .linux,
            architecture: architecture,
            abi: "glibc"),
        environmentRecord: environmentRecord,
        inputs: inputs,
        outputs: outputs)
}

package enum LinuxNativePackageExecutionFailure: Error,
    CustomStringConvertible, Sendable
{
    case invalidStageObservationReport

    package var description: String {
        switch self {
        case .invalidStageObservationReport:
            "Linux native package assembly produced an incomplete stage observation report"
        }
    }
}
