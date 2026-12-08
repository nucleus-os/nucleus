import ColliderCore
import ColliderRuntime
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage

#if os(Linux)
@main
struct NucleusLinuxAssembler {
    static func main() async {
        do {
            try await run()
        } catch {
            failLinuxAssembler(error)
        }
    }

    private static func run() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let operation = arguments.first else {
            throw LinuxAssemblerFailure.invalidArguments
        }
        switch operation {
        case "adapter":
            try await assembleAdapter(Array(arguments.dropFirst()))
        case "control-adapters":
            try await assembleControlAdapters(Array(arguments.dropFirst()))
        case "control-payloads":
            try await materializeControlPayloads(Array(arguments.dropFirst()))
        case "payload":
            try await materializePayload(Array(arguments.dropFirst()))
        case "packages":
            try await assemblePackages(Array(arguments.dropFirst()))
        default:
            throw LinuxAssemblerFailure.invalidArguments
        }
    }

    private static func assembleControlAdapters(_ arguments: [String]) async throws {
        guard arguments.count == 5,
            let architecture = PlatformArchitecture(rawValue: arguments[2])
        else {
            throw LinuxAssemblerFailure.invalidArguments
        }
        var stages: [ActionStageObservation] = []
        for family in LinuxDistributionFamily.allCases {
            for package in LinuxNativePackageName.controlOnly {
                let root = FilePath(arguments[1]).appending(
                    "\(family.rawValue)/\(package.rawValue)")
                let observations = try await execute(
                    AssembleLinuxNativePackageAdapterAction(
                        publication: LinuxNativePackageAdapterPublication(
                            architecture: architecture,
                            family: family,
                            package: package,
                            runtimeArtifactRoot: FilePath(arguments[0]),
                            payloadRoot: root.appending(".payload-view"),
                            outputRoot: root,
                            assemblerExecutable: FilePath(arguments[3]))))
                stages += observations.actionStages
            }
        }
        try Data(JSONEncoder().encode(stages)).write(
            to: URL(fileURLWithPath: arguments[4]),
            options: .atomic)
    }

    private static func assembleAdapter(_ arguments: [String]) async throws {
        guard arguments.count == 8,
            let architecture = PlatformArchitecture(rawValue: arguments[3]),
            let family = LinuxDistributionFamily(rawValue: arguments[4]),
            let package = LinuxNativePackageName(rawValue: arguments[5])
        else {
            throw LinuxAssemblerFailure.invalidArguments
        }
        let observations = try await execute(
            AssembleLinuxNativePackageAdapterAction(
                publication: LinuxNativePackageAdapterPublication(
                    architecture: architecture,
                    family: family,
                    package: package,
                    runtimeArtifactRoot: FilePath(arguments[0]),
                    payloadRoot: FilePath(arguments[1]),
                    outputRoot: FilePath(arguments[2]),
                    assemblerExecutable: FilePath(arguments[6]))))
        try Data(JSONEncoder().encode(observations.actionStages)).write(
            to: URL(fileURLWithPath: arguments[7]),
            options: .atomic)
    }

    private static func materializePayload(_ arguments: [String]) async throws {
        guard arguments.count == 5,
            let architecture = PlatformArchitecture(rawValue: arguments[2]),
            let package = LinuxNativePackageName(rawValue: arguments[3])
        else {
            throw LinuxAssemblerFailure.invalidArguments
        }
        let observations = try await execute(
            MaterializeLinuxNativePackagePayloadAction(
                publication: LinuxNativePackagePayloadPublication(
                    architecture: architecture,
                    runtimeArtifactRoot: FilePath(arguments[0]),
                    outputRoot: FilePath(arguments[1]),
                    package: package)))
        try Data(JSONEncoder().encode(observations.actionStages)).write(
            to: URL(fileURLWithPath: arguments[4]),
            options: .atomic)
    }

    private static func materializeControlPayloads(_ arguments: [String]) async throws {
        guard arguments.count == 4,
            let architecture = PlatformArchitecture(rawValue: arguments[2])
        else {
            throw LinuxAssemblerFailure.invalidArguments
        }
        var stages: [ActionStageObservation] = []
        for package in LinuxNativePackageName.controlOnly {
            let observations = try await execute(
                MaterializeLinuxNativePackagePayloadAction(
                    publication: LinuxNativePackagePayloadPublication(
                        architecture: architecture,
                        runtimeArtifactRoot: FilePath(arguments[0]),
                        outputRoot: FilePath(arguments[1]).appending(
                            package.rawValue),
                        package: package)))
            stages += observations.actionStages
        }
        try Data(JSONEncoder().encode(stages)).write(
            to: URL(fileURLWithPath: arguments[3]),
            options: .atomic)
    }

    private static func assemblePackages(_ arguments: [String]) async throws {
        guard arguments.count == 11,
            let architecture = PlatformArchitecture(rawValue: arguments[4]),
            let runnerOperatingSystem = PlatformOperatingSystem(rawValue: arguments[6]),
            let runnerArchitecture = PlatformArchitecture(rawValue: arguments[7])
        else {
            throw LinuxAssemblerFailure.invalidArguments
        }
        let observations = try await execute(
            AssembleLinuxNativePackagesAction(
                publication: LinuxNativePackagePublication(
                    architecture: architecture,
                    sourceSnapshot: FilePath(arguments[0]),
                    runtimeArtifactRoot: FilePath(arguments[1]),
                    adapterRoot: FilePath(arguments[2]),
                    outputRoot: FilePath(arguments[3]),
                    assemblerExecutable: FilePath(arguments[5]),
                    hostEnvironmentID: FilePath(arguments[8]),
                    producingTask: TaskID(rawValue: arguments[9]),
                    producerRunner: RunnerPlatform(
                        operatingSystem: runnerOperatingSystem,
                        architecture: runnerArchitecture),
                    environment: ProcessInfo.processInfo.environment)))
        try Data(JSONEncoder().encode(observations.actionStages)).write(
            to: URL(fileURLWithPath: arguments[10]),
            options: .atomic)
    }

    private static func execute<Action: ColliderAction>(
        _ action: Action
    ) async throws -> TaskExecutionObservations {
        // This tool runs inside the build's container or sandbox, which isolates
        // the native Linux actions it executes.
        let runtime = ColliderRuntime(nativeLinux: .enclosingBuild)
        do {
            let observations = try await runtime.execute(action)
            await runtime.shutdown()
            return observations
        } catch {
            await runtime.shutdown()
            throw error
        }
    }
}
#else
@main
struct NucleusLinuxAssembler {
    static func main() {
        failLinuxAssembler(LinuxAssemblerFailure.linuxRequired)
    }
}
#endif

private func failLinuxAssembler(_ error: any Error) -> Never {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(EXIT_FAILURE)
}

private enum LinuxAssemblerFailure: Error, CustomStringConvertible {
    case invalidArguments
    case linuxRequired

    var description: String {
        switch self {
        case .invalidArguments:
            "usage: nucleus-linux-assembler packages <arguments...>"
        case .linuxRequired:
            "nucleus-linux-assembler requires Linux"
        }
    }
}
