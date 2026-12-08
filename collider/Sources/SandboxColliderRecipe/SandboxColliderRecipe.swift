import ColliderCore
import Foundation
import SystemPackage

package enum SandboxTaskIDs {
    package static let swiftPMOverlayBuild = TaskID(
        rawValue: "sandbox.swiftpm-overlay-build")
    package static func packageRootView(_ identifier: String) -> TaskID {
        TaskID(rawValue: "sandbox.package-root-view.\(identifier)")
    }
    package static let swiftPMOverlayArtifact = TaskID(
        rawValue: "sandbox.swiftpm-overlay-artifact")
    package static let dependencies = TaskID(rawValue: "sandbox.host-environment")
}

package struct SandboxArtifacts: Sendable {
    package let component: ComponentDefinition
    package let configuration: NativeSandboxBaseConfiguration
    /// The package-root view each Swift build lane mounts, by request
    /// identifier. A build's package root is a projection of what its manifest
    /// declares rather than the checkout it sits in.
    package let packageRootViews: [String: ArtifactReference]
}

public enum SandboxColliderRecipe {
    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "sandbox"),
        canonicalName: "sandbox",
        directoryName: "collider/sandbox")

    package static func prepare(
        repositoryRoot: FilePath,
        context sourceContext: FilePath,
        cacheRoot: FilePath,
        ccache: FilePath,
        environment: [String: String],
        identityPathMap: IdentityPathMap,
        packageRootViews packageRootViewRequests: [PackageRootViewRequest] = []
    ) throws -> SandboxArtifacts {
        let hostEnvironmentRecordPath = cacheRoot.appending("dependency-image-id")
        let overlayRoot = cacheRoot.appending("swiftpm-overlay/artifact")
        let swiftPMSource = repositoryRoot.appending(
            "swift-sdk/source/swift-package-manager")
        // The overlay lane compiles pinned SwiftPM, whose lock pins SwiftBuild
        // and every other dependency, so its one checkout is the whole source.
        // It is a gitlink whose `.git` is a directory in place rather than a
        // file pointing into the superproject, so the assembly step's revision
        // and cleanliness checks resolve inside the subtree.
        let overlaySourceMounts = [swiftPMSource].map {
            SandboxMount(
                source: $0,
                target: identityPathMap.executionPath($0),
                access: .readOnly)
        }
        // The Linux role compiles with swift.org's pinned toolchain, so the
        // pin names the compiler identically wherever this graph is planned.
        let swiftCompilerIdentity = try LinuxToolchainPin.load(
            from: repositoryRoot.appending("swift-sdk/toolchain-inputs.json")
        ).compilerIdentity
        let overlayManifest = try SwiftPMOverlayInputManifest.load(
            from: sourceContext.appending("swiftpm-overlay-inputs.json"))

        var dependencyBuilder = TaskBuilder(
            id: SandboxTaskIDs.dependencies,
            component: descriptor.id)
        let hostEnvironmentRecord: ArtifactReference =
            try dependencyBuilder.output(
                "image-id",
                path: hostEnvironmentRecordPath,
                validation: .regularFile)
        // The linux-x86_64 role builds from the host: the record of its
        // environment stands in for a builder image, and is re-read on every
        // run because installed packages change without any input saying so.
        let packageList = repositoryRoot.appending("tools/linux-packages.txt")
        let dependencyTask = dependencyBuilder.build(
            inputs: [
                .file(packageList),
                .file(sourceContext.appending("entrypoint.sh")),
            ],
            postconditions: [
                PathPostcondition(path: ccache, validation: .exists)
            ],
            locks: [.checkout("sandbox-host-environment")],
            assessmentPolicy: .always,
            action: try AnyColliderAction(
                RecordLinuxHostEnvironmentAction(
                    packageList: packageList,
                    swiftToolchain: NativeLinuxTarget.swiftToolchainRoot,
                    androidNDK: NativeLinuxTarget.androidNDKRoot,
                    record: cacheRoot.appending("host-environment"),
                    environmentRecord: hostEnvironmentRecordPath,
                    ccache: ccache)))

        let swiftPMInvocation = SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: swiftPMSource,
                buildSystem: .native,
                configuration: .release,
                target: .host(identity: NativeLinuxTarget.builder.targetTriple),
                toolchainIdentity: "swift-6.4-"
                    + overlayManifest.swiftPackageManagerRevision,
                maximumParallelism: SwiftBuildContext.defaultMaximumParallelism,
                execution: .sandbox(
                    SwiftPMSandboxExecution(
                        executionPlatform: .linuxBuild,
                        artifactTarget: .linuxBuild,
                        environmentRecord: hostEnvironmentRecord,
                        hostname: "nucleus-swiftpm-overlay",
                        hostWorkingDirectory: swiftPMSource,
                        mounts: overlaySourceMounts,
                        buildWorkspace: PersistentWorkspaceDeclaration(
                            identity: PersistentWorkspaceIdentity(
                                key: "nucleus-swiftpm-overlay",
                                artifactTarget: .linuxBuild,
                                role: "build"),
                            capacityBytes: 50 * 1_024 * 1_024 * 1_024),
                        hostDependencyCache: cacheRoot.appending(
                            "swiftpm-overlay/dependency-cache"),
                        resourceLimits: .build,
                        sandboxEnvironment: [
                            "HOME": "/home/nucleus-build",
                            "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux",
                            "NUCLEUS_SWIFTPM_RETAIN_CONTEXTS": "1",
                        ],
                        commandPrefix: ["swiftpm"])),
                identityPathMap: identityPathMap),
            scratchPath: cacheRoot.appending("swiftpm-overlay/scratch"),
            dependencyLock: swiftPMSource.appending("Package.resolved"))
        let swiftPMProduct = swiftPMInvocation.product(
            package: "SwiftPM",
            product: "swift-package-manager",
            packageRoot: swiftPMSource,
            environment: environment)
        var overlayBuildBuilder = TaskBuilder(
            id: SandboxTaskIDs.swiftPMOverlayBuild,
            component: descriptor.id)
        let swiftPMExecutable = try overlayBuildBuilder.executableOutput(
            "swift-package-manager",
            path: swiftPMInvocation.executable("swift-package-manager"))
        let overlayBuildTask = overlayBuildBuilder.build(
            swiftProducts: [swiftPMProduct],
            inputs: [
                .sourceCheckout(swiftPMSource),
                swiftPMInvocation.identityInput,
            ],
            locks: [.checkout("native-swiftpm-overlay-build")])

        var overlayArtifactBuilder = TaskBuilder(
            id: SandboxTaskIDs.swiftPMOverlayArtifact,
            component: descriptor.id)
        overlayArtifactBuilder.consume(swiftPMExecutable)
        overlayArtifactBuilder.consume(hostEnvironmentRecord)
        let overlayArtifact: ArtifactReference = try overlayArtifactBuilder.output(
            "root",
            path: overlayRoot,
            validation: .nonEmptyDirectory)
        let overlayArtifactTask = overlayArtifactBuilder.build(
            inputs: [
                .file(sourceContext.appending("swiftpm-overlay-inputs.json")),
                .file(sourceContext.appending("assemble-swiftpm-overlay.sh")),
                .sourceCheckout(swiftPMSource),
            ],
            locks: [.checkout("native-swiftpm-overlay-artifact")],
            action: try AnyColliderAction(
                AssembleSwiftPMOverlayAction(
                    environmentRecord: hostEnvironmentRecord,
                    sourceMounts: overlaySourceMounts,
                    products: swiftPMInvocation.productsDirectory,
                    outputRoot: overlayRoot,
                    assemblyScript: sourceContext.appending(
                        "assemble-swiftpm-overlay.sh"),
                    swiftPMSource: swiftPMSource,
                    inputs: overlayManifest,
                    swiftCompilerIdentity: swiftCompilerIdentity,
                    identityPathMap: identityPathMap,
                    environment: environment)))

        let packageRootViewRoot =
            packageRootViewRequests.first?.view.removingLastComponent()
            ?? cacheRoot.appending("package-root-views")
        var packageRootViewTasks: [TaskDeclaration] = []
        var packageRootViews: [String: ArtifactReference] = [:]
        for request in packageRootViewRequests.sorted(by: {
            $0.identifier < $1.identifier
        }) {
            var builder = TaskBuilder(
                id: SandboxTaskIDs.packageRootView(request.identifier),
                component: descriptor.id)
            let view: ArtifactReference = try builder.output(
                "view",
                path: request.view,
                validation: .nonEmptyDirectory)
            packageRootViews[request.identifier] = view
            packageRootViewTasks.append(
                builder.build(
                    inputs: request.files.map { .file($0) },
                    locks: [.checkout("native-package-root-view-\(request.identifier)")],
                    action: try AnyColliderAction(
                        MaterializePackageRootViewAction(request: request))))
        }

        let configuration = NativeSandboxBaseConfiguration(
            environmentRecord: hostEnvironmentRecord,
            swiftPMOverlay: overlayArtifact,
            ccache: ccache,
            environment: environment,
            swiftPMOverlayRevision:
                overlayManifest.swiftPackageManagerRevision,
            androidNDKRoot: NativeLinuxTarget.androidNDKRoot.string)
        return SandboxArtifacts(
            component: try ComponentDefinition(
                descriptor: descriptor,
                tasks: [
                    dependencyTask,
                    overlayBuildTask,
                    overlayArtifactTask,
                ] + packageRootViewTasks,
                entrypoints: [
                    ComponentEntrypoint(
                        id: .bootstrap,
                        roots: [dependencyTask.id, overlayArtifactTask.id])
                ],
                storage: [
                    StorageDeclaration(
                        id: "sandbox-metadata",
                        owner: descriptor.id,
                        producers: [
                            .task(dependencyTask.id),
                            .task(overlayBuildTask.id),
                            .task(overlayArtifactTask.id),
                        ],
                        storageClass: .cache,
                        root: cacheRoot,
                        safetyRoot: cacheRoot.removingLastComponent(),
                        retentionPolicy: .singleWorkingSet),
                    StorageDeclaration(
                        id: "sandbox-package-root-views",
                        owner: descriptor.id,
                        producers: Set(packageRootViewTasks.map { StorageProducer.task($0.id) }),
                        storageClass: .cache,
                        root: packageRootViewRoot,
                        safetyRoot: packageRootViewRoot.removingLastComponent(),
                        retentionPolicy: .singleWorkingSet),
                    StorageDeclaration(
                        id: "sandbox-ccache",
                        owner: descriptor.id,
                        producers: [.task(dependencyTask.id)],
                        storageClass: .cache,
                        root: ccache,
                        safetyRoot: ccache.removingLastComponent(),
                        retentionPolicy: .toolManagedLimit(
                            maximumBytes: 50 * 1_024 * 1_024 * 1_024)),
                ]),
            configuration: configuration,
            packageRootViews: packageRootViews)
    }
}

private struct AssembleSwiftPMOverlayAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let execution: SandboxExecution

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: SandboxExecutionActionIdentity(execution))
        }
    }

    static let kind: ActionKind = "sandbox.assemble-swiftpm-overlay"

    private let execution: SandboxExecution
    private let pipeline: SandboxExecutionPipeline
    private let outputRoot: FilePath
    private let pinnedSources: [(source: FilePath, revision: String)]

    var identity: Identity { Identity(execution: execution) }
    var requirements: ActionRequirements { pipeline.requirements }

    init(
        environmentRecord: ArtifactReference,
        sourceMounts: [SandboxMount],
        products: FilePath,
        outputRoot: FilePath,
        assemblyScript: FilePath,
        swiftPMSource: FilePath,
        inputs: SwiftPMOverlayInputManifest,
        swiftCompilerIdentity: String,
        identityPathMap: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.outputRoot = outputRoot
        pinnedSources = [(swiftPMSource, inputs.swiftPackageManagerRevision)]
        let entrypoint = SandboxMountedEntrypoint(
            environmentRecord: environmentRecord,
            executable: assemblyScript,
            sandboxDirectory: "/collider-entrypoints/swiftpm-overlay")
        execution = SandboxExecution(
            executionPlatform: .linuxBuild,
            artifactTarget: .linuxBuild,
            environmentRecord: environmentRecord.path,
            hostname: "nucleus-swiftpm-overlay-artifact",
            workingDirectory: identityPathMap.executionPath(swiftPMSource),
            hostWorkingDirectory: swiftPMSource,
            mounts: sourceMounts + [
                SandboxMount(
                    source: products,
                    target: identityPathMap.executionPath(products),
                    access: .readOnly),
                SandboxMount(
                    boundedExport: outputRoot,
                    target: identityPathMap.executionPath(outputRoot)),
                entrypoint.mount,
            ],
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: .build,
            sandboxEnvironment: [
                "HOME": "/home/nucleus-build",
                "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux",
                "NUCLEUS_SWIFTPM_OVERLAY_OUTPUT": identityPathMap.executionPath(outputRoot),
                "NUCLEUS_SWIFTPM_OVERLAY_PRODUCTS": identityPathMap.executionPath(products),
                "NUCLEUS_SWIFTPM_REVISION": inputs.swiftPackageManagerRevision,
                "NUCLEUS_SWIFT_COMPILER_IDENTITY": swiftCompilerIdentity,
                "SOURCE_DATE_EPOCH": String(inputs.sourceDateEpoch),
            ],
            imageEntrypointOverride: entrypoint.sandboxPath,
            command: ["assemble"],
            environment: environment,
            output: .logged)
        pipeline = try SandboxExecutionPipeline([execution])
    }

    func execute(in context: ActionContext) async throws {
        for pinned in pinnedSources {
            try await verify(pinned.source, isAt: pinned.revision, in: context)
        }
        try context.files.createDirectory(outputRoot)
        try await context.sandbox.run(execution)
    }

    /// Asserts a pinned source is the revision the overlay claims and carries
    /// no modification.
    ///
    /// Source identity establishes that the tree did not change, not that it is
    /// the revision the manifest names, so nothing else states this. It runs
    /// here rather than inside the assembly step because only the submodule
    /// subtree crosses into that container, while a gitlink's `.git` is a file
    /// naming a directory in the superproject wherever the checkout was made by
    /// cloning with submodules. Asking git there answers only for a checkout
    /// whose repository happens to sit in place, which the authoritative one
    /// does and a work tree created by cloning does not; the host holds the
    /// whole repository either way.
    private func verify(
        _ source: FilePath,
        isAt revision: String,
        in context: ActionContext
    ) async throws {
        let head = try await git(["rev-parse", "HEAD"], in: source, context: context)
        guard head == revision else {
            throw SwiftPMOverlaySourceFailure.unexpectedRevision(
                source: source, expected: revision, actual: head)
        }
        let modifications = try await git(
            ["status", "--porcelain"], in: source, context: context)
        guard modifications.isEmpty else {
            throw SwiftPMOverlaySourceFailure.modified(source: source)
        }
    }

    private func git(
        _ arguments: [String],
        in source: FilePath,
        context: ActionContext
    ) async throws -> String {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .named("git"),
                arguments: ["-C", source.string] + arguments,
                workingDirectory: source,
                environment: execution.environment,
                output: .captured(limit: 1 << 20)))
        guard result.status == 0 else {
            throw SwiftPMOverlaySourceFailure.notAGitCheckout(source)
        }
        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private enum SwiftPMOverlaySourceFailure: Error, CustomStringConvertible {
    case notAGitCheckout(FilePath)
    case unexpectedRevision(source: FilePath, expected: String, actual: String)
    case modified(source: FilePath)

    var description: String {
        switch self {
        case .notAGitCheckout(let source):
            return "pinned overlay source is not a readable git checkout: \(source)"
        case .unexpectedRevision(let source, let expected, let actual):
            return
                "pinned overlay source \(source) is at \(actual), "
                + "and the overlay manifest names \(expected)"
        case .modified(let source):
            return "pinned overlay source has uncommitted modifications: \(source)"
        }
    }
}
