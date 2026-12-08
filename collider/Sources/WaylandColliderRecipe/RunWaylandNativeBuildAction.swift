import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct RunWaylandNativeBuildAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let sdk: FilePath
        let pipeline: LinuxCommandPipeline.Identity

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: sdk)
            encoder.append(nested: pipeline)
        }
    }

    static let kind: ActionKind = "wayland.build-native-sdk"

    let sdk: FilePath
    let pipeline: LinuxCommandPipeline

    init(sdk: FilePath, commands: [LinuxCommand]) throws {
        self.sdk = sdk
        pipeline = try LinuxCommandPipeline(commands)
    }

    var identity: Identity {
        Identity(sdk: sdk, pipeline: pipeline.identity)
    }

    var requirements: ActionRequirements {
        var effects = pipeline.requirements.effects
        for effect in [
            ActionEffect(.readWrite, scope: .output(sdk))
        ] where !effects.contains(effect) {
            effects.append(effect)
        }
        return ActionRequirements(
            effects: effects,
            persistentWorkspaceEffects: pipeline.requirements.persistentWorkspaceEffects,
            lane: pipeline.requirements.lane,
            networkAccess: pipeline.requirements.networkAccess,
            executionPlatform: pipeline.requirements.executionPlatform,
            artifactTarget: pipeline.requirements.artifactTarget)
    }

    func execute(in context: ActionContext) async throws {
        try context.files.remove(sdk)
        try context.files.createDirectory(sdk)
        try await pipeline.execute(in: context)
    }
}
