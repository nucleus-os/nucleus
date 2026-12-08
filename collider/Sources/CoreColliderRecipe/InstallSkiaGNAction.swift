import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct InstallSkiaGNAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let command: LinuxCommand
        let executable: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: LinuxCommandIdentity(command))
            encoder.append(path: executable)
        }
    }

    static let kind: ActionKind = "core.install-skia-gn"

    let command: LinuxCommand
    let executable: FilePath

    init(
        archive: FilePath,
        executable: FilePath,
        builder: LinuxHostBaseConfiguration
    ) {
        self.executable = executable
        let output = executable.removingLastComponent()
        command = LinuxCommand(
            artifactTarget: .linuxBuild,
            environmentRecord: builder.environmentRecordPath,
            executable: .named("bash"),
            arguments: [
                "-euc",
                #"unzip -o "$1" gn -d "$2" && chmod 0755 "$2/gn""#,
                "extract-gn", archive.string, output.string,
            ],
            workingDirectory: output,
            environment: builder.environment,
            inputs: [archive],
            outputs: [output])
    }

    var identity: Identity {
        Identity(command: command, executable: executable)
    }

    var requirements: ActionRequirements { command.requirements }

    func execute(in context: ActionContext) async throws {
        try await context.run(command, reason: "Skia GN extraction failed")
    }
}
