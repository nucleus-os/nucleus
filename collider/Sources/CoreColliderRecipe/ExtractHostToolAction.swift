import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// Unpacks a pinned tool archive for host execution: a zip holding the
/// executable at its root, or a gzipped tarball holding it at `member`.
struct ExtractHostToolAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let archive: FilePath
        let member: String?
        let executable: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: archive)
            encoder.append(member ?? "")
            encoder.append(path: executable)
        }
    }

    static let kind: ActionKind = "core.extract-host-tool"

    let archive: FilePath
    /// The executable's path inside a tarball; nil for a zip.
    let member: String?
    let executable: FilePath

    init(archive: FilePath, member: String? = nil, executable: FilePath) {
        self.archive = archive
        self.member = member
        self.executable = executable
    }

    var identity: Identity {
        Identity(archive: archive, member: member, executable: executable)
    }

    private var extractor: String { member == nil ? "unzip" : "tar" }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    extractor, executable: .operationalNamed(extractor), role: .operational)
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
        let arguments =
            if let member {
                [
                    "-xzf", archive.string, "-C", directory.string,
                    "--strip-components", String(member.split(separator: "/").count - 1),
                    member,
                ]
            } else {
                [
                    "-q", "-j", archive.string, executable.lastComponent!.string,
                    "-d", directory.string,
                ]
            }
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .operationalNamed(extractor),
                arguments: arguments,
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
