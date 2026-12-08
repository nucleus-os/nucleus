import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageContracts
import SystemPackage

package struct LinuxNativePackagePayloadPublication: Hashable, Sendable {
    package let architecture: PlatformArchitecture
    package let runtimeArtifactRoot: FilePath
    package let outputRoot: FilePath
    package let package: LinuxNativePackageName

    package init(
        architecture: PlatformArchitecture,
        runtimeArtifactRoot: FilePath,
        outputRoot: FilePath,
        package: LinuxNativePackageName
    ) {
        self.architecture = architecture
        self.runtimeArtifactRoot = runtimeArtifactRoot
        self.outputRoot = outputRoot
        self.package = package
    }
}

struct LinuxNativePackagePayloadManifest: Codable, Sendable {
    let package: LinuxNativePackageName
    let generation: String
}

package struct MaterializeLinuxNativePackagePayloadAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let publication: LinuxNativePackagePayloadPublication

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(publication.architecture.rawValue)
            encoder.append(path: publication.runtimeArtifactRoot)
            encoder.append(path: publication.outputRoot)
            encoder.append(publication.package.rawValue)
        }
    }

    package static let kind: ActionKind = "linux.materialize-native-package-payload"

    let publication: LinuxNativePackagePayloadPublication

    package init(publication: LinuxNativePackagePayloadPublication) {
        self.publication = publication
    }

    package var identity: Identity { Identity(publication: publication) }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(
                    .read,
                    scope: .input(publication.runtimeArtifactRoot)),
                ActionEffect(
                    .readWrite,
                    scope: .publication(publication.outputRoot)),
            ],
            executionPlatform: .linuxBuild,
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: publication.architecture,
                abi: "glibc"))
    }

    package func execute(in context: ActionContext) async throws {
        let assembly = AssembleLinuxNativePackagesAction(
            publication: LinuxNativePackagePublication(
                architecture: publication.architecture,
                sourceSnapshot: FilePath("/unused/source-snapshot"),
                runtimeArtifactRoot: publication.runtimeArtifactRoot,
                outputRoot: publication.outputRoot,
                assemblerExecutable: FilePath("/unused/assembler"),
                hostEnvironmentID: FilePath("/unused/builder-image"),
                producingTask: TaskID(rawValue: "linux.payload"),
                producerRunner: .current,
                environment: [:]))
        let runtimePublication = try assembly.activeRuntimePublication(
            files: context.files)
        let runtime = try assembly.runtimeManifest(.debian, files: context.files)
        try validateRuntimePackageInput(
            runtime,
            activeGeneration: runtimePublication.generation,
            activeDigest: runtimePublication.digest)
        let cohort = try LinuxNativePackageCohortContract(
            runtime: runtime,
            architecture: publication.architecture)
        guard
            let package = cohort.manifest.packages.first(where: {
                $0.name == publication.package
            })
        else {
            throw LinuxNativePackageAssemblyFailure(
                "canonical package manifest is missing: \(publication.package.rawValue)")
        }

        let generations = publication.outputRoot.appending("generations")
        let candidate = generations.appending(".candidate")
        try context.files.createDirectory(generations)
        try context.files.remove(candidate)
        let start = ContinuousClock().now
        try assembly.materialize(
            package: package,
            cohort: cohort.manifest,
            runtimeManifest: runtime,
            runtimePayload: runtimePublication.payload,
            root: candidate,
            files: context.files)
        let byteCount = try linuxNativePackageLogicalByteCount(
            at: candidate,
            files: context.files)
        let digest = try context.files.digest(tree: candidate)
        let generation = generations.appending("sha256-\(digest.hexadecimal)")
        try context.files.publishGeneration(
            candidate: candidate,
            generation: generation,
            active: publication.outputRoot.appending("current"))
        try context.files.write(
            try encodedJSON(
                LinuxNativePackagePayloadManifest(
                    package: publication.package,
                    generation: "generations/sha256-\(digest.hexadecimal)")),
            to: publication.outputRoot.appending("payload.json"))
        context.observations.record(
            ActionStageObservation(
                name: LinuxNativePackageStage.payloadMaterialization.observationName,
                durationNanoseconds: elapsedNanoseconds(since: start),
                inputByteCount: byteCount,
                outputByteCount: byteCount))
        context.observations.record(
            ActionStageObservation(
                name: LinuxNativePackageChildStage.payloadMaterialization
                    .observationName(package: publication.package),
                durationNanoseconds: elapsedNanoseconds(since: start),
                inputByteCount: byteCount,
                outputByteCount: byteCount))
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        try validateLinuxNativePackagePayloadPublication(
            publication.outputRoot,
            package: publication.package,
            files: files)
    }
}

package func validateLinuxNativePackagePayloadPublication(
    _ root: FilePath,
    package: LinuxNativePackageName,
    files: ActionFileSystem
) throws {
    let current = root.appending("current")
    guard
        try files.metadataWithoutFollowingSymlinks(for: current)?.type
            == .symbolicLink
    else {
        throw LinuxNativePackageAssemblyFailure(
            "canonical package payload is not published: \(package.rawValue)")
    }
    let target = try files.readSymbolicLink(current)
    guard
        target.range(
            of: #"^generations/sha256-[0-9a-f]{64}$"#,
            options: .regularExpression) != nil
    else {
        throw LinuxNativePackageAssemblyFailure(
            "canonical package payload has an invalid generation: \(package.rawValue)")
    }
    let manifest: LinuxNativePackagePayloadManifest = try decodeJSON(
        files.read(root.appending("payload.json")))
    guard manifest.package == package, manifest.generation == target else {
        throw LinuxNativePackageAssemblyFailure(
            "canonical package payload publication identity does not match: "
                + package.rawValue)
    }
    let payload = root.appending(target)
    let digest = try files.digest(tree: payload)
    guard target == "generations/sha256-\(digest.hexadecimal)" else {
        throw LinuxNativePackageAssemblyFailure(
            "canonical package payload generation does not match its contents: "
                + package.rawValue)
    }
}
