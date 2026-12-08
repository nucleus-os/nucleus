import ColliderCore
import Foundation
import NativeBuilderColliderRecipe
import SystemPackage

package enum CoreEntrypoints {
    package static let androidBuild = ComponentEntrypointID(rawValue: "android.build")
    package static let androidNative = ComponentEntrypointID(rawValue: "android.native")
    package static let androidVerify = ComponentEntrypointID(rawValue: "android.verify")
    package static let sdkConsumer = ComponentEntrypointID(rawValue: "sdk.consumer")
    package static let sdkExport = ComponentEntrypointID(rawValue: "sdk.build")
    /// What protected main publishes: the release bundle `collider package
    /// sdk` copies out of the build store.
    package static let sdkRelease = ComponentEntrypointID(rawValue: "sdk.release")
    /// The DocC site of the SDK's supported surface, as the release carries it.
    package static let macSDKDocs = ComponentEntrypointID(rawValue: "sdk.docs")
}

package enum CoreTaskIDs {
    package static let gnDownload = TaskID(rawValue: "core.gn-download")
    package static let gnInstall = TaskID(rawValue: "core.gn-install")
    package static let sources = TaskID(rawValue: "core.sources")
    package static let skiaSourceView = TaskID(rawValue: "core.skia-source-view")
    package static let sdkRelease = TaskID(rawValue: "sdk.release")
    package static let macOSSDKDocs = TaskID(rawValue: "sdk.docs.macos-arm64")
    package static let androidNativeSDK = TaskID(rawValue: "core.native-sdk.android-arm64")
    package static let androidSkia = TaskID(rawValue: "core.skia.android-arm64")
    package static let androidHostBuild = TaskID(rawValue: "core.android-host.build")
    package static let validateAndroidHost = TaskID(
        rawValue: "core.android-host.validate")
    package static let androidBuild = TaskID(rawValue: "core.android.build")
    package static let macOSTest = TaskID(rawValue: "core.test.macos-arm64")
    package static let macOSGNDownload = TaskID(rawValue: "core.gn-download.macos-arm64")
    package static let macOSGNInstall = TaskID(rawValue: "core.gn-install.macos-arm64")
    package static let macOSNinjaDownload = TaskID(rawValue: "core.ninja-download.macos-arm64")
    package static let macOSNinjaInstall = TaskID(rawValue: "core.ninja-install.macos-arm64")
    package static let macOSSkia = TaskID(rawValue: "core.skia.macos-arm64")
    package static let macOSNativeSDK = TaskID(rawValue: "core.native-sdk.macos-arm64")

    package static func skia(_ target: NativeLinuxTarget) -> TaskID {
        TaskID(rawValue: "core.skia.\(target.identifier)")
    }

    package static func nativeSDK(_ target: NativeLinuxTarget) -> TaskID {
        TaskID(rawValue: "core.native-sdk.\(target.identifier)")
    }
}

public enum CoreColliderRecipe: ColliderComponent {
    package struct ComponentArtifacts: Sendable {
        package let component: ComponentDefinition
        package let skiaExternalSources: ArtifactReference
        package let linuxICULibraries: [NativeLinuxTarget: ArtifactReference]
        package let nativeSDKs: [NativeLinuxTarget: ArtifactReferenceSet]
    }

    package struct SkiaSourceArtifacts: Sendable {
        package let tasks: [TaskDeclaration]
        /// Where the DEPS checkouts are materialized, mirroring the paths
        /// Skia's own build names them by.
        package let materializationRoot: FilePath
        /// What DEPS names, so a consumer attaches exactly those paths.
        package let dependencies: [SkiaGitDependency]
        package let externalSources: ArtifactReference
        /// Skia's source root as the Linux and Android containers read it.
        package let sourceView: ArtifactReference
        package let sourceViewPath: FilePath
        package let gn: ExecutableReference
    }

    package struct SkiaBuildArtifacts: Sendable {
        package let task: TaskDeclaration
        package let buildDirectory: ArtifactReference
        package let icuLibrary: ArtifactReference
    }

    package struct NativeSDKArtifacts: Sendable {
        package let task: TaskDeclaration
        package let outputs: ArtifactReferenceSet
    }

    package struct AndroidHostArtifacts: Sendable {
        package let task: TaskDeclaration
        package let library: ArtifactReference
        package let swiftJavaLibrary: ArtifactReference
        package let generatedJava: ArtifactReference
    }

    package struct AndroidHostValidationArtifacts: Sendable {
        package let task: TaskDeclaration
        package let ordering: TaskOrderingReference
    }

    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "core"),
        canonicalName: "core",
        directoryName: "core")

    public static func makeComponent(
        in context: RecipeContext
    ) throws -> ComponentDefinition {
        try prepare(in: context).component
    }

    package static func prepare(
        in context: RecipeContext
    ) throws -> ComponentArtifacts {
        let native = try context.configuration(
            NativeBuilderGraphConfiguration.self,
            for: NativeBuilderColliderRecipe.descriptor.id)
        let root = context.componentRoot(descriptor)
        let skiaInputRoot = context.cacheRoot.appending("inputs/skia")
        let skiaSourceRoot = skiaMaterializationRoot(cacheRoot: context.cacheRoot)
        let sources = try prepareSkiaDependencies(
            root: root,
            downloadRoot: skiaInputRoot,
            materializationRoot: skiaSourceRoot,
            environment: context.environment,
            builder: native.builder.base)
        var tasks = sources.tasks
        var roots: Set<TaskID> = []
        var linuxICULibraries: [NativeLinuxTarget: ArtifactReference] = [:]
        var nativeSDKs: [NativeLinuxTarget: ArtifactReferenceSet] = [:]
        var linuxSkia: [NativeLinuxTarget: ArtifactReference] = [:]
        for architecture in NativeLinuxTarget.builtArchitectures {
            let target = NativeLinuxTarget(architecture: architecture)
            let sdkRoot = native.nativeSDK(for: target)
            let skia = try buildSkiaLinux(
                root: root,
                sdkRoot: sdkRoot,
                environment: context.environment,
                target: target,
                sources: sources,
                builder: native.builder)
            let sdk = try publishLinuxRenderSDK(
                root: root,
                executionPath: context.executionPath,
                sdkRoot: sdkRoot,
                target: target,
                skia: skia.buildDirectory)
            tasks += [skia.task, sdk.task]
            roots.insert(sdk.task.id)
            linuxICULibraries[target] = skia.icuLibrary
            linuxSkia[target] = skia.buildDirectory
            nativeSDKs[target] = sdk.outputs
        }
        let androidToolchain = try AndroidToolchainVersions.load(
            workspaceRoot: context.repositoryRoot)
        let ndk = try androidToolchain.ndkRoot(
            environment: context.environment,
            validate: false,
            fallbackHome: context.cacheRoot.appending("unconfigured-home"))
        let androidSDKRoot = native.nativeSDKRoot.appending("android-arm64")
        let androidSkia = try buildSkiaAndroid(
            root: root,
            sdkRoot: androidSDKRoot,
            minimumAndroidAPI: androidToolchain.minimumSDK,
            environment: context.environment,
            sources: sources,
            builder: native.builder)
        let androidNativeSDK = try publishAndroidRenderSDK(
            root: root,
            executionPath: context.executionPath,
            sdkRoot: androidSDKRoot,
            skia: androidSkia.buildDirectory)
        let androidSwiftPM = try context.swiftPM(
            .androidARM64(apiLevel: androidToolchain.minimumSDK))
        let androidHost = try buildAndroidHost(
            root: root,
            environment: context.environment,
            swiftPM: androidSwiftPM,
            nativeSDK: androidNativeSDK.outputs)
        let androidValidation = try validateAndroidHost(
            root: root,
            library: androidHost.library,
            ndk: ndk,
            environment: context.environment)
        let androidBuild = try buildAndroidProject(
            root: root,
            buildRoot: context.buildRoot,
            environment: context.environment,
            validation: androidValidation.ordering,
            host: androidHost,
            ndk: ndk)
        let macOSSDKRoot = native.nativeSDKRoot.appending(macOSNativeSDKName)
        let macOSTools = try installMacOSBuildTools(downloadRoot: skiaInputRoot)
        let macOSSkia = try buildSkiaMacOS(
            root: root,
            sdkRoot: macOSSDKRoot,
            buildDirectory: context.buildRoot.appending("core/skia-macos-arm64"),
            environment: context.environment,
            sources: sources,
            tools: macOSTools)
        let macOSNativeSDK = try publishMacOSRenderSDK(
            root: root,
            sdkRoot: macOSSDKRoot,
            skia: macOSSkia.buildDirectory)
        let macOSSwiftPM = try context.swiftPM(.macOSARM64)
        let macOSTest = testMacOS(
            swiftPM: macOSSwiftPM,
            environment: context.environment,
            nativeSDK: macOSNativeSDK.outputs)
        var sdkArchive = TaskBuilder(
            id: TaskID(rawValue: "sdk.archive.macos-arm64"), component: descriptor.id)
        sdkArchive.consume(macOSSkia.buildDirectory)
        sdkArchive.consume(sources.externalSources)
        let archivePath = context.buildRoot.appending("sdk/macos-arm64/libNucleusSkia.a")
        let _: ArtifactReference = try sdkArchive.output(
            "archive", path: archivePath, validation: .regularFile)
        let frameworkPath = archivePath.removingLastComponent().appending("NucleusSkia.xcframework")
        let framework: ArtifactReference = try sdkArchive.output(
            "xcframework", path: frameworkPath, validation: .nonEmptyDirectory)
        let zipPath = frameworkPath.removingLastComponent().appending("NucleusSkia.xcframework.zip")
        let checksumPath = zipPath.removingLastComponent().appending(
            "NucleusSkia.xcframework.zip.sha256")
        let zip: ArtifactReference = try sdkArchive.output(
            "zip", path: zipPath, validation: .regularFile)
        let checksum: ArtifactReference = try sdkArchive.output(
            "checksum", path: checksumPath, validation: .regularFile)
        let packageRoot = macOSSwiftPM.context.packageRoot
        let skiaHeaderRoots = [
            packageRoot.appending("core/third-party/skia"), sources.materializationRoot,
        ]
        let graphiteBridge = packageRoot.appending("core/swift/Sources/NucleusSkiaGraphite/cxx")
        let textBridge = packageRoot.appending("core/render-cxx/skia")
        let sdkArchiveTask = sdkArchive.build(
            inputs: [skiaHeaderRoots[0], graphiteBridge, textBridge].map { .sourceCheckout($0) },
            locks: [.checkout("core-sdk")],
            action: try AnyColliderAction(
                AssembleMacOSSkiaArchiveAction(
                    source: macOSSkia.buildDirectory.path,
                    destination: archivePath,
                    framework: frameworkPath, zip: zipPath, checksum: checksumPath,
                    headerRoots: skiaHeaderRoots,
                    bridgeSources: [
                        graphiteBridge.appending("Graphite.cpp"),
                        textBridge.appending("TextRegistry.cpp"),
                        textBridge.appending("skia_text_backend.cpp"),
                    ],
                    archives: skiaArchives(for: .macOS))))
        let sdkClosure = try SDKSourceClosure(graph: macOSSwiftPM.sourceGraph)
        let linuxSkiaBundle = try LinuxSkiaSDKBundle(
            component: descriptor.id,
            root: context.buildRoot.appending("sdk/linux"),
            skia: linuxSkia,
            externalSources: sources.externalSources,
            headerRoots: (skiaHeaderRoots[0], skiaHeaderRoots[1]),
            bridgeSources: [
                graphiteBridge.appending("Graphite.cpp"),
                textBridge.appending("TextRegistry.cpp"),
                textBridge.appending("skia_text_backend.cpp"),
            ],
            builder: native.builder,
            lock: .checkout("core-sdk"))
        // The SDK's documentation and consumer build with the host's Xcode,
        // which planning identifies through the `/usr/bin` shim.
        let hostSwift = ArtifactInput.tool(.path("/usr/bin/swift"))
        let sdkTree = SDKPackageTree(
            sources: sdkClosure.targets.map {
                SDKPackageTree.Source(name: $0.name, path: $0.path)
            },
            tracyHeaders: macOSSwiftPM.context.packageRoot.appending(
                "swift-tracy/third-party/tracy/public"),
            packageFiles: macOSSwiftPM.context.packageRoot.appending("sdk-package"),
            resolved: macOSSwiftPM.context.packageRoot.appending("Package.resolved"),
            packages: sdkClosure.packageDependencies)
        let snapshotPath = archivePath.removingLastComponent().appending("snapshot")
        var sdkSnapshot = TaskBuilder(
            id: TaskID(rawValue: "sdk.export"), component: descriptor.id)
        sdkSnapshot.consume(framework)
        sdkSnapshot.consume(linuxSkiaBundle.bundle)
        let snapshot: ArtifactReference = try sdkSnapshot.output(
            "snapshot", path: snapshotPath, validation: .nonEmptyDirectory)
        let sdkSnapshotTask = sdkSnapshot.build(
            inputs: sdkTree.artifactInputs,
            locks: [.checkout("core-sdk")],
            action: try AnyColliderAction(
                PublishSDKSnapshotAction(
                    tree: sdkTree, targetDeclarations: sdkClosure.targetDeclarations,
                    framework: framework.path,
                    linuxBundle: linuxSkiaBundle.bundle.path, output: snapshotPath)))
        let docsWorkspace = context.buildRoot.appending("sdk/docs-macos-arm64")
        var sdkDocs = TaskBuilder(id: CoreTaskIDs.macOSSDKDocs, component: descriptor.id)
        sdkDocs.consume(snapshot)
        let docsAction = BuildMacOSSDKDocsAction(
            snapshot: snapshot.path, sources: sdkTree.sources,
            productTargets: sdkClosure.productTargets, dependencies: sdkClosure.macOSDependencies,
            workspace: docsWorkspace)
        let docs: ArtifactReference = try sdkDocs.output(
            "workspace", path: docsWorkspace, validation: .nonEmptyDirectory)
        let sdkDocsTask = sdkDocs.build(
            inputs: sdkTree.artifactInputs + [hostSwift],
            locks: [.checkout("core-sdk")],
            action: try AnyColliderAction(docsAction))
        let releasePath = archivePath.removingLastComponent().appending("release")
        var sdkRelease = TaskBuilder(
            id: CoreTaskIDs.sdkRelease, component: descriptor.id)
        sdkRelease.consume(zip)
        sdkRelease.consume(checksum)
        sdkRelease.consume(linuxSkiaBundle.zip)
        sdkRelease.consume(linuxSkiaBundle.checksum)
        sdkRelease.consume(docs)
        let _: ArtifactReference = try sdkRelease.output(
            "release", path: releasePath, validation: .nonEmptyDirectory)
        let sdkReleaseTask = sdkRelease.build(
            inputs: sdkTree.artifactInputs,
            locks: [.checkout("core-sdk")],
            action: try AnyColliderAction(
                AssembleSDKReleaseAction(
                    tree: sdkTree, targetDeclarations: sdkClosure.targetDeclarations,
                    binaries: [
                        .init(
                            name: "NucleusSkia", zip: zip.path, checksum: checksum.path),
                        .init(
                            name: LinuxSkiaSDKBundle.name, zip: linuxSkiaBundle.zip.path,
                            checksum: linuxSkiaBundle.checksum.path),
                    ],
                    docs: docsAction.archive, output: releasePath)))
        let consumerFixture = packageRoot.appending("integration-tests/sdk-consumer")
        let consumerWorkspace = context.buildRoot.appending("sdk/consumer-macos-arm64")
        var sdkConsumer = TaskBuilder(
            id: TaskID(rawValue: "sdk.consumer.macos-arm64"), component: descriptor.id)
        sdkConsumer.consume(snapshot)
        let _: ArtifactReference = try sdkConsumer.output(
            "workspace", path: consumerWorkspace, validation: .nonEmptyDirectory)
        // The consumer builds and runs on the host, so the host toolchain and
        // operating system are what it reads besides the snapshot and itself.
        let sdkConsumerTask = sdkConsumer.build(
            inputs: [
                .sourceCheckout(consumerFixture), hostSwift,
                .string(
                    name: "host-operating-system",
                    value: ProcessInfo.processInfo.operatingSystemVersionString),
            ],
            locks: [.checkout("core-sdk")],
            action: try AnyColliderAction(
                BuildMacOSSDKConsumerAction(
                    fixture: consumerFixture, snapshot: snapshot.path, workspace: consumerWorkspace)
            ))
        let linuxConsumer = try LinuxSDKConsumer(
            component: descriptor.id,
            fixture: consumerFixture,
            snapshot: snapshot,
            workspace: context.buildRoot.appending("sdk/consumer-linux"),
            builder: native.builder,
            lock: .checkout("core-sdk"))
        tasks +=
            macOSTools.tasks + linuxSkiaBundle.tasks + linuxConsumer.tasks + [
                androidSkia.task, androidNativeSDK.task, androidHost.task,
                androidValidation.task, androidBuild, macOSSkia.task, macOSNativeSDK.task,
                macOSTest, sdkArchiveTask, sdkSnapshotTask, sdkDocsTask,
                sdkReleaseTask, sdkConsumerTask,
            ]
        func producers(_ matches: (String) -> Bool) -> Set<StorageProducer> {
            Set(tasks.compactMap { matches($0.id.rawValue) ? .task($0.id) : nil })
        }
        var storage: [StorageDeclaration] = [
            StorageDeclaration(
                id: "core-sdk-export",
                owner: descriptor.id,
                producers: Set(
                    ([
                        sdkArchiveTask, sdkSnapshotTask, sdkDocsTask, sdkReleaseTask,
                        sdkConsumerTask,
                    ]
                        + linuxSkiaBundle.tasks + linuxConsumer.tasks).map { .task($0.id) }),
                storageClass: .published,
                root: context.buildRoot.appending("sdk"),
                safetyRoot: context.buildRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "core-skia-source-materialization",
                owner: descriptor.id,
                producers: producers { $0 == CoreTaskIDs.sources.rawValue },
                storageClass: .source,
                root: skiaSourceRoot,
                safetyRoot: skiaSourceRoot.removingLastComponent(),
                retentionPolicy: .protected,
                residency: .resident(
                    reason: "forty-eight pinned checkouts fetched from as many "
                        + "remotes, which a collection would make a build "
                        + "re-fetch rather than re-derive")),
            StorageDeclaration(
                id: "core-android-gradle",
                owner: descriptor.id,
                producers: producers { $0 == "core.android.build" },
                storageClass: .incremental,
                root: context.buildRoot.appending("core/android-gradle"),
                safetyRoot: context.buildRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "core-skia-inputs",
                owner: descriptor.id,
                producers: producers {
                    $0 == CoreTaskIDs.gnDownload.rawValue
                        || $0 == CoreTaskIDs.gnInstall.rawValue
                        || $0 == CoreTaskIDs.macOSGNDownload.rawValue
                        || $0 == CoreTaskIDs.macOSGNInstall.rawValue
                        || $0 == CoreTaskIDs.macOSNinjaDownload.rawValue
                        || $0 == CoreTaskIDs.macOSNinjaInstall.rawValue
                        || $0 == CoreTaskIDs.skiaSourceView.rawValue
                },
                storageClass: .cache,
                root: skiaInputRoot,
                safetyRoot: skiaInputRoot.removingLastComponent(),
                retentionPolicy: .singleWorkingSet),
        ]
        for architecture in NativeLinuxTarget.builtArchitectures {
            let target = NativeLinuxTarget(architecture: architecture)
            let sdkRoot = native.nativeSDK(for: target)
            storage.append(
                StorageDeclaration(
                    id: "core-render-sdk-\(target.identifier)",
                    owner: descriptor.id,
                    producers: producers {
                        $0 == CoreTaskIDs.skia(target).rawValue
                            || $0 == CoreTaskIDs.nativeSDK(target).rawValue
                    },
                    storageClass: .published,
                    root: sdkRoot.appending("render"),
                    safetyRoot: sdkRoot,
                    retentionPolicy: .singleWorkingSet))
        }
        storage.append(
            StorageDeclaration(
                id: "core-render-sdk-android-arm64",
                owner: descriptor.id,
                producers: [
                    .task(CoreTaskIDs.androidSkia),
                    .task(CoreTaskIDs.androidNativeSDK),
                ],
                storageClass: .published,
                root: androidSDKRoot.appending("render"),
                safetyRoot: androidSDKRoot,
                retentionPolicy: .singleWorkingSet))
        storage += [
            StorageDeclaration(
                id: "core-skia-intermediates-macos-arm64",
                owner: descriptor.id,
                producers: [.task(CoreTaskIDs.macOSSkia)],
                storageClass: .incremental,
                root: context.buildRoot.appending("core/skia-macos-arm64"),
                safetyRoot: context.buildRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "core-render-sdk-macos-arm64",
                owner: descriptor.id,
                producers: [
                    .task(CoreTaskIDs.macOSSkia),
                    .task(CoreTaskIDs.macOSNativeSDK),
                ],
                storageClass: .published,
                root: macOSSDKRoot.appending("render"),
                safetyRoot: macOSSDKRoot,
                retentionPolicy: .singleWorkingSet),
        ]
        let component = try ComponentDefinition(
            descriptor: descriptor,
            tasks: tasks,
            entrypoints: [
                ComponentEntrypoint(id: .bootstrap, roots: roots),
                ComponentEntrypoint(
                    id: CoreEntrypoints.androidBuild,
                    roots: [androidBuild.id]),
                ComponentEntrypoint(
                    id: CoreEntrypoints.androidNative,
                    roots: [androidValidation.task.id]),
                ComponentEntrypoint(
                    id: CoreEntrypoints.androidVerify,
                    roots: [androidBuild.id]),
                ComponentEntrypoint(id: .testDefault, roots: [macOSTest.id]),
                ComponentEntrypoint(
                    id: CoreEntrypoints.sdkConsumer,
                    roots: Set([sdkConsumerTask.id] + linuxConsumer.tasks.map(\.id))),
                ComponentEntrypoint(id: CoreEntrypoints.sdkExport, roots: [sdkSnapshotTask.id]),
                ComponentEntrypoint(id: CoreEntrypoints.sdkRelease, roots: [sdkReleaseTask.id]),
                ComponentEntrypoint(id: CoreEntrypoints.macSDKDocs, roots: [sdkDocsTask.id]),
            ],
            storage: storage)
        return ComponentArtifacts(
            component: component,
            skiaExternalSources: sources.externalSources,
            linuxICULibraries: linuxICULibraries,
            nativeSDKs: nativeSDKs)
    }

    /// The native SDK directory name of the macOS host target, beside the
    /// Linux and Android target roots.
    package static let macOSNativeSDKName = "macos-arm64"

    /// The portable core's test bundles on the macOS host.
    ///
    /// The core closure and the Skia Graphite and UI suites build natively with
    /// the Xcode toolchain against the Metal render SDK this graph publishes.
    /// The rest of the package (Wayland, Vulkan) does not build for Darwin,
    /// which is why the run names its bundles rather than testing the package.
    package static let macOSTestProducts = [
        "NucleusAppTests", "NucleusDiagnosticsTests", "NucleusMacHostTests",
        "NucleusRenderHostTests", "NucleusRenderModelTests", "NucleusRendererMetalTests",
        "NucleusRendererTests", "NucleusRuntimeGraphTests", "NucleusSkiaGraphiteTests",
        "NucleusUIEmbedderTests", "NucleusUITests", "NucleusUmbrellaTests",
        "EngineGPUMetalTests", "EngineGPUTests", "EngineShaderTypesTests", "EngineShadersTests",
    ]

    package static func testMacOS(
        swiftPM: SwiftPMInvocation,
        environment: [String: String],
        nativeSDK: ArtifactReferenceSet
    ) -> TaskDeclaration {
        let options = SwiftTestOptions(scope: .product)
        let requirements = macOSTestProducts.map {
            swiftPM.testProduct(
                package: "nucleus",
                testProduct: $0,
                packageRoot: swiftPM.context.packageRoot,
                environment: environment,
                compilationArtifacts: nativeSDK,
                options: options)
        }
        var builder = TaskBuilder(id: CoreTaskIDs.macOSTest, component: descriptor.id)
        builder.consume(nativeSDK)
        return builder.build(
            swiftTests: requirements,
            inputs: [swiftPM.identityInput],
            postconditions: [swiftPM.testing.postcondition])
    }

    package struct MacOSBuildTools: Sendable {
        package let tasks: [TaskDeclaration]
        package let gn: ExecutableReference
        package let ninja: ExecutableReference
    }

    /// GN and ninja for the macOS host. GN is pinned to the revision the Linux
    /// builder runs and ninja to an upstream release, because the build
    /// identity's environment carries no package-manager tools.
    ///
    /// The Linux executables are extracted inside the builder image because
    /// only a container runs them. These run on the host, so the host unpacks
    /// them.
    package static func installMacOSBuildTools(
        downloadRoot: FilePath
    ) throws -> MacOSBuildTools {
        let gn = try installMacOSTool(
            "gn",
            url:
                "https://chrome-infra-packages.appspot.com/dl/gn/gn/mac-arm64/+/git_revision:b2afae122eeb6ce09c52d63f67dc53fc517dbdc8",
            sha256: "cbb260f2cf999f7d74da96b3828a061299c6337354dd6db642e778828576025c",
            permittedRedirectOrigins: [
                "https://chrome-infra-packages.appspot.com",
                "https://storage.googleapis.com",
            ],
            acceptedMediaTypes: ["application/octet-stream"],
            downloadTask: CoreTaskIDs.macOSGNDownload,
            installTask: CoreTaskIDs.macOSGNInstall,
            downloadRoot: downloadRoot)
        let ninja = try installMacOSTool(
            "ninja",
            url: "https://github.com/ninja-build/ninja/releases/download/v1.13.1/ninja-mac.zip",
            sha256: "da7797794153629aca5570ef7c813342d0be214ba84632af886856e8f0063dd9",
            permittedRedirectOrigins: [
                "https://github.com",
                "https://objects.githubusercontent.com",
                "https://release-assets.githubusercontent.com",
            ],
            acceptedMediaTypes: ["application/octet-stream", "application/zip"],
            downloadTask: CoreTaskIDs.macOSNinjaDownload,
            installTask: CoreTaskIDs.macOSNinjaInstall,
            downloadRoot: downloadRoot)
        return MacOSBuildTools(
            tasks: gn.tasks + ninja.tasks, gn: gn.executable, ninja: ninja.executable)
    }

    /// Downloads a pinned zip holding one executable named `name` and unpacks
    /// it for host execution.
    private static func installMacOSTool(
        _ name: String,
        url: String,
        sha256: String,
        permittedRedirectOrigins: Set<String>,
        acceptedMediaTypes: Set<String>,
        downloadTask: TaskID,
        installTask: TaskID,
        downloadRoot: FilePath
    ) throws -> (tasks: [TaskDeclaration], executable: ExecutableReference) {
        let archivePath = downloadRoot.appending("\(name)-mac-arm64.zip")
        guard let url = URL(string: url), let digest = ArtifactDigest(sha256Hex: sha256)
        else {
            preconditionFailure("the pinned macOS arm64 \(name) artifact is invalid")
        }
        let specification = try DownloadSpec(
            url: url,
            permittedRedirectOrigins: permittedRedirectOrigins,
            expectedDigest: digest,
            maximumResponseSize: 16 * 1_024 * 1_024,
            acceptedMediaTypes: acceptedMediaTypes)
        var downloadBuilder = TaskBuilder(id: downloadTask, component: descriptor.id)
        let archive: ArtifactReference = try downloadBuilder.output(
            "archive",
            path: archivePath,
            validation: .regularFile)
        let download = downloadBuilder.build(
            locks: [.checkout("core-sources")],
            action:
                try AnyColliderAction(
                    DownloadSkiaGNAction(
                        specification: specification,
                        destination: archivePath)))

        var installBuilder = TaskBuilder(id: installTask, component: descriptor.id)
        installBuilder.consume(archive)
        let path = downloadRoot.appending("\(name)-macos-arm64/\(name)")
        let executable: ExecutableReference = try installBuilder.executableOutput(
            OutputSlotID(rawValue: name),
            path: path)
        let install = installBuilder.build(
            locks: [.checkout("core-sources")],
            action:
                try AnyColliderAction(
                    ExtractHostToolAction(archive: archivePath, executable: path)))
        return ([download, install], executable)
    }

    /// Skia for the macOS host: Graphite on Metal, CoreText fonts, compiled by
    /// the Xcode toolchain. It runs on the host rather than in a container
    /// because the products link into host executables.
    package static func buildSkiaMacOS(
        root: FilePath,
        sdkRoot: FilePath,
        buildDirectory: FilePath,
        environment: [String: String],
        sources: SkiaSourceArtifacts,
        tools: MacOSBuildTools
    ) throws -> SkiaBuildArtifacts {
        let exportDirectory = sdkRoot.appending("render/lib/skia-graphite")
        let archives = skiaArchives(for: .macOS)
        let gnArguments = macOSGNArguments
        var task = TaskBuilder(id: CoreTaskIDs.macOSSkia, component: descriptor.id)
        task.consume(sources.externalSources)
        task.consume(tools.gn)
        task.consume(tools.ninja)
        let directory: ArtifactReference = try task.output(
            "archives",
            path: exportDirectory,
            validation: .nonEmptyDirectory)
        let icuLibrary: ArtifactReference = try task.output(
            "libicu.a",
            path: exportDirectory.appending("libicu.a"),
            validation: .regularFile)
        for archive in archives where archive != "libicu.a" {
            let _: ArtifactReference = try task.output(
                OutputSlotID(rawValue: archive),
                path: exportDirectory.appending(archive),
                validation: .regularFile)
        }
        let declaration = task.build(
            inputs: [
                .sourceCheckout(root.appending("third-party/skia")),
                .string(
                    name: "gn-arguments",
                    value: gnArguments.joined(separator: "\u{0}")),
            ],
            locks: [.checkout(CoreTaskIDs.macOSSkia.rawValue)],
            action:
                try AnyColliderAction(
                    RunHostSkiaBuildAction(
                        skia: root.appending("third-party/skia"),
                        materializationRoot: sources.materializationRoot,
                        buildDirectory: buildDirectory,
                        exportDirectory: exportDirectory,
                        gn: tools.gn,
                        ninja: tools.ninja,
                        gnArguments: gnArguments,
                        archives: archives,
                        environment: environment)))
        return SkiaBuildArtifacts(
            task: declaration,
            buildDirectory: directory,
            icuLibrary: icuLibrary)
    }

    /// The macOS render SDK. Its include links name this host's checkout,
    /// because the host compilation reading them is the one that resolves them.
    package static func publishMacOSRenderSDK(
        root: FilePath,
        sdkRoot: FilePath,
        skia: ArtifactReference
    ) throws -> NativeSDKArtifacts {
        let sdk = sdkRoot.appending("render")
        let links: [(String, String)] = renderSDKCheckoutLinks(
            root: root,
            sdkRoot: sdkRoot
        ).map {
            (String($0.link.string.dropFirst(sdk.string.count + 1)), $0.checkout.string)
        }
        var builder = TaskBuilder(
            id: CoreTaskIDs.macOSNativeSDK,
            component: descriptor.id)
        builder.consume(skia)
        var outputs = ArtifactReferenceSet(skia)
        for (name, _) in links {
            let output: ArtifactReference = try builder.output(
                OutputSlotID(rawValue: name),
                path: sdk.appending(name),
                validation: .symlink)
            outputs.append(output)
        }
        let task = builder.build(
            inputs: links.map { .string(name: $0.0, value: $0.1) },
            locks: [.shared(sdkRoot.appending(".render.lock"))],
            action:
                try AnyColliderAction(
                    PublishRenderSDKAction(sdk: sdk, links: links)))
        return NativeSDKArtifacts(task: task, outputs: outputs)
    }

    /// Where Skia's DEPS checkouts are materialized.
    ///
    /// One definition, because two consumers outside this recipe name paths
    /// inside it and a second spelling is a second thing to keep true.
    package static func skiaMaterializationRoot(
        cacheRoot: FilePath
    ) -> FilePath {
        cacheRoot.appending("core/skia-sources")
    }

    package static func prepareSkiaDependencies(
        root: FilePath,
        downloadRoot: FilePath,
        materializationRoot: FilePath,
        environment: [String: String],
        builder: NativeOCIBaseConfiguration
    ) throws -> SkiaSourceArtifacts {
        let skia = root.appending("third-party/skia")
        let gnArchive = downloadRoot.appending("gn-linux-arm64.zip")
        let dependencies = try skiaGitDependencies(from: skia.appending("DEPS"))
        guard
            let gnURL = URL(
                string:
                    "https://chrome-infra-packages.appspot.com/dl/gn/gn/linux-arm64/+/git_revision:b2afae122eeb6ce09c52d63f67dc53fc517dbdc8"
            ),
            let gnDigest = ArtifactDigest(
                sha256Hex:
                    "376e1358ded109d955b8eb55ba2a7dec0e95ab1f8dfe0e18011e06eed78a011f")
        else {
            preconditionFailure("the pinned Linux arm64 GN artifact is invalid")
        }
        let gnDownload = try DownloadSpec(
            url: gnURL,
            permittedRedirectOrigins: [
                "https://chrome-infra-packages.appspot.com",
                "https://storage.googleapis.com",
            ],
            expectedDigest: gnDigest,
            maximumResponseSize: 16 * 1_024 * 1_024,
            acceptedMediaTypes: ["application/octet-stream"])
        var downloadBuilder = TaskBuilder(
            id: CoreTaskIDs.gnDownload,
            component: ComponentID(rawValue: "core"))
        let archive: ArtifactReference = try downloadBuilder.output(
            "archive",
            path: gnArchive,
            validation: .regularFile)
        let download = downloadBuilder.build(
            locks: [.checkout("core-sources")],
            action:
                try AnyColliderAction(
                    DownloadSkiaGNAction(
                        specification: gnDownload,
                        destination: gnArchive)))

        var sourceBuilder = TaskBuilder(
            id: CoreTaskIDs.sources,
            component: ComponentID(rawValue: "core"))
        let externalSources: ArtifactReference = try sourceBuilder.output(
            "external-sources",
            path: materializationRoot.appending("third_party/externals"),
            validation: .nonEmptyDirectory)
        let sources = sourceBuilder.build(
            // DEPS pins every dependency's revision, so it and the action's
            // dependency list name the materialized tree; the output's
            // validation catches a tree removed underneath the record.
            inputs: [
                .file(skia.appending("DEPS"))
            ],
            locks: [.checkout("core-sources")],
            action:
                try AnyColliderAction(
                    MaterializeSkiaDependenciesAction(
                        skia: skia,
                        destination: materializationRoot,
                        dependencies: dependencies,
                        environment: environment)))

        var installBuilder = TaskBuilder(
            id: CoreTaskIDs.gnInstall,
            component: ComponentID(rawValue: "core"))
        installBuilder.consume(archive)
        installBuilder.consume(builder.image)
        // GN is a build tool the checkout happens to name a location for, not
        // source. Installing it into the tree would have a build write the
        // source it is reading, which the executing identity is denied and
        // which no build may do.
        let gnExecutable = downloadRoot.appending("bin/gn")
        let gn: ExecutableReference = try installBuilder.executableOutput(
            "gn",
            path: gnExecutable)
        let install = installBuilder.build(
            locks: [.checkout("core-sources")],
            action:
                try AnyColliderAction(
                    InstallSkiaGNAction(
                        archive: gnArchive,
                        executable: gnExecutable,
                        builder: builder)))
        let sourceViewPath = downloadRoot.appending("container-source-view")
        var viewBuilder = TaskBuilder(
            id: CoreTaskIDs.skiaSourceView,
            component: ComponentID(rawValue: "core"))
        let sourceView: ArtifactReference = try viewBuilder.output(
            "source-view",
            path: sourceViewPath,
            validation: .nonEmptyDirectory)
        let view = viewBuilder.build(
            inputs: [.sourceCheckout(skia)],
            locks: [.checkout("core-sources")],
            action:
                try AnyColliderAction(
                    AssembleSkiaSourceViewAction(
                        skia: skia,
                        view: sourceViewPath,
                        dependencyRoots: skiaDependencyRoots(dependencies))))
        return SkiaSourceArtifacts(
            tasks: [download, sources, install, view],
            materializationRoot: materializationRoot,
            dependencies: dependencies,
            externalSources: externalSources,
            sourceView: sourceView,
            sourceViewPath: sourceViewPath,
            gn: gn)
    }

    package static func skiaGitDependencies(
        from deps: FilePath
    ) throws -> [SkiaGitDependency] {
        let source = try String(
            contentsOf: URL(fileURLWithPath: deps.string),
            encoding: .utf8)
        let expression =
            #/(?m)^  ["']([^"']+)["']\s*:\s*["'](https://[^"']+)@([0-9a-f]{40})["']\s*,?\s*$/#
        var paths: Set<String> = []
        let dependencies = source.matches(of: expression).map { match in
            return SkiaGitDependency(
                relativePath: String(match.1),
                remote: String(match.2),
                commit: String(match.3))
        }.sorted { $0.relativePath < $1.relativePath }
        guard !dependencies.isEmpty else {
            throw SkiaDependencyFailure.noGitDependencies(deps)
        }
        for dependency in dependencies {
            let path = FilePath(dependency.relativePath)
            guard !path.isAbsolute,
                !dependency.relativePath.split(separator: "/").contains(".."),
                paths.insert(dependency.relativePath).inserted
            else {
                throw SkiaDependencyFailure.invalidCheckout(
                    dependency.relativePath)
            }
        }
        return dependencies
    }

    package static func buildSkiaLinux(
        root: FilePath,
        sdkRoot: FilePath,
        environment: [String: String],
        target: NativeLinuxTarget,
        sources: SkiaSourceArtifacts,
        builder: NativeOCIConfiguration
    ) throws -> SkiaBuildArtifacts {
        try skiaTask(
            id: CoreTaskIDs.skia(target),
            root: root,
            environment: environment,
            exportDirectory: sdkRoot.appending("render/lib/skia-graphite"),
            gnArguments: linuxGNArguments(target),
            mode: "linux",
            artifactTarget: target.artifactTarget,
            containerEnvironment: targetEnvironment(target),
            sources: sources,
            builder: builder)
    }

    package static func buildSkiaAndroid(
        root: FilePath,
        sdkRoot: FilePath,
        minimumAndroidAPI: UInt32,
        environment: [String: String],
        sources: SkiaSourceArtifacts,
        builder: NativeOCIConfiguration
    ) throws -> SkiaBuildArtifacts {
        // The image's own NDK, named by the manifest that puts it there. This
        // was a literal, and an NDK bump moved the directory out from under it.
        let ndk = builder.base.androidNDKRoot
        let target = "aarch64-linux-android\(minimumAndroidAPI)"
        let sysroot = "\(ndk)/toolchains/llvm/prebuilt/linux-x86_64/sysroot"
        return try skiaTask(
            id: CoreTaskIDs.androidSkia,
            root: root,
            environment: environment,
            exportDirectory: sdkRoot.appending("render/lib/skia-graphite"),
            gnArguments: [
                #"target_os="android""#,
                #"target_cpu="arm64""#,
                #"ndk="\#(ndk)""#,
                "ndk_api=\(minimumAndroidAPI)",
                #"target_ar="/usr/bin/llvm-ar""#,
                #"target_cc="/usr/bin/clang --target=\#(target) --sysroot=\#(sysroot) -fno-addrsig""#,
                #"target_cxx="/usr/bin/clang++ --target=\#(target) --sysroot=\#(sysroot) -fno-addrsig""#,
                "skia_use_fontconfig=false",
            ] + commonGNArguments,
            mode: "android",
            artifactTarget: .androidARM64(apiLevel: minimumAndroidAPI),
            containerEnvironment: [:],
            sources: sources,
            builder: builder)
    }

    package static func buildAndroidHost(
        root: FilePath,
        environment: [String: String],
        swiftPM: SwiftPMInvocation,
        nativeSDK: ArtifactReferenceSet
    ) throws -> AndroidHostArtifacts {
        let package = root.appending("platform-android")
        let product = swiftPM.productsDirectory.appending(
            "libnucleus-android.so")
        let swiftJavaProduct = swiftPM.productsDirectory.appending(
            "libSwiftJava.so")
        let generatedJava = swiftPM.scratchPath.appending(
            "plugins/outputs/nucleus/NucleusAndroidJNI/destination/"
                + "JExtractSwiftPlugin/src/generated/java")
        var builder = TaskBuilder(
            id: CoreTaskIDs.androidHostBuild,
            component: ComponentID(rawValue: "core"))
        builder.consume(nativeSDK)
        let library: ArtifactReference = try builder.output(
            "android-library",
            path: product,
            validation: .regularFile)
        let swiftJavaLibrary: ArtifactReference = try builder.output(
            "swift-java-library",
            path: swiftJavaProduct,
            validation: .regularFile)
        let generatedJavaArtifact: ArtifactReference =
            try builder.output(
                "generated-java",
                path: generatedJava,
                validation: .nonEmptyDirectory)
        let task = builder.build(
            swiftProducts: [
                swiftPM.product(
                    package: "platform-android",
                    product: "nucleus-android",
                    packageRoot: package,
                    environment: environment,
                    compilationArtifacts: nativeSDK,
                    expectedOutputs: [
                        PathPostcondition(
                            path: product,
                            validation: .regularFile),
                        PathPostcondition(
                            path: swiftJavaProduct,
                            validation: .regularFile),
                        PathPostcondition(
                            path: generatedJava,
                            validation: .nonEmptyDirectory),
                    ])
            ],
            inputs: [
                .sourceCheckout(package.appending("c")),
                .sourceCheckout(package.appending("swift-core")),
                .sourceCheckout(package.appending("swift-jni")),
                swiftPM.identityInput,
            ],
            postconditions: [
                swiftPM.postcondition,
                PathPostcondition(
                    path: product,
                    validation: .regularFile),
                PathPostcondition(
                    path: swiftJavaProduct,
                    validation: .regularFile),
                PathPostcondition(
                    path: generatedJava,
                    validation: .nonEmptyDirectory),
            ],
            locks: [.checkout("core-android-host")])
        return AndroidHostArtifacts(
            task: task,
            library: library,
            swiftJavaLibrary: swiftJavaLibrary,
            generatedJava: generatedJavaArtifact)
    }

    package static func validateAndroidHost(
        root: FilePath,
        library: ArtifactReference,
        ndk: FilePath,
        environment: [String: String]
    ) throws -> AndroidHostValidationArtifacts {
        let hostLibrary = library.path
        let kotlinContract = root.appending(
            "android/nucleus/src/main/kotlin/dev/nucleus/android/"
                + "NucleusNative.kt")
        let readelf = androidNDKReadELFPath(ndk)
        var builder = TaskBuilder(
            id: CoreTaskIDs.validateAndroidHost,
            component: ComponentID(rawValue: "core"))
        builder.consume(library)
        let ordering = builder.ordering
        let task = builder.build(
            inputs: [.file(kotlinContract)],
            action:
                try AnyColliderAction(
                    ValidateAndroidHostAction(
                        library: hostLibrary,
                        kotlinContract: kotlinContract,
                        readelf: readelf,
                        minimumSwiftJavaThunkCount: 20,
                        environment: environment)))
        return AndroidHostValidationArtifacts(task: task, ordering: ordering)
    }

    package static func buildAndroidProject(
        root: FilePath,
        buildRoot: FilePath,
        environment: [String: String],
        validation: TaskOrderingReference,
        host: AndroidHostArtifacts,
        ndk: FilePath
    ) throws -> TaskDeclaration {
        let android = root.appending("android")
        let gradleRoot = buildRoot.appending("core/android-gradle")
        var builder = TaskBuilder(
            id: CoreTaskIDs.androidBuild,
            component: descriptor.id)
        builder.after(validation)
        builder.consume(host.library)
        builder.consume(host.swiftJavaLibrary)
        builder.consume(host.generatedJava)
        return builder.build(
            inputs: [
                .file(android.appending("settings.gradle.kts")),
                .file(android.appending("build.gradle.kts")),
                .file(android.appending("gradle/libs.versions.toml")),
                .sourceCheckout(android.appending("nucleus/src")),
                .sourceCheckout(android.appending("smoke-app/src")),
                .tool(.path(android.appending("gradlew"))),
            ],
            locks: [.checkout("core-android-gradle")],
            action:
                try AnyColliderAction(
                    VerifyAndroidProjectAction(
                        project: android,
                        buildRoot: gradleRoot,
                        ndk: ndk,
                        nucleusLibrary: host.library.path,
                        swiftJavaLibrary: host.swiftJavaLibrary.path,
                        generatedJava: host.generatedJava.path,
                        environment: environment)))
    }

    /// The render SDK include links for a checkout and staged SDK pair.
    ///
    /// One definition, used both to create the links and to work out which
    /// checkout directories a container following them has to be able to see.
    package static func renderSDKCheckoutLinks(
        root: FilePath,
        sdkRoot: FilePath
    ) -> [StagedSDKCheckoutLink] {
        let render = sdkRoot.appending("render")
        let skia = root.appending("third-party/skia")
        return [
            StagedSDKCheckoutLink(
                link: render.appending("include/skia"),
                checkout: skia,
                rootRelativeSubtrees: [
                    skia.appending("include"), skia.appending("src"),
                    skia.appending("modules"),
                ]),
            StagedSDKCheckoutLink(
                link: render.appending("include/skia-text"),
                checkout: root.appending("render-cxx/skia"),
                rootRelativeSubtrees: [root.appending("render-cxx/skia")]),
        ]
    }

    package static func publishAndroidRenderSDK(
        root: FilePath,
        executionPath: (FilePath) -> String,
        sdkRoot: FilePath,
        skia: ArtifactReference
    ) throws -> NativeSDKArtifacts {
        let sdk = sdkRoot.appending("render")
        let links: [(String, String)] = renderSDKCheckoutLinks(
            root: root,
            sdkRoot: sdkRoot
        ).map {
            (
                String($0.link.string.dropFirst(sdk.string.count + 1)),
                executionPath($0.checkout)
            )
        }
        var builder = TaskBuilder(
            id: CoreTaskIDs.androidNativeSDK,
            component: ComponentID(rawValue: "core"))
        builder.consume(skia)
        var outputs = ArtifactReferenceSet(skia)
        for (name, _) in links {
            let output: ArtifactReference = try builder.output(
                OutputSlotID(rawValue: name),
                path: sdk.appending(name),
                validation: .symlink)
            outputs.append(output)
        }
        let task = builder.build(
            inputs: links.map {
                .string(name: $0.0, value: $0.1)
            },
            locks: [
                .shared(sdkRoot.appending(".render.lock"))
            ],
            action:
                try AnyColliderAction(
                    PublishRenderSDKAction(sdk: sdk, links: links)))
        return NativeSDKArtifacts(task: task, outputs: outputs)
    }

    package static func publishLinuxRenderSDK(
        root: FilePath,
        executionPath: (FilePath) -> String,
        sdkRoot: FilePath,
        target: NativeLinuxTarget,
        skia: ArtifactReference
    ) throws -> NativeSDKArtifacts {
        let sdk = sdkRoot.appending("render")
        let links: [(String, String)] = renderSDKCheckoutLinks(
            root: root,
            sdkRoot: sdkRoot
        ).map {
            (
                String($0.link.string.dropFirst(sdk.string.count + 1)),
                executionPath($0.checkout)
            )
        }
        var builder = TaskBuilder(
            id: CoreTaskIDs.nativeSDK(target),
            component: ComponentID(rawValue: "core"))
        builder.consume(skia)
        var outputs = ArtifactReferenceSet(skia)
        for (name, _) in links {
            let output: ArtifactReference = try builder.output(
                OutputSlotID(rawValue: name),
                path: sdk.appending(name),
                validation: .symlink)
            outputs.append(output)
        }
        let task = builder.build(
            inputs: links.map {
                .string(name: $0.0, value: $0.1)
            },
            locks: [.shared(sdkRoot.appending(".render.lock"))],
            action:
                try AnyColliderAction(
                    PublishRenderSDKAction(sdk: sdk, links: links)))
        return NativeSDKArtifacts(task: task, outputs: outputs)
    }
}

private struct ValidateAndroidHostAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let library: FilePath
        let kotlinContract: FilePath
        let readelf: FilePath
        let minimumSwiftJavaThunkCount: UInt32

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: library)
            encoder.append(path: kotlinContract)
            encoder.append(path: readelf)
            encoder.append(UInt64(minimumSwiftJavaThunkCount))
        }
    }

    static let kind: ActionKind = "core.validate-android-host"

    let library: FilePath
    let kotlinContract: FilePath
    let readelf: FilePath
    let minimumSwiftJavaThunkCount: UInt32
    let environment: [String: String]

    var identity: Identity {
        Identity(
            library: library,
            kotlinContract: kotlinContract,
            readelf: readelf,
            minimumSwiftJavaThunkCount: minimumSwiftJavaThunkCount)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "llvm-readelf",
                    executable: .path(readelf),
                    role: .semantic)
            ],
            effects: [
                ActionEffect(.read, scope: .input(library)),
                ActionEffect(.read, scope: .input(kotlinContract)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        guard try context.files.metadata(for: library)?.type == .regular else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android host library is missing: \(library)")
        }
        guard try context.files.metadata(for: kotlinContract)?.type == .regular else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android Kotlin JNI contract is missing: \(kotlinContract)")
        }

        func inspect(_ arguments: [String]) async throws -> String {
            let result = try await context.commands.execute(
                CommandSpec(
                    executable: .path(readelf),
                    arguments: arguments + [library.string],
                    workingDirectory: library.removingLastComponent(),
                    environment: environment,
                    output: .captured(limit: 64 * 1_024 * 1_024)))
            guard result.succeeded else {
                throw result.executionFailure(reason: "Android host validation failed")
            }
            return result.standardOutput
        }

        let header = try await inspect(["-h"])
        let dynamic = try await inspect(["-d"])
        let symbols = try await inspect(["-Ws"])
        var failures: [String] = []
        func require(_ condition: Bool, _ description: String) {
            if !condition { failures.append(description) }
        }
        require(
            header.contains("Machine:") && header.contains("AArch64"),
            "ELF machine is not AArch64")
        for dependency in ["libandroid.so", "libvulkan.so", "libSwiftJava.so"] {
            require(
                dynamic.contains("[\(dependency)]"),
                "missing dynamic dependency \(dependency)")
        }
        require(!dynamic.contains("[libswiftCore.so]"), "must not link libswiftCore.so")
        require(symbols.contains("JNI_OnLoad"), "missing JNI_OnLoad export")
        require(
            symbols.range(
                of: #"\sFUNC\s+LOCAL\s+PROTECTED\s+\d+\s+swift_retain(?:\s|$)"#,
                options: .regularExpression) != nil,
            "missing static Swift runtime")

        let sourceBytes = try context.files.read(kotlinContract)
        guard let source = String(bytes: sourceBytes, encoding: .utf8) else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android Kotlin JNI contract is not UTF-8")
        }
        let functions = source.matches(of: /external\s+fun\s+([A-Za-z0-9_]+)/)
            .map { String($0.1) }
        require(!functions.isEmpty, "Kotlin contract declares no external functions")
        for function in functions {
            require(
                symbols.contains("Java_dev_nucleus_android_NucleusNative_\(function)"),
                "missing JNI export for NucleusNative.\(function)")
        }
        let thunkCount =
            symbols.components(separatedBy: "Java_dev_nucleus_android_AndroidHost__")
            .count - 1
        require(
            thunkCount >= Int(minimumSwiftJavaThunkCount),
            "found \(thunkCount) swift-java AndroidHost thunks; expected at least "
                + "\(minimumSwiftJavaThunkCount)")
        guard failures.isEmpty else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android host validation failed:\n  "
                    + failures.joined(separator: "\n  "))
        }
    }
}

private enum AndroidHostValidationFailure: Error {
    case invalidOutput(String)
}

private struct DownloadSkiaGNAction: ColliderAction {
    static let kind: ActionKind = "core.download-skia-gn"

    let identity: DownloadActionIdentity

    init(specification: DownloadSpec, destination: FilePath) {
        identity = DownloadActionIdentity(
            specification: specification,
            destination: destination)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.readWrite, scope: .output(identity.destination))
            ],
            networkAccess: .contentAddressed,
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        try await context.downloads.download(
            identity.specification,
            to: identity.destination)
    }

    func validateOutputs(using files: ActionFileSystem) throws {
        try identity.validateOutput(using: files)
    }
}

private struct PublishRenderSDKAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let sdk: FilePath
        let links: [(name: String, target: String)]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sdk == rhs.sdk
                && lhs.links.elementsEqual(rhs.links) {
                    $0.name == $1.name && $0.target == $1.target
                }
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(sdk)
            for link in links {
                hasher.combine(link.name)
                hasher.combine(link.target)
            }
        }

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: sdk)
            encoder.appendSequence(links) { linkEncoder, link in
                linkEncoder.append(link.name)
                linkEncoder.append(canonicalizingPathsIn: link.target)
            }
        }
    }

    static let kind: ActionKind = "core.publish-render-sdk"

    let sdk: FilePath
    /// Targets name what the consumer sees. This SDK's include directories are
    /// read only inside containers, where the checkout is mounted at its
    /// canonical location, so a link naming this host's path resolves where it
    /// is written and dangles where it is used.
    let links: [(name: String, target: String)]

    var identity: Identity { Identity(sdk: sdk, links: links) }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.write, scope: .publication(sdk))
            ], executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        for link in links {
            try context.files.replaceSymlink(
                at: sdk.appending(link.name),
                target: link.target)
        }
    }
}

private struct VerifyAndroidProjectAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let project: FilePath
        let buildRoot: FilePath
        let ndk: FilePath
        let nucleusLibrary: FilePath
        let swiftJavaLibrary: FilePath
        let generatedJava: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: project)
            encoder.append("verifyDebug")
            encoder.append(path: buildRoot)
            encoder.append(path: ndk)
            encoder.append(path: nucleusLibrary)
            encoder.append(path: swiftJavaLibrary)
            encoder.append(path: generatedJava)
        }
    }

    static let kind: ActionKind = "core.verify-android-project"

    let project: FilePath
    let buildRoot: FilePath
    let ndk: FilePath
    let nucleusLibrary: FilePath
    let swiftJavaLibrary: FilePath
    let generatedJava: FilePath
    let environment: [String: String]

    var identity: Identity {
        Identity(
            project: project,
            buildRoot: buildRoot,
            ndk: ndk,
            nucleusLibrary: nucleusLibrary,
            swiftJavaLibrary: swiftJavaLibrary,
            generatedJava: generatedJava)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "gradle-wrapper",
                    executable: .path(project.appending("gradlew")),
                    role: .semantic)
            ],
            effects: [
                // Gradle reads the project and writes only where it is told.
                ActionEffect(.read, scope: .checkout(project)),
                ActionEffect(.readWrite, scope: .output(buildRoot)),
                ActionEffect(.read, scope: .input(nucleusLibrary)),
                ActionEffect(.read, scope: .input(swiftJavaLibrary)),
                ActionEffect(.read, scope: .input(generatedJava)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .path(project.appending("gradlew")),
                arguments: [
                    "verifyDebug",
                    // Gradle keeps its project cache beside its outputs rather
                    // than in the checkout's `.gradle`.
                    "--project-cache-dir", buildRoot.appending("project-cache").string,
                    "-Pnucleus.buildRoot=\(buildRoot.appending("projects").string)",
                    "-Pnucleus.androidNdk=\(ndk.string)",
                    "-Pnucleus.nativeLibrary=\(nucleusLibrary.string)",
                    "-Pnucleus.swiftJavaLibrary=\(swiftJavaLibrary.string)",
                    "-Pnucleus.generatedJava=\(generatedJava.string)",
                    "-Pnucleus.cxxRuntime=\(androidNDKCxxRuntimePath(ndk).string)",
                ],
                workingDirectory: project,
                environment: environment))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Android project verification failed")
        }
    }
}

package struct SkiaGitDependency: Hashable, Sendable {
    package let relativePath: String
    package let remote: String
    package let commit: String

    package init(relativePath: String, remote: String, commit: String) {
        self.relativePath = relativePath
        self.remote = remote
        self.commit = commit
    }
}

package struct MaterializeSkiaDependenciesAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let skia: FilePath
        let destination: FilePath
        let dependencies: [SkiaGitDependency]

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: skia)
            encoder.append(path: destination)
            encoder.appendSequence(dependencies) { dependencyEncoder, dependency in
                dependencyEncoder.append(dependency.relativePath)
                dependencyEncoder.append(dependency.remote)
                dependencyEncoder.append(dependency.commit)
            }
        }
    }

    package static let kind: ActionKind = "core.materialize-skia-dependencies"

    package let skia: FilePath
    /// Where the checkouts are written.
    ///
    /// Skia's DEPS name paths relative to its source root, and the build finds
    /// them there, but that root is a submodule of a checkout this identity
    /// may read and never own. Materializing into it made every graph run a
    /// write to someone else's working tree, which fails outright once the
    /// executing identity is not the checkout's owner. The paths are mirrored
    /// under a root Collider does own, and the build is given them where it
    /// expects them by a mount rather than by a copy.
    package let destination: FilePath
    package let dependencies: [SkiaGitDependency]
    package let environment: [String: String]

    package init(
        skia: FilePath,
        destination: FilePath,
        dependencies: [SkiaGitDependency],
        environment: [String: String]
    ) {
        self.skia = skia
        self.destination = destination
        self.dependencies = dependencies
        self.environment = environment
    }

    package var identity: Identity {
        Identity(
            skia: skia, destination: destination, dependencies: dependencies)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "git", executable: .named("git"), role: .operational)
            ],
            // What it reads from the checkout, and one place it writes. The
            // per-checkout `.checkout` effects this replaces were the
            // declaration that a verification writes the tree it verifies.
            effects: [
                ActionEffect(.read, scope: .input(skia.appending("DEPS"))),
                ActionEffect(
                    .read,
                    scope: .input(skia.appending("sync-deps.disable"))),
                ActionEffect(.readWrite, scope: .publication(destination)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    package func execute(in context: ActionContext) async throws {
        let disabled = skia.appending("sync-deps.disable")
        guard try context.files.metadata(for: disabled) == nil else {
            throw SkiaDependencyFailure.disabled(disabled)
        }
        try context.files.createDirectory(destination)
        let concurrencyLimit = 8
        for start in stride(from: 0, to: dependencies.count, by: concurrencyLimit) {
            let end = min(start + concurrencyLimit, dependencies.count)
            let batch = dependencies[start..<end]
            try await withThrowingTaskGroup(of: Void.self) { group in
                for dependency in batch {
                    group.addTask {
                        try await materialize(dependency, context: context)
                    }
                }
                try await group.waitForAll()
            }
        }
    }

    private func materialize(
        _ dependency: SkiaGitDependency,
        context: ActionContext
    ) async throws {
        try context.cancellation.check()
        let checkout = destination.appending(dependency.relativePath)
        if try await checkoutIsExact(dependency, at: checkout, context: context) {
            return
        }

        try context.files.createDirectory(checkout.removingLastComponent())
        let gitDirectory = checkout.appending(".git")
        if try context.files.metadata(for: gitDirectory) == nil {
            try await requireSuccess(
                ["init", checkout.string],
                workingDirectory: destination,
                context: context)
            try await requireSuccess(
                ["-C", checkout.string, "remote", "add", "origin", dependency.remote],
                workingDirectory: destination,
                context: context)
        } else {
            let origin = try await git(
                ["-C", checkout.string, "remote", "get-url", "origin"],
                workingDirectory: destination,
                context: context)
            let operation = origin.succeeded ? "set-url" : "add"
            try await requireSuccess(
                [
                    "-C", checkout.string, "remote", operation, "origin",
                    dependency.remote,
                ],
                workingDirectory: destination,
                context: context)
        }

        let object = try await git(
            ["-C", checkout.string, "cat-file", "-e", "\(dependency.commit)^{commit}"],
            workingDirectory: destination,
            context: context)
        if object.status != 0 {
            try await requireSuccess(
                [
                    "-C", checkout.string, "fetch", "--no-tags", "--depth=1",
                    "origin", dependency.commit,
                ],
                workingDirectory: destination,
                context: context)
        }
        try await requireSuccess(
            ["-C", checkout.string, "checkout", "--detach", "--force", dependency.commit],
            workingDirectory: destination,
            context: context)
        guard try await checkoutIsExact(dependency, at: checkout, context: context)
        else {
            let resolved = try await git(
                ["-C", checkout.string, "rev-parse", "HEAD"],
                workingDirectory: destination,
                context: context)
            throw SkiaDependencyFailure.wrongCommit(
                dependency.relativePath,
                expected: dependency.commit,
                actual: resolved.standardOutput)
        }
    }

    private func checkoutIsExact(
        _ dependency: SkiaGitDependency,
        at checkout: FilePath,
        context: ActionContext
    ) async throws -> Bool {
        guard try context.files.metadata(for: checkout.appending(".git")) != nil else {
            return false
        }
        async let origin = git(
            ["-C", checkout.string, "remote", "get-url", "origin"],
            workingDirectory: destination,
            context: context)
        async let head = git(
            ["-C", checkout.string, "rev-parse", "HEAD"],
            workingDirectory: destination,
            context: context)
        async let expected = git(
            ["-C", checkout.string, "rev-parse", "\(dependency.commit)^{commit}"],
            workingDirectory: destination,
            context: context)
        async let status = git(
            [
                "-C", checkout.string, "status", "--porcelain",
                "--untracked-files=no",
            ],
            workingDirectory: destination,
            context: context)
        let (resolvedOrigin, resolvedHead, resolvedExpected, resolvedStatus) = try await (
            origin, head, expected, status
        )
        guard resolvedStatus.succeeded else {
            throw SkiaDependencyFailure.invalidCheckout(dependency.relativePath)
        }
        guard resolvedStatus.standardOutput.isEmpty else {
            throw SkiaDependencyFailure.trackedModifications(
                dependency.relativePath, status: resolvedStatus.standardOutput)
        }
        return resolvedOrigin.succeeded && resolvedHead.succeeded
            && resolvedExpected.succeeded
            && resolvedOrigin.standardOutput.trimmingCharacters(
                in: .whitespacesAndNewlines) == dependency.remote
            && resolvedHead.standardOutput.trimmingCharacters(
                in: .whitespacesAndNewlines)
                == resolvedExpected.standardOutput.trimmingCharacters(
                    in: .whitespacesAndNewlines)
    }

    private func requireSuccess(
        _ arguments: [String],
        workingDirectory: FilePath,
        context: ActionContext
    ) async throws {
        let result = try await git(
            arguments,
            workingDirectory: workingDirectory,
            context: context)
        guard result.succeeded else {
            throw result.executionFailure(reason: "Skia dependency git command failed")
        }
    }

    private func git(
        _ arguments: [String],
        workingDirectory: FilePath,
        context: ActionContext
    ) async throws -> CommandResult {
        try await context.commands.execute(
            CommandSpec(
                executable: .named("git"),
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                output: .combined(limit: 1_048_576)))
    }
}

private struct InstallSkiaGNAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let execution: OCIExecution
        let executable: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: OCIExecutionActionIdentity(execution))
            encoder.append(path: executable)
        }
    }

    static let kind: ActionKind = "core.install-skia-gn"

    let execution: OCIExecution
    let executable: FilePath

    init(
        archive: FilePath,
        executable: FilePath,
        builder: NativeOCIBaseConfiguration
    ) {
        self.executable = executable
        execution = OCIExecution(
            executionPlatform: .linuxBuild,
            artifactTarget: .linuxBuild,
            imageID: builder.imageID,
            hostname: "native-gn-extract",
            workingDirectory: "/output",
            hostWorkingDirectory: executable.removingLastComponent(),
            mounts: [
                OCIMount(
                    source: archive.removingLastComponent(),
                    target: "/archive",
                    access: .readOnly),
                OCIMount(
                    boundedExport: executable.removingLastComponent(),
                    target: "/output"),
            ],
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: OCIResourceLimits(
                cpuCount: 1,
                memoryBytes: 1 * 1_024 * 1_024 * 1_024,
                processCount: 64),
            containerEnvironment: [:],
            command: ["extract-gn"],
            environment: builder.environment,
            output: .logged)
    }

    var identity: Identity {
        Identity(execution: execution, executable: executable)
    }

    var requirements: ActionRequirements {
        ociActionRequirements(execution: execution)
    }

    var environment: [String: String] { execution.environment }

    func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(executable.removingLastComponent())
        let result = try await context.containers.execute(execution)
        guard result.succeeded else {
            throw result.executionFailure(reason: "Skia dependency extraction failed")
        }
    }
}

private enum SkiaDependencyFailure: Error {
    case noGitDependencies(FilePath)
    case invalidCheckout(String)
    case disabled(FilePath)
    /// `status` is what `git status --porcelain` reported.
    case trackedModifications(String, status: String)
    case wrongCommit(String, expected: String, actual: String)
}

private let ninjaTargets = ["skia", "skshaper", "skparagraph", "skunicode", "svg"]

/// Which Skia a target receives. The container targets render through Vulkan
/// and rasterize glyphs with FreeType; the macOS host renders through Metal and
/// takes fonts and glyphs from CoreText.
enum SkiaPlatform {
    case container
    case macOS
}

func skiaArchives(for platform: SkiaPlatform) -> [String] {
    [
        "libskia.a", "libskshaper.a", "libskparagraph.a",
        "libskunicode_core.a", "libskunicode_icu.a", "libsvg.a",
        "libskcms.a", "libskresources.a",
    ]
        + (platform == .container ? ["libfreetype2.a"] : [])
        + [
            "libharfbuzz.a", "libicu.a", "libpng.a", "libjpeg.a",
            "libjpeg12.a", "libjpeg16.a", "libwebp.a", "libwebp_sse41.a",
            "libexpat.a", "libzlib.a", "libwuffs.a", "libdng_sdk.a",
            "libpiex.a",
        ]
}

let requiredArchives = skiaArchives(for: .container)

/// The arguments every target shares, in the order the container builds have
/// always spelled them: the joined string is part of their task identity.
private func skiaGNArguments(for platform: SkiaPlatform) -> [String] {
    let container = platform == .container
    return (container ? [#"cc_wrapper="ccache""#] : []) + [
        "is_official_build=true", "skia_enable_tools=false",
        "skia_enable_graphite=true", "skia_use_dawn=false",
        "skia_use_vulkan=\(container)", "skia_use_freetype=\(container)",
    ] + sharedGNArguments
}

private let commonGNArguments = skiaGNArguments(for: .container)

private let macOSGNArguments =
    [
        #"target_os="mac""#, #"target_cpu="arm64""#,
        "skia_use_partition_alloc=false", "skia_use_fontconfig=false",
        "skia_use_metal=true", "skia_use_gl=false",
        // The toolchain the launcher selects, rather than the `cc` shim, so the
        // compiler that runs is the one the action declares. Skia supplies the
        // SDK root through `xcrun` itself.
        #"cc="clang""#, #"cxx="clang++""#,
    ] + skiaGNArguments(for: .macOS)

private let sharedGNArguments = [
    "skia_use_harfbuzz=true", "skia_use_icu=true",
    "skia_use_expat=true", "skia_use_zlib=true", "skia_use_wuffs=true",
    "skia_use_libpng_decode=true", "skia_use_libpng_encode=true",
    "skia_use_libjpeg_turbo_decode=true",
    "skia_use_libjpeg_turbo_encode=true",
    "skia_use_libwebp_decode=true", "skia_use_libwebp_encode=true",
    "skia_enable_skshaper=true", "skia_enable_skparagraph=true",
    "skia_enable_skunicode=true", "skia_enable_svg=true",
    "skia_enable_pdf=true", "skia_enable_precompile=true",
    "skia_use_system_expat=false", "skia_use_system_freetype2=false",
    "skia_use_system_harfbuzz=false", "skia_use_system_icu=false",
    "skia_use_system_libjpeg_turbo=false", "skia_use_system_libpng=false",
    "skia_use_system_libwebp=false", "skia_use_system_zlib=false",
]
private func linuxGNArguments(_ target: NativeLinuxTarget) -> [String] {
    let sysroot = target.containerSwiftSDKRoot
    // Skia's baseline x86-64 raster pipeline passes 8-wide vectors between
    // static inline helpers compiled for SSE alone. `-Wpsabi` reports the ABI
    // such a call would use across differently compiled code, which no call
    // here crosses, once per helper and instantiation.
    let abiWarning = target.architecture == .arm64 ? "" : #","-Wno-psabi""#
    return [
        #"target_os="linux""#,
        #"target_cpu="\#(target.architecture == .arm64 ? "arm64" : "x64")""#,
        "skia_use_partition_alloc=false",
        "skia_use_fontconfig=true",
        #"extra_cflags=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)","-idirafter/usr/include","-idirafter/usr/include/\#(target.gnuArchitecture)"\#(abiWarning)]"#,
        #"extra_cflags_cc=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)","-idirafter/usr/include","-idirafter/usr/include/\#(target.gnuArchitecture)"]"#,
        #"extra_asmflags=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)"]"#,
        #"extra_ldflags=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)","-fuse-ld=lld","-L\#(target.containerSysrootLibraryRoot)"]"#,
        #"cc="/usr/bin/clang""#,
        #"cxx="/usr/bin/clang++""#,
    ] + commonGNArguments
}

private func targetEnvironment(
    _ target: NativeLinuxTarget
) -> [String: String] {
    [
        "PKG_CONFIG_LIBDIR":
            "/usr/lib/\(target.gnuArchitecture)/pkgconfig:/usr/share/pkgconfig"
    ]
}

private func androidNDKReadELFPath(_ ndk: FilePath) -> FilePath {
    #if os(macOS)
    let host = "darwin-x86_64"
    #else
    let host = "linux-x86_64"
    #endif
    return ndk.appending(
        "toolchains/llvm/prebuilt/\(host)/bin/llvm-readelf")
}

private func androidNDKCxxRuntimePath(_ ndk: FilePath) -> FilePath {
    #if os(macOS)
    let host = "darwin-x86_64"
    #else
    let host = "linux-x86_64"
    #endif
    return ndk.appending(
        "toolchains/llvm/prebuilt/\(host)/sysroot/usr/lib/"
            + "aarch64-linux-android/libc++_shared.so")
}

/// The paths DEPS checkouts occupy beneath Skia's source root.
///
/// `third_party/externals` is one root because every entry in it comes from
/// DEPS, and anything DEPS names outside it is a root of its own, because its
/// parent holds source the build also needs. Deriving the set this way means a
/// DEPS entry added outside `third_party/externals` arrives in the view rather
/// than silently missing.
private func skiaDependencyRoots(_ dependencies: [SkiaGitDependency]) -> [String] {
    let externals = "third_party/externals/"
    let outside = dependencies.map(\.relativePath).filter {
        !$0.hasPrefix(externals)
    }
    return [String(externals.dropLast())] + outside.sorted()
}

private func skiaTask(
    id: TaskID,
    root: FilePath,
    environment: [String: String],
    exportDirectory: FilePath,
    gnArguments: [String],
    mode: String,
    artifactTarget: ArtifactTarget,
    containerEnvironment: [String: String],
    sources: CoreColliderRecipe.SkiaSourceArtifacts,
    builder: NativeOCIConfiguration
) throws -> CoreColliderRecipe.SkiaBuildArtifacts {
    let gn = sources.gn
    let skia = root.appending("third-party/skia")
    let containerBuildDirectory = "/build"
    let buildWorkspace = PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: "core-skia-intermediates",
            artifactTarget: artifactTarget,
            role: "build"),
        capacityBytes: 100 * 1_024 * 1_024 * 1_024)
    let compilerCacheWorkspace = PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: "core-skia-ccache",
            artifactTarget: artifactTarget,
            role: "compiler-cache"),
        capacityBytes: 50 * 1_024 * 1_024 * 1_024,
        retentionPolicy: .toolManagedLimit(maximumBytes: 50 * 1_024 * 1_024 * 1_024))
    let mounts = [
        OCIMount(
            source: sources.sourceViewPath,
            target: "/src",
            access: .readOnly),
        OCIMount(
            source: skia,
            target: AssembleSkiaSourceViewAction.checkoutMount.string,
            access: .readOnly),
        OCIMount(
            source: sources.materializationRoot,
            target: AssembleSkiaSourceViewAction.dependencyMount.string,
            access: .readOnly),
        OCIMount(
            boundedExport: exportDirectory,
            target: "/export"),
        OCIMount(
            source: builder.swiftSDKRoot,
            target: "/swift-sdk",
            access: .readOnly),
        // GN is mounted from the storage it was installed into, rather than
        // read out of the read-only source mount it used to be written into.
        OCIMount(
            source: gn.path.removingLastComponent(),
            target: "/gn",
            access: .readOnly),
    ]
    let persistentWorkspaceMounts = [
        OCIPersistentWorkspaceMount(
            workspace: buildWorkspace,
            target: containerBuildDirectory,
            access: .readWrite),
        OCIPersistentWorkspaceMount(
            workspace: compilerCacheWorkspace,
            target: "/ccache",
            access: .readWrite),
    ]
    func execution(
        _ command: [String],
        entrypointMode: String = "skia-\(mode)"
    ) -> OCIExecution {
        OCIExecution(
            executionPlatform: .linuxBuild,
            artifactTarget: artifactTarget,
            imageID: builder.imageID,
            hostname: "native-\(mode)-build",
            workingDirectory: "/src",
            hostWorkingDirectory: skia,
            mounts: mounts,
            persistentWorkspaceMounts: persistentWorkspaceMounts,
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: .build,
            containerEnvironment: containerEnvironment.merging(
                ["CCACHE_LOGFILE": "/ccache/ccache.log"],
                uniquingKeysWith: { configured, _ in configured }),
            command: [entrypointMode] + command,
            environment: builder.environment,
            output: .logged)
    }
    let executions = [
        execution([
            "/gn/gn", "gen", containerBuildDirectory,
            "--args=" + gnArguments.joined(separator: " "),
        ]),
        execution(
            ["ninja", "-C", containerBuildDirectory] + ninjaTargets),
        execution(requiredArchives, entrypointMode: "skia-export"),
    ]
    var task = TaskBuilder(
        id: id,
        component: ComponentID(rawValue: "core"))
    task.consume(sources.externalSources)
    task.consume(sources.sourceView)
    task.consume(gn)
    task.consume(builder.image)
    task.consume(builder.nativeSysroot)
    let directory: ArtifactReference = try task.output(
        "archives",
        path: exportDirectory,
        validation: .nonEmptyDirectory)
    let icuLibrary: ArtifactReference = try task.output(
        "libicu.a",
        path: exportDirectory.appending("libicu.a"),
        validation: .regularFile)
    for archive in requiredArchives where archive != "libicu.a" {
        let _: ArtifactReference = try task.output(
            OutputSlotID(rawValue: archive),
            path: exportDirectory.appending(archive),
            validation: .regularFile)
    }
    let declaration = task.build(
        inputs: [
            .string(
                name: "gn-arguments",
                value: gnArguments.joined(separator: "\u{0}"))
        ],
        locks: [.checkout(id.rawValue)],
        action:
            try AnyColliderAction(
                RunSkiaBuildAction(
                    executions: executions,
                    exportDirectory: exportDirectory))
    )
    return CoreColliderRecipe.SkiaBuildArtifacts(
        task: declaration,
        buildDirectory: directory,
        icuLibrary: icuLibrary)
}

/// Unpacks a pinned tool archive for host execution.
private struct ExtractHostToolAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let archive: FilePath
        let executable: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: archive)
            encoder.append(path: executable)
        }
    }

    static let kind: ActionKind = "core.extract-host-tool"

    let archive: FilePath
    let executable: FilePath

    var identity: Identity { Identity(archive: archive, executable: executable) }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "unzip", executable: .operationalNamed("unzip"), role: .operational)
            ],
            effects: [
                ActionEffect(.read, scope: .input(archive)),
                ActionEffect(.readWrite, scope: .output(executable.removingLastComponent())),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        let directory = executable.removingLastComponent()
        if try context.files.metadataWithoutFollowingSymlinks(for: directory) != nil {
            try context.files.remove(directory)
        }
        try context.files.createDirectory(directory)
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .operationalNamed("unzip"),
                arguments: [
                    "-q", "-j", archive.string, executable.lastComponent!.string,
                    "-d", directory.string,
                ],
                workingDirectory: directory,
                environment: [:],
                output: .combined(limit: 65_536)))
        guard result.succeeded else {
            throw result.executionFailure(
                reason: "\(executable.lastComponent!.string) extraction failed")
        }
        try context.files.setPermissions(0o755, for: executable)
    }
}

/// Builds Skia with GN and ninja on the macOS host.
///
/// GN reads Skia's source root, and that root is a submodule this identity may
/// read and never write, while its DEPS checkouts are materialized under a root
/// Collider owns. The containers reconcile the two with mounts; on the host the
/// build reads an overlay instead: the checkout's top-level entries linked in
/// place, the materialized `buildtools`, and `third_party` rebuilt as real
/// directories of per-file links. The directories have to be real, because
/// Skia's third-party build files reach their sources as `../externals/...`
/// and a linked directory would resolve that against the checkout, where
/// nothing is materialized.
private struct RunHostSkiaBuildAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let skia: FilePath
        let materializationRoot: FilePath
        let buildDirectory: FilePath
        let exportDirectory: FilePath
        let gnArguments: [String]
        let archives: [String]

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: skia)
            encoder.append(path: materializationRoot)
            encoder.append(path: buildDirectory)
            encoder.append(path: exportDirectory)
            encoder.appendSequence(gnArguments) { $0.append($1) }
            encoder.appendSequence(archives) { $0.append($1) }
        }
    }

    static let kind: ActionKind = "core.build-skia-host"

    let skia: FilePath
    let materializationRoot: FilePath
    let buildDirectory: FilePath
    let exportDirectory: FilePath
    let gn: ExecutableReference
    let ninja: ExecutableReference
    let gnArguments: [String]
    let archives: [String]
    let environment: [String: String]

    var identity: Identity {
        Identity(
            skia: skia,
            materializationRoot: materializationRoot,
            buildDirectory: buildDirectory,
            exportDirectory: exportDirectory,
            gnArguments: gnArguments,
            archives: archives)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement("gn", executable: gn.executable, role: .semantic),
                ActionToolRequirement("clang", executable: .named("clang"), role: .semantic),
                ActionToolRequirement(
                    "clang++", executable: .named("clang++"), role: .semantic),
                ActionToolRequirement("ninja", executable: ninja.executable, role: .operational),
                ActionToolRequirement(
                    "python3", executable: .operationalNamed("python3"),
                    role: .operational),
            ],
            effects: [
                ActionEffect(.read, scope: .input(skia)),
                ActionEffect(.read, scope: .input(materializationRoot)),
                ActionEffect(.readWrite, scope: .scratch(buildDirectory)),
                ActionEffect(.readWrite, scope: .output(exportDirectory)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        // Ninja decides staleness by timestamp, and the overlay gives every
        // tree the same paths, so objects compiled from one tree look current
        // to another whose files are older: a different checkout of the same
        // revision, or a dependency materialization made before the last
        // build. Each checkout therefore builds in its own slot, and a slot is
        // rebuilt from empty when the dependency tree behind it changes.
        let roots = "skia=\(skia.string)\nexternals=\(materializationRoot.string)\n"
        let key = ArtifactDigest.sha256(Array(skia.string.utf8)).description
            .replacingOccurrences(of: "sha256:", with: "").prefix(16)
        let checkouts = buildDirectory.appending("checkouts")
        let slot = checkouts.appending(String(key))
        try context.files.createDirectory(buildDirectory)
        for entry in try context.files.listDirectory(buildDirectory)
        where entry.relativePath != "checkouts" {
            try context.files.remove(entry.path)
        }
        let stamp = slot.appending("roots")
        if try context.files.metadata(for: stamp) == nil
            || (try context.files.read(stamp)) != Array(roots.utf8)
        {
            try context.files.remove(slot)
        }
        try context.files.createDirectory(slot)
        try context.files.write(Array(roots.utf8), to: stamp)
        let source = slot.appending("source")
        let output = slot.appending("out")
        try buildOverlay(at: source, files: context.files)
        try context.files.createDirectory(output)
        try await run(
            gn.executable,
            [
                "gen", output.string, "--root=" + source.string,
                "--args=" + gnArguments.joined(separator: " "),
            ],
            context: context)
        try await run(
            ninja.executable, ["-C", output.string] + ninjaTargets,
            context: context)
        if try context.files.metadataWithoutFollowingSymlinks(for: exportDirectory) != nil {
            try context.files.remove(exportDirectory)
        }
        try context.files.createDirectory(exportDirectory)
        for archive in archives {
            try context.files.copy(
                from: output.appending(archive),
                to: exportDirectory.appending(archive))
        }
    }

    private func buildOverlay(at source: FilePath, files: ActionFileSystem) throws {
        if try files.metadataWithoutFollowingSymlinks(for: source) != nil {
            try files.remove(source)
        }
        try files.createDirectory(source)
        let replaced: Set<String> = [".git", "buildtools", "third_party"]
        for entry in try files.listDirectory(skia)
        where !replaced.contains(entry.relativePath) {
            try files.replaceSymlink(
                at: source.appending(entry.relativePath), target: entry.path.string)
        }
        try files.replaceSymlink(
            at: source.appending("buildtools"),
            target: materializationRoot.appending("buildtools").string)
        let thirdParty = skia.appending("third_party")
        let overlay = source.appending("third_party")
        try files.createDirectory(overlay)
        for entry in try files.listRecursively(thirdParty) {
            let relative = entry.relativePath
            guard relative != "externals", !relative.hasPrefix("externals/") else {
                continue
            }
            let destination = overlay.appending(relative)
            switch entry.metadata.type {
            case .directory:
                try files.createDirectory(destination)
            default:
                try files.replaceSymlink(at: destination, target: entry.path.string)
            }
        }
        try files.replaceSymlink(
            at: overlay.appending("externals"),
            target: materializationRoot.appending("third_party/externals").string)
    }

    private func run(
        _ executable: CommandSpec.Executable,
        _ arguments: [String],
        context: ActionContext
    ) async throws {
        try context.cancellation.check()
        let result = try await context.commands.execute(
            CommandSpec(
                executable: executable,
                arguments: arguments,
                workingDirectory: buildDirectory,
                environment: environment,
                output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Skia host build failed")
        }
    }
}

/// Skia's source root as its Linux and Android containers read it.
///
/// GN needs one root holding the checkout with the DEPS checkouts beneath it,
/// at the paths DEPS names. The checkout is a read-only share this identity
/// does not own, and Skia ignores the paths DEPS names, so a clean checkout
/// does not have them. Mounting the dependencies over those paths asked the
/// guest to create the mountpoints inside a read-only share, which fails, and
/// it only ever worked where an older checkout had left the directories behind.
/// The view is built where Collider writes instead: links to the checkout's
/// top-level entries and to the dependency roots, and every top-level directory
/// that holds a nested dependency root (`third_party`, `agents`) rebuilt as real
/// directories of per-file links, so Skia's `../externals/...` references
/// resolve beneath the view rather than the checkout. Every link names a
/// container path, so one view serves every target and never names the host.
package struct AssembleSkiaSourceViewAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let skia: FilePath
        let view: FilePath
        let dependencyRoots: [String]

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: skia)
            encoder.append(path: view)
            encoder.appendSequence(dependencyRoots) { $0.append($1) }
        }
    }

    package static let kind: ActionKind = "core.assemble-skia-source-view"
    /// Where the containers mount the checkout.
    package static let checkoutMount = FilePath("/skia")
    /// Where the containers mount the DEPS materialization root.
    package static let dependencyMount = FilePath("/skia-dependencies")

    package let skia: FilePath
    package let view: FilePath
    package let dependencyRoots: [String]

    package init(skia: FilePath, view: FilePath, dependencyRoots: [String]) {
        self.skia = skia
        self.view = view
        self.dependencyRoots = dependencyRoots
    }

    package var identity: Identity {
        Identity(skia: skia, view: view, dependencyRoots: dependencyRoots)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .input(skia)),
                ActionEffect(.readWrite, scope: .output(view)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    package func execute(in context: ActionContext) async throws {
        let files = context.files
        let topLevel = Set(dependencyRoots.filter { !$0.contains("/") })
        let nested = dependencyRoots.filter { $0.contains("/") }
        for root in nested
        where topLevel.contains(where: { root.hasPrefix($0 + "/") }) {
            throw SkiaSourceViewFailure.unsupportedDependencyRoot(root)
        }
        let expanded = Set(nested.map { String($0.prefix { $0 != "/" }) })
        if try files.metadataWithoutFollowingSymlinks(for: view) != nil {
            try files.remove(view)
        }
        try files.createDirectory(view)
        let replaced = topLevel.union(expanded).union([".git"])
        for entry in try files.listDirectory(skia)
        where !replaced.contains(entry.relativePath) {
            try files.replaceSymlink(
                at: view.appending(entry.relativePath),
                target: Self.checkoutMount.appending(entry.relativePath).string)
        }
        for directory in expanded.sorted() {
            try files.createDirectory(view.appending(directory))
            guard try files.metadataWithoutFollowingSymlinks(for: skia.appending(directory)) != nil
            else { continue }
            for entry in try files.listRecursively(skia.appending(directory)) {
                let relative = directory + "/" + entry.relativePath
                guard
                    !nested.contains(where: {
                        relative == $0 || relative.hasPrefix($0 + "/")
                    })
                else { continue }
                let destination = view.appending(relative)
                switch entry.metadata.type {
                case .directory:
                    try files.createDirectory(destination)
                default:
                    try files.replaceSymlink(
                        at: destination,
                        target: Self.checkoutMount.appending(relative).string)
                }
            }
        }
        for root in topLevel.sorted() + nested {
            let destination = view.appending(root)
            try files.createDirectory(destination.removingLastComponent())
            try files.replaceSymlink(
                at: destination,
                target: Self.dependencyMount.appending(root).string)
        }
    }
}

private enum SkiaSourceViewFailure: Error, CustomStringConvertible {
    case unsupportedDependencyRoot(String)

    var description: String {
        switch self {
        case .unsupportedDependencyRoot(let root):
            "Skia DEPS names \(root), which lies beneath another dependency root"
        }
    }
}

struct RunSkiaBuildAction: ColliderAction {
    static let kind: ActionKind = "core.build-skia"

    let pipeline: OCIExecutionPipeline
    let exportDirectory: FilePath

    init(executions: [OCIExecution], exportDirectory: FilePath) throws {
        pipeline = try OCIExecutionPipeline(executions)
        self.exportDirectory = exportDirectory
    }

    var identity: OCIExecutionPipelineIdentity { pipeline.identity }

    var requirements: ActionRequirements { pipeline.requirements }

    var environment: [String: String] { pipeline.environment }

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
