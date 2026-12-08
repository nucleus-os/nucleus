import ColliderCore
import SystemPackage

package struct PublishLinuxRuntimeArtifactAction: ColliderAction {
    package static let kind: ActionKind = "linux.publish-runtime-artifact"

    private let command: LinuxCommand
    private let artifactRoot: FilePath

    package var identity: LinuxCommandIdentity { LinuxCommandIdentity(command) }
    package var requirements: ActionRequirements { command.requirements }

    package init(
        runtimeSwiftPM: SwiftPMInvocation,
        assemblerSwiftPM: SwiftPMInvocation,
        architecture: PlatformArchitecture,
        targetLibraryRoots: [FilePath],
        artifactRoot: FilePath,
        generationsRoot: FilePath,
        packageManifestsRoot: FilePath,
        rollbackGenerationCount: UInt32,
        sessionPackage: FilePath,
        environmentRecord: FilePath,
        environment: [String: String]
    ) throws {
        self.artifactRoot = artifactRoot
        var commandEnvironment = runtimeSwiftPM.context.execution.environment
            .merging(environment) { $1 }
        commandEnvironment["PATH"] =
            "/opt/swift/usr/bin:/usr/local/sbin:/usr/local/bin:"
            + "/usr/sbin:/usr/bin:/sbin:/bin"
        command = assemblerSwiftPM.executableCommand(
            assemblerSwiftPM.executable("nucleus-linux-runtime-publisher"),
            arguments: [
                runtimeSwiftPM.productsDirectory.string,
                artifactRoot.appending("current").string,
                generationsRoot.string,
                packageManifestsRoot.string,
                String(rollbackGenerationCount),
                sessionPackage.string,
                "release",
                architecture.rawValue,
                // The sysroot the payload is assembled from, in search order.
                // Named rather than inherited from the build environment: what
                // a package ships is not what the build linked against.
                targetLibraryRoots.map(\.string).joined(separator: ":"),
            ],
            workingDirectory: artifactRoot,
            environment: commandEnvironment,
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: architecture,
                abi: "glibc"),
            environmentRecord: environmentRecord,
            inputs: [runtimeSwiftPM.productsDirectory, sessionPackage],
            outputs: [artifactRoot])
    }

    package func execute(in context: ActionContext) async throws {
        try await context.run(command)
    }
}
