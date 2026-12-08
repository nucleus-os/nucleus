import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct ProvisionBoostAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let archive: FilePath
        let candidate: FilePath
        let generation: FilePath
        let active: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: archive)
            encoder.append(path: candidate)
            encoder.append(path: generation)
            encoder.append(path: active)
            encoder.append(boostArchiveMember)
            encoder.append(UInt64(boostStrippedComponents))
        }
    }

    static let kind: ActionKind = "rn.provision-boost"

    let archive: FilePath
    let candidate: FilePath
    let generation: FilePath
    let active: FilePath
    let workingDirectory: FilePath
    let environment: [String: String]

    var identity: Identity {
        Identity(
            archive: archive,
            candidate: candidate,
            generation: generation,
            active: active)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "tar", executable: .named("tar"), role: .operational)
            ],
            effects: [
                ActionEffect(.read, scope: .input(archive)),
                ActionEffect(.readWrite, scope: .scratch(candidate)),
                ActionEffect(.readWrite, scope: .output(generation)),
                ActionEffect(.readWrite, scope: .publication(active)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        try context.files.remove(candidate)
        try context.files.createDirectory(candidate)
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .named("tar"),
                arguments: [
                    "xzf", archive.string,
                    "--strip-components=\(boostStrippedComponents)",
                    "-C", candidate.string,
                    boostArchiveMember,
                ],
                workingDirectory: workingDirectory,
                environment: environment))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Boost provisioning failed")
        }
        try context.files.replaceSymlink(
            at: candidate.appending("boost"),
            target: ".")
        try context.files.publishGeneration(
            candidate: candidate,
            generation: generation,
            active: active)
    }
}
