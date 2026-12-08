import ColliderCore
import Foundation
import SystemPackage

package enum NativeBuilderTaskIDs {
    package static let swiftBuildRegressionTest = TaskID(
        rawValue: "native.swiftbuild-regression-test")
    package static let swiftPMRegressionTest = TaskID(
        rawValue: "native.swiftpm-regression-test")
    package static let swiftPMOverlayBuild = TaskID(
        rawValue: "native.swiftpm-overlay-build")
    package static func packageRootView(_ identifier: String) -> TaskID {
        TaskID(rawValue: "native.package-root-view.\(identifier)")
    }
    package static let swiftPMOverlayArtifact = TaskID(
        rawValue: "native.swiftpm-overlay-artifact")
    package static let dependencies = TaskID(rawValue: "native.builder-dependencies")
}

package struct NativeBuilderArtifacts: Sendable {
    package let component: ComponentDefinition
    package let configuration: NativeOCIBaseConfiguration
    /// The package-root view each Swift build lane mounts, by request
    /// identifier. A build's package root is a projection of what its manifest
    /// declares rather than the checkout it sits in.
    package let packageRootViews: [String: ArtifactReference]
}

public enum NativeBuilderColliderRecipe {
    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "native"),
        canonicalName: "native-builder",
        directoryName: "collider/images/native-builder")

    package static func prepare(
        repositoryRoot: FilePath,
        context sourceContext: FilePath,
        cacheRoot: FilePath,
        ccache: FilePath,
        environment: [String: String],
        identityPathMap: IdentityPathMap,
        packageRootViews packageRootViewRequests: [PackageRootViewRequest] = []
    ) throws -> NativeBuilderArtifacts {
        let dependencyImageID = cacheRoot.appending("dependency-image-id")
        let overlayRoot = cacheRoot.appending("swiftpm-overlay/artifact")
        let swiftPMSource = repositoryRoot.appending(
            "swift-sdk/source/swift-package-manager")
        let swiftBuildSource = repositoryRoot.appending(
            "swift-sdk/source/swift-build")
        // The overlay lane compiles pinned SwiftPM against pinned SwiftBuild,
        // and every task in it declares exactly these two checkouts. Each is a
        // gitlink whose `.git` is a directory in place rather than a file
        // pointing into the superproject, so the assembly step's revision and
        // cleanliness checks resolve inside the subtree and no part of this
        // lane reaches the checkout root.
        let overlaySourceMounts = [swiftPMSource, swiftBuildSource].map {
            OCIMount(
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
            id: NativeBuilderTaskIDs.dependencies,
            component: descriptor.id)
        let dependencyImage: ArtifactReference =
            try dependencyBuilder.output(
                "image-id",
                path: dependencyImageID,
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
            locks: [.checkout("native-builder-image")],
            assessmentPolicy: .always,
            action: try AnyColliderAction(
                RecordLinuxHostEnvironmentAction(
                    packageList: packageList,
                    swiftToolchain: NativeLinuxTarget.swiftToolchainRoot,
                    androidNDK: NativeLinuxTarget.androidNDKRoot,
                    record: cacheRoot.appending("host-environment"),
                    imageID: dependencyImageID,
                    ccache: ccache)))

        let swiftBuildInvocation = SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: swiftBuildSource,
                buildSystem: .native,
                configuration: .debug,
                target: .host(identity: NativeLinuxTarget.builder.targetTriple),
                toolchainIdentity: "swift-6.4-swiftbuild-"
                    + overlayManifest.swiftBuildRevision,
                maximumParallelism: SwiftBuildContext.defaultMaximumParallelism,
                execution: .oci(
                    SwiftPMOCIExecution(
                        executionPlatform: .linuxBuild,
                        artifactTarget: .linuxBuild,
                        image: dependencyImage,
                        hostname: "nucleus-swiftbuild-regression",
                        hostWorkingDirectory: swiftBuildSource,
                        mounts: [
                            OCIMount(
                                source: swiftBuildSource,
                                target: identityPathMap.executionPath(swiftBuildSource),
                                access: .readOnly)
                        ],
                        buildWorkspace: PersistentWorkspaceDeclaration(
                            identity: PersistentWorkspaceIdentity(
                                key: "nucleus-swiftbuild-tests",
                                artifactTarget: .linuxBuild,
                                role: "build"),
                            capacityBytes: 50 * 1_024 * 1_024 * 1_024),
                        hostDependencyCache: cacheRoot.appending(
                            "swiftbuild-regression/dependency-cache"),
                        resourceLimits: .build,
                        containerEnvironment: [
                            "HOME": "/home/nucleus-build",
                            "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux",
                            "NUCLEUS_SWIFTPM_RETAIN_CONTEXTS": "1",
                        ],
                        commandPrefix: ["swiftpm"])),
                identityPathMap: identityPathMap),
            scratchPath: cacheRoot.appending("swiftbuild-regression/scratch"),
            dependencyLock: swiftBuildSource.appending("Package.resolved"))
        let swiftBuildRegression = swiftBuildInvocation.testProduct(
            package: "SwiftBuild",
            testProduct: "SwiftBuildPackageTests",
            packageRoot: swiftBuildSource,
            environment: environment,
            options: SwiftTestOptions(filters: [
                "HostBuildToolTaskConstructionTests."
                    + "hostToolUsesHostSDKWhenDestinationIsAlsoLinux"
            ]))
        let swiftBuildRegressionTask = TaskBuilder(
            id: NativeBuilderTaskIDs.swiftBuildRegressionTest,
            component: descriptor.id
        ).build(
            swiftTests: [swiftBuildRegression],
            inputs: [
                .sourceCheckout(swiftBuildSource),
                swiftBuildInvocation.identityInput,
            ],
            locks: [.checkout("native-swiftbuild-regression-test")])

        let swiftPMInvocation = SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: swiftPMSource,
                buildSystem: .native,
                configuration: .release,
                target: .host(identity: NativeLinuxTarget.builder.targetTriple),
                toolchainIdentity: "swift-6.4-"
                    + overlayManifest.swiftPackageManagerRevision,
                maximumParallelism: SwiftBuildContext.defaultMaximumParallelism,
                execution: .oci(
                    SwiftPMOCIExecution(
                        executionPlatform: .linuxBuild,
                        artifactTarget: .linuxBuild,
                        image: dependencyImage,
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
                        containerEnvironment: [
                            "HOME": "/home/nucleus-build",
                            "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux",
                            "NUCLEUS_SWIFTPM_RETAIN_CONTEXTS": "1",
                        ],
                        commandPrefix: ["swiftpm"])),
                identityPathMap: identityPathMap),
            scratchPath: cacheRoot.appending("swiftpm-overlay/scratch"),
            dependencyLock: swiftPMSource.appending("Package.resolved"))
        let swiftPMRegression = swiftPMInvocation.testProduct(
            package: "SwiftPM",
            testProduct: "SwiftPMPackageTests",
            packageRoot: swiftPMSource,
            environment: environment,
            options: SwiftTestOptions(filters: [
                "SwiftBuildSystemTests.commandLineFlagsAreDestinationOnly"
            ]))
        let swiftPMRegressionTask = TaskBuilder(
            id: NativeBuilderTaskIDs.swiftPMRegressionTest,
            component: descriptor.id
        ).build(
            swiftTests: [swiftPMRegression],
            inputs: [
                .sourceCheckout(swiftPMSource),
                .sourceCheckout(swiftBuildSource),
                swiftPMInvocation.identityInput,
            ],
            locks: [.checkout("native-swiftpm-regression-test")]
        ).addingDependencies([swiftBuildRegressionTask.id])

        let swiftPMProduct = swiftPMInvocation.product(
            package: "SwiftPM",
            product: "swift-package-manager",
            packageRoot: swiftPMSource,
            environment: environment)
        var overlayBuildBuilder = TaskBuilder(
            id: NativeBuilderTaskIDs.swiftPMOverlayBuild,
            component: descriptor.id)
        let swiftPMExecutable = try overlayBuildBuilder.executableOutput(
            "swift-package-manager",
            path: swiftPMInvocation.executable("swift-package-manager"))
        let overlayBuildTask = overlayBuildBuilder.build(
            swiftProducts: [swiftPMProduct],
            inputs: [
                .sourceCheckout(swiftPMSource),
                .sourceCheckout(swiftBuildSource),
                swiftPMInvocation.identityInput,
            ],
            locks: [.checkout("native-swiftpm-overlay-build")]
        ).addingDependencies([swiftPMRegressionTask.id])

        var overlayArtifactBuilder = TaskBuilder(
            id: NativeBuilderTaskIDs.swiftPMOverlayArtifact,
            component: descriptor.id)
        overlayArtifactBuilder.consume(swiftPMExecutable)
        overlayArtifactBuilder.consume(dependencyImage)
        let overlayArtifact: ArtifactReference = try overlayArtifactBuilder.output(
            "root",
            path: overlayRoot,
            validation: .nonEmptyDirectory)
        let overlayArtifactTask = overlayArtifactBuilder.build(
            inputs: [
                .file(sourceContext.appending("swiftpm-overlay-inputs.json")),
                .file(sourceContext.appending("assemble-swiftpm-overlay.sh")),
                .sourceCheckout(swiftPMSource),
                .sourceCheckout(swiftBuildSource),
            ],
            locks: [.checkout("native-swiftpm-overlay-artifact")],
            action: try AnyColliderAction(
                AssembleSwiftPMOverlayAction(
                    image: dependencyImage,
                    sourceMounts: overlaySourceMounts,
                    products: swiftPMInvocation.productsDirectory,
                    outputRoot: overlayRoot,
                    assemblyScript: sourceContext.appending(
                        "assemble-swiftpm-overlay.sh"),
                    swiftPMSource: swiftPMSource,
                    swiftBuildSource: swiftBuildSource,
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
                id: NativeBuilderTaskIDs.packageRootView(request.identifier),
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

        let configuration = NativeOCIBaseConfiguration(
            image: dependencyImage,
            swiftPMOverlay: overlayArtifact,
            ccache: ccache,
            environment: environment,
            swiftPMOverlayRevision:
                overlayManifest.swiftPackageManagerRevision,
            androidNDKRoot: NativeLinuxTarget.androidNDKRoot.string)
        return NativeBuilderArtifacts(
            component: try ComponentDefinition(
                descriptor: descriptor,
                tasks: [
                    dependencyTask,
                    swiftBuildRegressionTask,
                    swiftPMRegressionTask,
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
                        id: "native-builder-metadata",
                        owner: descriptor.id,
                        producers: [
                            .task(dependencyTask.id),
                            .task(swiftBuildRegressionTask.id),
                            .task(swiftPMRegressionTask.id),
                            .task(overlayBuildTask.id),
                            .task(overlayArtifactTask.id),
                        ],
                        storageClass: .cache,
                        root: cacheRoot,
                        safetyRoot: cacheRoot.removingLastComponent(),
                        retentionPolicy: .singleWorkingSet),
                    StorageDeclaration(
                        id: "native-builder-package-root-views",
                        owner: descriptor.id,
                        producers: Set(packageRootViewTasks.map { StorageProducer.task($0.id) }),
                        storageClass: .cache,
                        root: packageRootViewRoot,
                        safetyRoot: packageRootViewRoot.removingLastComponent(),
                        retentionPolicy: .singleWorkingSet),
                    StorageDeclaration(
                        id: "native-builder-ccache",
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
        let execution: OCIExecution

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: OCIExecutionActionIdentity(execution))
        }
    }

    static let kind: ActionKind = "native.assemble-swiftpm-overlay"

    private let execution: OCIExecution
    private let pipeline: OCIExecutionPipeline
    private let outputRoot: FilePath
    private let pinnedSources: [(source: FilePath, revision: String)]

    var identity: Identity { Identity(execution: execution) }
    var requirements: ActionRequirements { pipeline.requirements }

    init(
        image: ArtifactReference,
        sourceMounts: [OCIMount],
        products: FilePath,
        outputRoot: FilePath,
        assemblyScript: FilePath,
        swiftPMSource: FilePath,
        swiftBuildSource: FilePath,
        inputs: SwiftPMOverlayInputManifest,
        swiftCompilerIdentity: String,
        identityPathMap: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.outputRoot = outputRoot
        pinnedSources = [
            (swiftPMSource, inputs.swiftPackageManagerRevision),
            (swiftBuildSource, inputs.swiftBuildRevision),
        ]
        let entrypoint = OCIMountedEntrypoint(
            image: image,
            executable: assemblyScript,
            containerDirectory: "/collider-entrypoints/swiftpm-overlay")
        execution = OCIExecution(
            executionPlatform: .linuxBuild,
            artifactTarget: .linuxBuild,
            imageID: image.path,
            hostname: "nucleus-swiftpm-overlay-artifact",
            workingDirectory: identityPathMap.executionPath(swiftPMSource),
            hostWorkingDirectory: swiftPMSource,
            mounts: sourceMounts + [
                OCIMount(
                    source: products,
                    target: identityPathMap.executionPath(products),
                    access: .readOnly),
                OCIMount(
                    boundedExport: outputRoot,
                    target: identityPathMap.executionPath(outputRoot)),
                entrypoint.mount,
            ],
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: .build,
            containerEnvironment: [
                "HOME": "/home/nucleus-build",
                "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux",
                "NUCLEUS_SWIFTPM_OVERLAY_OUTPUT": identityPathMap.executionPath(outputRoot),
                "NUCLEUS_SWIFTPM_OVERLAY_PRODUCTS": identityPathMap.executionPath(products),
                "NUCLEUS_SWIFTPM_REVISION": inputs.swiftPackageManagerRevision,
                "NUCLEUS_SWIFTBUILD_REVISION": inputs.swiftBuildRevision,
                "NUCLEUS_SWIFT_COMPILER_IDENTITY": swiftCompilerIdentity,
                "SOURCE_DATE_EPOCH": String(inputs.sourceDateEpoch),
            ],
            imageEntrypointOverride: entrypoint.containerPath,
            command: ["assemble"],
            environment: environment,
            output: .logged)
        pipeline = try OCIExecutionPipeline([execution])
    }

    func execute(in context: ActionContext) async throws {
        for pinned in pinnedSources {
            try await verify(pinned.source, isAt: pinned.revision, in: context)
        }
        try context.files.createDirectory(outputRoot)
        try await context.containers.run(execution)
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
