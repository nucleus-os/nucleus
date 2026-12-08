import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageContracts
import SystemPackage

package struct LinuxNativePackageAdapterPublication: Hashable, Sendable {
    package let architecture: PlatformArchitecture
    package let family: LinuxDistributionFamily
    package let package: LinuxNativePackageName
    package let runtimeArtifactRoot: FilePath
    package let payloadRoot: FilePath
    package let outputRoot: FilePath
    package let assemblerExecutable: FilePath

    package init(
        architecture: PlatformArchitecture,
        family: LinuxDistributionFamily,
        package: LinuxNativePackageName,
        runtimeArtifactRoot: FilePath,
        payloadRoot: FilePath,
        outputRoot: FilePath,
        assemblerExecutable: FilePath
    ) {
        self.architecture = architecture
        self.family = family
        self.package = package
        self.runtimeArtifactRoot = runtimeArtifactRoot
        self.payloadRoot = payloadRoot
        self.outputRoot = outputRoot
        self.assemblerExecutable = assemblerExecutable
    }
}

package struct AssembleLinuxNativePackageAdapterAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let publication: LinuxNativePackageAdapterPublication

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(publication.architecture.rawValue)
            encoder.append(publication.family.rawValue)
            encoder.append(publication.package.rawValue)
            encoder.append(path: publication.runtimeArtifactRoot)
            encoder.append(path: publication.payloadRoot)
            encoder.append(path: publication.outputRoot)
            encoder.append(path: publication.assemblerExecutable)
        }
    }

    package static let kind: ActionKind = "linux.assemble-native-package-adapter"

    let publication: LinuxNativePackageAdapterPublication

    package init(publication: LinuxNativePackageAdapterPublication) {
        self.publication = publication
    }

    package var identity: Identity { Identity(publication: publication) }

    package var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "dpkg-deb", executable: .named("dpkg-deb"), role: .semantic),
                ActionToolRequirement(
                    "gzip", executable: .named("gzip"), role: .semantic),
                ActionToolRequirement(
                    "pacman", executable: .named("pacman"), role: .semantic),
                ActionToolRequirement(
                    "rpm", executable: .named("rpm"), role: .semantic),
                ActionToolRequirement(
                    "rpmbuild", executable: .named("rpmbuild"), role: .semantic),
                ActionToolRequirement(
                    "tar", executable: .named("tar"), role: .semantic),
            ],
            effects: [
                ActionEffect(
                    .read,
                    scope: .input(publication.runtimeArtifactRoot)),
                ActionEffect(.readWrite, scope: .output(publication.payloadRoot)),
                ActionEffect(
                    .readWrite,
                    scope: .publication(publication.outputRoot)),
                ActionEffect(
                    .read,
                    scope: .input(publication.assemblerExecutable)),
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
                assemblerExecutable: publication.assemblerExecutable,
                hostEnvironmentID: FilePath("/unused/builder-image"),
                producingTask: TaskID(rawValue: "linux.adapter"),
                producerRunner: .current,
                environment: [:]))
        let runtimePublication = try assembly.activeRuntimePublication(
            files: context.files)
        let runtime = try assembly.runtimeManifest(
            publication.family,
            files: context.files)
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
                "adapter package manifest is missing: \(publication.package.rawValue)")
        }
        for path in package.ownedPaths {
            guard let permissions = path.permissions else { continue }
            try context.files.setPermissions(
                permissions,
                for: installedLinuxPackagePath(
                    path.path,
                    in: publication.payloadRoot))
        }
        try validateMaterializedRoot(
            package,
            root: publication.payloadRoot,
            files: context.files)
        let payloadByteCount = try linuxNativePackageLogicalByteCount(
            at: publication.payloadRoot,
            files: context.files)
        let generations = publication.outputRoot.appending("generations")
        let candidate = generations.appending(".candidate")
        try context.files.createDirectory(generations)
        try context.files.remove(candidate)
        try context.files.createDirectory(candidate)
        let archive = candidate.appending(nativeArchiveName(package))
        let recorder = LinuxNativePackageStageRecorder()
        let start = ContinuousClock().now
        let assemblerIdentity = try context.files.digest(
            file: publication.assemblerExecutable)
        try await AssembleLinuxNativePackagesAction.assemble(
            package: package,
            root: publication.payloadRoot,
            archive: archive,
            workRoot: publication.outputRoot,
            assemblerIdentity: assemblerIdentity,
            stageRecorder: recorder,
            context: context)
        let archiveByteCount = try linuxNativePackageLogicalByteCount(
            at: archive,
            files: context.files)
        let assemblyDuration = elapsedNanoseconds(since: start)
        recorder.record(
            package.family.assemblyStage,
            durationNanoseconds: assemblyDuration,
            inputByteCount: payloadByteCount,
            outputByteCount: archiveByteCount)
        recorder.record(
            .assembly,
            package: package.name,
            family: package.family,
            durationNanoseconds: assemblyDuration,
            inputByteCount: payloadByteCount,
            outputByteCount: archiveByteCount)
        let validationStart = ContinuousClock().now
        try await AssembleLinuxNativePackagesAction.validate(
            package: package,
            archive: archive,
            scratchRoot: publication.outputRoot,
            context: context)
        let validationDuration = elapsedNanoseconds(since: validationStart)
        recorder.record(
            package.family.validationStage,
            durationNanoseconds: validationDuration,
            inputByteCount: archiveByteCount,
            outputByteCount: 0)
        recorder.record(
            .validation,
            package: package.name,
            family: package.family,
            durationNanoseconds: validationDuration,
            inputByteCount: archiveByteCount,
            outputByteCount: 0)
        try context.files.write(
            try encodedJSON(package),
            to: candidate.appending("package.json"))
        let digest = try context.files.digest(tree: candidate)
        try context.files.publishGeneration(
            candidate: candidate,
            generation: generations.appending("sha256-\(digest.hexadecimal)"),
            active: publication.outputRoot.appending("current"))
        for observation in recorder.observations {
            context.observations.record(observation)
        }
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        try validateLinuxNativePackageAdapterPublication(
            publication.outputRoot,
            family: publication.family,
            package: publication.package,
            files: files)
    }
}

package func validateLinuxNativePackageAdapterPublication(
    _ root: FilePath,
    family: LinuxDistributionFamily,
    package: LinuxNativePackageName,
    files: ActionFileSystem
) throws {
    let current = root.appending("current")
    guard
        try files.metadataWithoutFollowingSymlinks(for: current)?.type
            == .symbolicLink
    else {
        throw LinuxNativePackageAssemblyFailure(
            "package adapter is not published: \(family.rawValue)/\(package.rawValue)")
    }
    let target = try files.readSymbolicLink(current)
    guard
        target.range(
            of: #"^generations/sha256-[0-9a-f]{64}$"#,
            options: .regularExpression) != nil
    else {
        throw LinuxNativePackageAssemblyFailure(
            "package adapter has an invalid generation: "
                + "\(family.rawValue)/\(package.rawValue)")
    }
    let generation = root.appending(target)
    let digest = try files.digest(tree: generation)
    guard target == "generations/sha256-\(digest.hexadecimal)" else {
        throw LinuxNativePackageAssemblyFailure(
            "package adapter generation does not match its contents")
    }
    let manifest: LinuxNativePackageManifest = try decodeJSON(
        files.read(generation.appending("package.json")))
    guard manifest.family == family, manifest.name == package,
        try files.metadata(
            for: generation.appending(nativeArchiveName(manifest)))?.type
            == .regular
    else {
        throw LinuxNativePackageAssemblyFailure(
            "package adapter publication is incomplete")
    }
}
