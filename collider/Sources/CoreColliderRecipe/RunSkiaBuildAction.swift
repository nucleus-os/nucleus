import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct RunSkiaBuildAction: ColliderAction {
    static let kind: ActionKind = "core.build-skia"

    let pipeline: LinuxCommandPipeline
    let exportDirectory: FilePath

    init(commands: [LinuxCommand], exportDirectory: FilePath) throws {
        pipeline = try LinuxCommandPipeline(commands)
        self.exportDirectory = exportDirectory
    }

    var identity: LinuxCommandPipeline.Identity { pipeline.identity }

    var requirements: ActionRequirements { pipeline.requirements }

    func execute(in context: ActionContext) async throws {
        if let metadata = try context.files.metadataWithoutFollowingSymlinks(
            for: exportDirectory),
            metadata.type != .directory
        {
            try context.files.remove(exportDirectory)
        }
        try context.files.createDirectory(exportDirectory)
        try await pipeline.execute(in: context)
    }
}
