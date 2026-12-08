import ColliderCore
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

package struct PackageLinuxControlAdaptersAction: ColliderAction {
    package static let kind: ActionKind = "linux.package-control-adapters"

    private let command: LinuxCommand
    private let payloadRoot: FilePath
    private let outputRoot: FilePath
    private let stageObservationReport: FilePath

    package var identity: LinuxCommandIdentity { LinuxCommandIdentity(command) }
    package var requirements: ActionRequirements { command.requirements }

    package init(
        architecture: PlatformArchitecture,
        runtimeArtifactRoot: FilePath,
        payloadRoot: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        outputRoot: FilePath,
        environmentRecord: FilePath,
        environment: [String: String]
    ) throws {
        self.payloadRoot = payloadRoot
        self.outputRoot = outputRoot
        let firstOutput = outputRoot.appending(
            "\(LinuxDistributionFamily.allCases[0].rawValue)/"
                + LinuxNativePackageName.controlOnly[0].rawValue)
        stageObservationReport = firstOutput.appending(
            ".control-stage-observations.json")
        let assembler = assemblerSwiftPM.executable("nucleus-linux-assembler")
        command = linuxAssemblerCommand(
            assemblerSwiftPM,
            arguments: [
                "control-adapters",
                runtimeArtifactRoot.string,
                outputRoot.string,
                architecture.rawValue,
                assembler.string,
                stageObservationReport.string,
            ],
            architecture: architecture,
            workingDirectory: firstOutput,
            environmentRecord: environmentRecord,
            environment: environment,
            inputs: [runtimeArtifactRoot, payloadRoot],
            outputs: LinuxDistributionFamily.allCases.flatMap { family in
                LinuxNativePackageName.controlOnly.map {
                    outputRoot.appending("\(family.rawValue)/\($0.rawValue)")
                }
            })
    }

    package func execute(in context: ActionContext) async throws {
        try preparePayloadViews(context: context)
        try context.files.remove(stageObservationReport)
        defer {
            removePayloadViews(files: context.files)
            try? context.files.remove(stageObservationReport)
        }
        try await context.run(command)
        let observations = try JSONDecoder().decode(
            [ActionStageObservation].self,
            from: Data(context.files.read(stageObservationReport)))
        let names = Set(observations.map(\.name))
        guard
            LinuxDistributionFamily.allCases.allSatisfy({ family in
                LinuxNativePackageName.controlOnly.allSatisfy { package in
                    names.contains(
                        LinuxNativePackageChildStage.assembly.observationName(
                            package: package,
                            family: family))
                        && names.contains(
                            LinuxNativePackageChildStage.validation.observationName(
                                package: package,
                                family: family))
                }
            })
        else {
            throw LinuxNativePackageExecutionFailure.invalidStageObservationReport
        }
        for observation in observations {
            context.observations.record(observation)
        }
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        for family in LinuxDistributionFamily.allCases {
            for package in LinuxNativePackageName.controlOnly {
                try validateLinuxNativePackageAdapterPublication(
                    adapterRoot(family: family, package: package),
                    family: family,
                    package: package,
                    files: files)
            }
        }
    }

    private func preparePayloadViews(context: ActionContext) throws {
        for package in LinuxNativePackageName.controlOnly {
            let publication = payloadRoot.appending(package.rawValue)
            try validateLinuxNativePackagePayloadPublication(
                publication,
                package: package,
                files: context.files)
            let target = try context.files.readSymbolicLink(
                publication.appending("current"))
            let payload = publication.appending(target)
            let byteCount = try linuxNativePackageLogicalByteCount(
                at: payload,
                files: context.files)
            for family in LinuxDistributionFamily.allCases {
                let output = adapterRoot(family: family, package: package)
                let view = output.appending(".payload-view")
                try context.files.createDirectory(output)
                try context.files.remove(view)
                let start = ContinuousClock().now
                try context.files.copyTree(from: payload, to: view)
                context.observations.record(
                    ActionStageObservation(
                        name: LinuxNativePackageChildStage.familyViewConstruction
                            .observationName(package: package, family: family),
                        durationNanoseconds: elapsedNanoseconds(since: start),
                        inputByteCount: byteCount,
                        outputByteCount: byteCount))
            }
        }
    }

    private func removePayloadViews(files: ActionFileSystem) {
        for family in LinuxDistributionFamily.allCases {
            for package in LinuxNativePackageName.controlOnly {
                try? files.remove(
                    adapterRoot(family: family, package: package)
                        .appending(".payload-view"))
            }
        }
    }

    private func adapterRoot(
        family: LinuxDistributionFamily,
        package: LinuxNativePackageName
    ) -> FilePath {
        outputRoot.appending("\(family.rawValue)/\(package.rawValue)")
    }
}
