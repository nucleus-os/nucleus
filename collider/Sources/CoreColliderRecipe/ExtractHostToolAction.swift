import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// Unpacks a pinned tool archive for host execution.
struct ExtractHostToolAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let archive: FilePath
        let executable: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: archive)
            encoder.append(path: executable)
        }
    }

    static let kind: ActionKind = "core.extract-host-tool"

    let archive: FilePath
    let executable: FilePath

    var identity: Identity { Identity(archive: archive, executable: executable) }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "unzip", executable: .operationalNamed("unzip"), role: .operational)
            ],
            effects: [
                ActionEffect(.read, scope: .input(archive)),
                ActionEffect(.readWrite, scope: .output(executable.removingLastComponent())),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        let directory = executable.removingLastComponent()
        if try context.files.metadataWithoutFollowingSymlinks(for: directory) != nil {
            try context.files.remove(directory)
        }
        try context.files.createDirectory(directory)
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .operationalNamed("unzip"),
                arguments: [
                    "-q", "-j", archive.string, executable.lastComponent!.string,
                    "-d", directory.string,
                ],
                workingDirectory: directory,
                environment: [:],
                output: .combined(limit: 65_536)))
        guard result.succeeded else {
            throw result.executionFailure(
                reason: "\(executable.lastComponent!.string) extraction failed")
        }
        try context.files.setPermissions(0o755, for: executable)
    }
}
