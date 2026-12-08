import ColliderCore
import Foundation
import SandboxColliderRecipe
import SystemPackage

package enum CEFTaskIDs {
    package static func download(_ target: CEFTarget) -> TaskID {
        TaskID(rawValue: "cef.\(target.rawValue).download")
    }

    /// The host unpacks each Linux archive for the builder, which cannot read
    /// bzip2; the macOS distribution is unpacked and packaged in one step.
    package static func unpack(_ target: CEFTarget) -> TaskID {
        TaskID(rawValue: "cef.\(target.rawValue).unpack")
    }

    package static func distribution(_ target: CEFTarget) -> TaskID {
        TaskID(rawValue: "cef.\(target.rawValue).distribution")
    }
}

/// CEF's official binary distributions for every target Nucleus embeds it on,
/// acquired by digest, packaged without SwiftShader, and validated by linking
/// an external consumer. Nucleus builds no Chromium.
public enum CEFColliderRecipe: ColliderComponent {
    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "cef"),
        canonicalName: "cef",
        directoryName: "cef")

    public static func makeComponent(
        in context: RecipeContext
    ) throws -> ComponentDefinition {
        let manifestPath = context.repositoryRoot.appending("cef/distribution.json")
        let distribution = try JSONDecoder().decode(
            CEFDistribution.self,
            from: Data(contentsOf: URL(fileURLWithPath: manifestPath.string)))
        try distribution.validate()
        let native = try context.configuration(
            SandboxGraphConfiguration.self,
            for: SandboxColliderRecipe.descriptor.id)
        let layout = CEFLayout(
            cacheRoot: context.cacheRoot.appending("cef"),
            artifactRoot: context.artifactRoot.appending("cef"))
        let tasks = try tasks(
            distribution: distribution,
            manifest: manifestPath,
            entrypoint: context.repositoryRoot.appending("cef/entrypoint.sh"),
            layout: layout,
            builder: native.builder.base)
        func producers(_ ids: [TaskID]) -> Set<StorageProducer> {
            Set(ids.map(StorageProducer.task))
        }
        let linux = CEFTarget.allCases.filter { $0.linuxArchitecture != nil }
        let distributions = CEFTarget.allCases.map(CEFTaskIDs.distribution)
        return try ComponentDefinition(
            descriptor: descriptor,
            tasks: tasks,
            entrypoints: [
                ComponentEntrypoint(
                    id: .bootstrap,
                    roots: Set(CEFTarget.allCases.map(CEFTaskIDs.download))),
                ComponentEntrypoint(id: .build, roots: Set(distributions)),
                // Packaging links the external consumer, which is CEF's test.
                ComponentEntrypoint(id: .testDefault, roots: Set(distributions)),
            ],
            storage: [
                StorageDeclaration(
                    id: "cef-downloads",
                    owner: descriptor.id,
                    producers: producers(CEFTarget.allCases.map(CEFTaskIDs.download)),
                    storageClass: .cache,
                    root: layout.downloads,
                    safetyRoot: layout.cacheRoot,
                    retentionPolicy: .singleWorkingSet),
                StorageDeclaration(
                    id: "cef-unpacked",
                    owner: descriptor.id,
                    producers: producers(linux.map(CEFTaskIDs.unpack)),
                    storageClass: .cache,
                    root: layout.unpacked,
                    safetyRoot: layout.cacheRoot,
                    retentionPolicy: .singleWorkingSet),
                StorageDeclaration(
                    id: "cef-distributions",
                    owner: descriptor.id,
                    producers: producers(distributions),
                    storageClass: .published,
                    root: layout.artifactRoot,
                    safetyRoot: layout.artifactRoot.removingLastComponent(),
                    retentionPolicy: .singleWorkingSet),
            ])
    }

    package static func tasks(
        distribution: CEFDistribution,
        manifest: FilePath,
        entrypoint: FilePath,
        layout: CEFLayout,
        builder: NativeSandboxBaseConfiguration
    ) throws -> [TaskDeclaration] {
        var tasks: [TaskDeclaration] = []
        for target in CEFTarget.allCases {
            let pinned = distribution.target(target)
            let lock = TaskLock.checkout("cef-\(target.rawValue)")
            let archivePath = layout.downloads.appending(distribution.archiveName(target))
            guard let digest = ArtifactDigest(sha256Hex: pinned.sha256) else {
                throw CEFDistributionFailure.invalid("\(target.rawValue) SHA-256")
            }
            let specification = try DownloadSpec(
                url: distribution.url(target),
                permittedRedirectOrigins: [CEFDistribution.origin],
                expectedDigest: digest,
                maximumResponseSize: Int64(pinned.size),
                acceptedMediaTypes: [
                    "application/octet-stream", "application/x-bzip2", "application/x-tar",
                ],
                requestTimeoutSeconds: 300,
                inactivityTimeoutSeconds: 60,
                maximumRedirects: 5,
                maximumRetries: 2,
                resumption: .validatorRequired)
            var download = TaskBuilder(id: CEFTaskIDs.download(target), component: descriptor.id)
            let archive: ArtifactReference = try download.output(
                "archive", path: archivePath, validation: .regularFile)
            tasks.append(
                download.build(
                    locks: [lock],
                    action: try AnyColliderAction(
                        DownloadCEFAction(specification: specification, destination: archivePath))))

            let published = layout.artifactRoot.appending(target.rawValue)
            guard let architecture = target.linuxArchitecture else {
                var package = TaskBuilder(
                    id: CEFTaskIDs.distribution(target), component: descriptor.id)
                package.consume(archive)
                let _: ArtifactReference = try package.output(
                    "distribution", path: published, validation: .nonEmptyDirectory)
                tasks.append(
                    package.build(
                        inputs: [.file(manifest)],
                        locks: [lock],
                        action: try AnyColliderAction(
                            UnpackCEFAction(
                                distribution: distribution, target: target,
                                archive: archivePath, destination: published,
                                packagesForMacOS: true))))
                continue
            }

            let unpackedPath = layout.unpacked.appending(target.rawValue)
            var unpack = TaskBuilder(id: CEFTaskIDs.unpack(target), component: descriptor.id)
            unpack.consume(archive)
            let unpacked: ArtifactReference = try unpack.output(
                "unpacked", path: unpackedPath, validation: .nonEmptyDirectory)
            tasks.append(
                unpack.build(
                    inputs: [.file(manifest)],
                    locks: [lock],
                    action: try AnyColliderAction(
                        UnpackCEFAction(
                            distribution: distribution, target: target,
                            archive: archivePath, destination: unpackedPath,
                            packagesForMacOS: false))))

            let mountedEntrypoint = SandboxMountedEntrypoint(
                environmentRecord: builder.environmentRecord,
                executable: entrypoint,
                sandboxDirectory: "/collider-entrypoints/cef")
            var package = TaskBuilder(
                id: CEFTaskIDs.distribution(target), component: descriptor.id)
            package.consume(unpacked)
            package.consume(builder.environmentRecord)
            let _: ArtifactReference = try package.output(
                "distribution", path: published, validation: .nonEmptyDirectory)
            let execution = SandboxExecution(
                executionPlatform: .linuxBuild,
                artifactTarget: .linuxX86_64,
                environmentRecord: builder.environmentRecordPath,
                hostname: "cef-package",
                workingDirectory: "/distribution",
                hostWorkingDirectory: published,
                mounts: [
                    SandboxMount(source: unpackedPath, target: "/unpacked", access: .readOnly),
                    SandboxMount(boundedExport: published, target: "/distribution"),
                    mountedEntrypoint.mount,
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                sandboxEnvironment: [
                    "NUCLEUS_CEF_HOST_LIBRARIES":
                        distribution.linuxHostLibraries.joined(separator: " "),
                    "NUCLEUS_CEF_MAJOR_VERSION": String(distribution.majorVersion),
                ],
                imageEntrypointOverride: mountedEntrypoint.sandboxPath,
                command: ["package", architecture],
                environment: builder.environment,
                output: .logged)
            tasks.append(
                package.build(
                    inputs: [mountedEntrypoint.input],
                    locks: [lock],
                    action: try AnyColliderAction(
                        PackageLinuxCEFAction(execution: execution, destination: published))))
        }
        return tasks
    }
}

package struct CEFLayout: Hashable, Sendable {
    package let cacheRoot: FilePath
    package let artifactRoot: FilePath

    package init(cacheRoot: FilePath, artifactRoot: FilePath) {
        self.cacheRoot = cacheRoot
        self.artifactRoot = artifactRoot
    }

    var downloads: FilePath { cacheRoot.appending("downloads") }
    var unpacked: FilePath { cacheRoot.appending("unpacked") }
}
