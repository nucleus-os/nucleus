#if os(Linux)
import ColliderCore
import Foundation
import SystemPackage

package struct PublishRuntimeGenerationAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let products: FilePath
        let prefix: FilePath
        let generationsRoot: FilePath
        let packageManifestsRoot: FilePath
        let rollbackGenerationCount: UInt32
        let sessionPackage: FilePath
        let buildMetadata: String
        let targetArchitecture: PlatformArchitecture
        let targetLibraryRoots: [FilePath]

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: products)
            encoder.append(path: prefix)
            encoder.append(path: generationsRoot)
            encoder.append(path: packageManifestsRoot)
            encoder.append(UInt64(rollbackGenerationCount))
            encoder.append(path: sessionPackage)
            encoder.append(buildMetadata)
            encoder.append(targetArchitecture.rawValue)
            // The sysroot a generation is assembled from decides what it ships.
            encoder.appendSequence(targetLibraryRoots) { $0.append(path: $1) }
        }
    }

    package static let kind: ActionKind = "shell.publish-runtime-generation"

    let products: FilePath
    let prefix: FilePath
    let generationsRoot: FilePath
    let packageManifestsRoot: FilePath
    let rollbackGenerationCount: UInt32
    let sessionPackage: FilePath
    let buildMetadata: String
    let targetArchitecture: PlatformArchitecture
    let targetLibraryRoots: [FilePath]
    package let environment: [String: String]

    package var identity: Identity {
        Identity(
            products: products,
            prefix: prefix,
            generationsRoot: generationsRoot,
            packageManifestsRoot: packageManifestsRoot,
            rollbackGenerationCount: rollbackGenerationCount,
            sessionPackage: sessionPackage,
            buildMetadata: buildMetadata,
            targetArchitecture: targetArchitecture,
            targetLibraryRoots: targetLibraryRoots)
    }

    package var requirements: ActionRequirements {
        let effects = [
            ActionEffect(.read, scope: .input(products)),
            ActionEffect(.read, scope: .checkout(sessionPackage)),
            ActionEffect(.read, scope: .unrestricted(FilePath("/"))),
            ActionEffect(
                .readWrite,
                scope: .unrestricted(FilePath("/tmp/nucleus-systemd-analyze"))),
            ActionEffect(.readWrite, scope: .scratch(generationsRoot)),
            ActionEffect(.readWrite, scope: .publication(packageManifestsRoot)),
            ActionEffect(.readWrite, scope: .publication(prefix)),
        ]
        return ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "bash", executable: .named("bash"), role: .operational),
                ActionToolRequirement(
                    "patchelf", executable: .named("patchelf"), role: .semantic),
                ActionToolRequirement(
                    "readelf", executable: .named("readelf"), role: .semantic),
                ActionToolRequirement(
                    "llvm-strip", executable: .named("llvm-strip"), role: .semantic),
                ActionToolRequirement(
                    "systemd-analyze",
                    executable: .named("systemd-analyze"),
                    role: .operational),
            ],
            effects: effects,
            // Wherever the publishing process runs: the Linux role's host, or a
            // build guest the runtime publisher runs in.
            executionPlatform: ExecutionPlatform(
                environment: .native,
                operatingSystem: .linux,
                architecture: RunnerPlatform.current.architecture),
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: targetArchitecture,
                abi: "glibc"))
    }

    package init(
        products: FilePath,
        prefix: FilePath,
        generationsRoot: FilePath,
        packageManifestsRoot: FilePath,
        rollbackGenerationCount: UInt32,
        sessionPackage: FilePath,
        buildMetadata: String,
        targetArchitecture: PlatformArchitecture,
        targetLibraryRoots: [FilePath],
        environment: [String: String]
    ) {
        self.products = products
        self.prefix = prefix
        self.generationsRoot = generationsRoot
        self.packageManifestsRoot = packageManifestsRoot
        self.rollbackGenerationCount = rollbackGenerationCount
        self.sessionPackage = sessionPackage
        self.buildMetadata = buildMetadata
        self.targetArchitecture = targetArchitecture
        self.targetLibraryRoots = targetLibraryRoots
        self.environment = environment
    }

    private var assembly: RuntimeAssembly {
        RuntimeAssembly(
            products: products,
            sessionPackage: sessionPackage,
            buildMetadata: buildMetadata,
            targetArchitecture: targetArchitecture,
            targetLibraryRoots: targetLibraryRoots,
            environment: environment)
    }

    package func execute(in context: ActionContext) async throws {
        if let metadata = try context.files.metadataWithoutFollowingSymlinks(
            for: prefix),
            metadata.type != .symbolicLink
        {
            throw RuntimePublicationFailure(
                "active runtime path must be absent or a generation symlink: \(prefix)")
        }

        try context.files.createDirectory(generationsRoot)
        let candidate = generationsRoot.appending(".candidate-runtime")
        var published = false
        defer {
            if !published { try? context.files.remove(candidate) }
        }
        try await assembly.assemble(
            into: candidate,
            relocationScratch: generationsRoot.appending(".relocation-runtime"),
            context: context)

        let digest = try context.files.digest(tree: candidate)
        let generation = generationsRoot.appending(
            hex(digest.bytes.prefix(12)))
        try context.files.publishGeneration(
            candidate: candidate,
            generation: generation,
            active: prefix)
        published = true
        try writePackageManifests(
            artifactDigest: digest.description,
            generationName: generation.lastComponent?.string ?? "",
            context: context)
        try context.files.pruneDirectories(
            DirectoryRetentionPlan(
                safetyRoot: generationsRoot.removingLastComponent(),
                rules: [
                    DirectoryRetentionRule(
                        root: generationsRoot,
                        current: prefix,
                        retain: rollbackGenerationCount,
                        naming: .contentIdentity),
                    DirectoryRetentionRule(
                        root: packageManifestsRoot,
                        current: packageManifestsRoot.appending("current"),
                        retain: rollbackGenerationCount,
                        naming: .contentIdentity),
                ]))
    }

    private func writePackageManifests(
        artifactDigest: String,
        generationName: String,
        context: ActionContext
    ) throws {
        guard !generationName.isEmpty else {
            throw RuntimePublicationFailure("runtime generation has no name")
        }
        let pamTemplate = String(
            decoding: try context.files.read(
                sessionPackage.appending("nucleus.pam.in")),
            as: UTF8.self)
        let systemdUnitTemplate = String(
            decoding: try context.files.read(
                sessionPackage.appending("nucleus@.service")),
            as: UTF8.self)
        let desktopEntryTemplate = String(
            decoding: try context.files.read(
                sessionPackage.appending("nucleus-wayland.desktop")),
            as: UTF8.self)
        let candidate = packageManifestsRoot.appending(".candidate")
        try context.files.remove(candidate)
        try context.files.createDirectory(candidate)
        for manifest in try LinuxDistributionPackaging.encodedManifests(
            architecture: targetArchitecture,
            artifactDigest: artifactDigest,
            systemdUnitTemplate: systemdUnitTemplate,
            desktopEntryTemplate: desktopEntryTemplate,
            pamTemplate: pamTemplate)
        {
            try context.files.write(
                manifest.bytes,
                to: candidate.appending("\(manifest.family.rawValue).json"))
        }
        try context.files.publishGeneration(
            candidate: candidate,
            generation: packageManifestsRoot.appending(generationName),
            active: packageManifestsRoot.appending("current"))
    }

}

private func hex(_ bytes: some Sequence<UInt8>) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var encoded: [UInt8] = []
    for byte in bytes {
        encoded.append(digits[Int(byte >> 4)])
        encoded.append(digits[Int(byte & 0x0f)])
    }
    return String(decoding: encoded, as: UTF8.self)
}

struct RuntimePublicationFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = "runtime publication failed: \(description)"
    }
}
#endif
