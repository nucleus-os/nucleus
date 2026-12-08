import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct RunReactNativeNativeBuildAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let artifactRoots: [FilePath]
        let pipeline: LinuxCommandPipeline.Identity

        func encode(into encoder: inout IdentityEncoder) {
            encoder.appendSequence(artifactRoots) { $0.append(path: $1) }
            encoder.append(nested: pipeline)
        }
    }

    static let kind: ActionKind = "rn.run-native-build"

    let artifactRoots: [FilePath]
    let pipeline: LinuxCommandPipeline

    init(artifactRoots: [FilePath], executions: [LinuxCommand]) throws {
        self.artifactRoots = artifactRoots
        pipeline = try LinuxCommandPipeline(executions)
    }

    var identity: Identity {
        Identity(
            artifactRoots: artifactRoots,
            pipeline: pipeline.identity)
    }

    var requirements: ActionRequirements {
        pipeline.requirements
    }

    func execute(in context: ActionContext) async throws {
        for artifactRoot in artifactRoots {
            try context.files.remove(artifactRoot)
            try context.files.createDirectory(artifactRoot)
        }
        try await pipeline.execute(in: context)
    }
}
