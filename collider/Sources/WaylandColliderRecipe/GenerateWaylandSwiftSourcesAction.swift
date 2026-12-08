import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct GenerateWaylandSwiftSourcesAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let generator: FilePath
        let scanner: FilePath
        let protocolsRoot: FilePath
        let waylandXML: FilePath
        let generatedDirectories: [FilePath]
        let generatedOutputDirectories: [FilePath]
        let generatedProtocols: FilePath
        let pipeline: LinuxCommandPipeline.Identity
        let manifests: [FilePath]

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: generator)
            encoder.append(path: scanner)
            encoder.append(path: protocolsRoot)
            encoder.append(path: waylandXML)
            encoder.appendSequence(generatedDirectories) { $0.append(path: $1) }
            encoder.appendSequence(generatedOutputDirectories) { $0.append(path: $1) }
            encoder.append(nested: pipeline)
            encoder.appendSequence(manifests) { $0.append(path: $1) }
            encoder.append(path: generatedProtocols)
        }
    }

    static let kind: ActionKind = "wayland.generate-swift-sources"

    let generator: ExecutableReference
    let scanner: ExecutableReference
    let protocolsRoot: FilePath
    let waylandXML: FilePath
    let generatedDirectories: [FilePath]
    let generatedOutputDirectories: [FilePath]
    let generatedProtocols: FilePath
    let pipeline: LinuxCommandPipeline
    let manifests: [FilePath]

    init(
        generator: ExecutableReference,
        scanner: ExecutableReference,
        protocolsRoot: FilePath,
        waylandXML: FilePath,
        generatedDirectories: [FilePath],
        generatedOutputDirectories: [FilePath],
        generatedProtocols: FilePath,
        commands: [LinuxCommand],
        manifests: [FilePath]
    ) throws {
        self.generator = generator
        self.scanner = scanner
        self.protocolsRoot = protocolsRoot
        self.waylandXML = waylandXML
        self.generatedDirectories = generatedDirectories
        self.generatedOutputDirectories = generatedOutputDirectories
        self.generatedProtocols = generatedProtocols
        pipeline = try LinuxCommandPipeline(commands)
        self.manifests = manifests
    }

    var identity: Identity {
        Identity(
            generator: generator.path,
            scanner: scanner.path,
            protocolsRoot: protocolsRoot,
            waylandXML: waylandXML,
            generatedDirectories: generatedDirectories,
            generatedOutputDirectories: generatedOutputDirectories,
            generatedProtocols: generatedProtocols,
            pipeline: pipeline.identity,
            manifests: manifests)
    }

    var requirements: ActionRequirements {
        var effects =
            [
                ActionEffect(.read, scope: .checkout(protocolsRoot)),
                ActionEffect(.read, scope: .input(waylandXML)),
            ]
            // Generation writes storage only. The committed copy is read by
            // verification and written by a human.
            + generatedOutputDirectories.map {
                ActionEffect(.readWrite, scope: .output($0))
            }
        for effect in pipeline.requirements.effects where !effects.contains(effect) {
            effects.append(effect)
        }
        return ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "swift-wayland-generator",
                    executable: generator.executable,
                    role: .semantic),
                ActionToolRequirement(
                    "wayland-scanner",
                    executable: scanner.executable,
                    role: .semantic),
            ],
            effects: effects,
            persistentWorkspaceEffects: pipeline.requirements.persistentWorkspaceEffects,
            lane: pipeline.requirements.lane,
            networkAccess: pipeline.requirements.networkAccess,
            executionPlatform: pipeline.requirements.executionPlatform,
            artifactTarget: pipeline.requirements.artifactTarget)
    }

    func execute(in context: ActionContext) async throws {
        for directory in generatedOutputDirectories {
            try context.files.remove(directory)
            try context.files.createDirectory(directory)
        }
        try context.files.createDirectory(generatedProtocols.appending("include"))
        try context.files.write([], to: generatedProtocols.appending("include/.gitkeep"))

        for command in pipeline.commands.dropLast() {
            try context.cancellation.check()
            try await context.run(command)
        }
        for manifest in manifests {
            try context.files.remove(manifest)
        }
        if let clientCommand = pipeline.commands.last {
            try context.cancellation.check()
            try await context.run(clientCommand)
        }
        for manifest in manifests {
            try context.files.remove(manifest)
        }
        // Generation stops here. What it produced is the output; the copy
        // beside the sources is authored state a human adopts, and a build that
        // wrote it would be rewriting the checkout it reads.
        try validateGeneratedDirectories(context.files)
    }

    private func validateGeneratedDirectories(_ files: ActionFileSystem) throws {
        guard generatedOutputDirectories.count == generatedDirectories.count else {
            throw WaylandGenerationFailure.mismatchedDirectorySets
        }
        for directory in generatedOutputDirectories {
            guard try files.metadata(for: directory)?.type == .directory,
                try !files.listRecursively(directory).isEmpty
            else {
                throw WaylandGenerationFailure.emptyOutput(directory)
            }
        }
    }

}
