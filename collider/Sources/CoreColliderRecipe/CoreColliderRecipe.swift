import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import NativeDependencyColliderRecipe
import SystemPackage

package enum CoreEntrypoints {
    package static let androidBuild = ComponentEntrypointID(rawValue: "android.build")
    /// The suites that need a real Apple GPU: the engine's Metal 4 backend and
    /// the render core's Metal GPU, which requires the Apple 7 family. Hosted
    /// macOS runners present the Apple Paravirtual device, which supports no
    /// Apple family, so this lane runs on a developer's Mac and is outside the
    /// verification sweep.
    package static let testAppleGPU = ComponentEntrypointID(rawValue: "test.apple-gpu")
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
    package static let macOSAppleGPUTest = TaskID(rawValue: "core.test.apple-gpu.macos-arm64")
    package static let macOSGNDownload = TaskID(rawValue: "core.gn-download.macos-arm64")
    package static let macOSGNInstall = TaskID(rawValue: "core.gn-install.macos-arm64")
    package static let macOSNinjaDownload = TaskID(rawValue: "core.ninja-download.macos-arm64")
    package static let macOSNinjaInstall = TaskID(rawValue: "core.ninja-install.macos-arm64")
    package static let macOSCCacheDownload = TaskID(rawValue: "core.ccache-download.macos-arm64")
    package static let macOSCCacheInstall = TaskID(rawValue: "core.ccache-install.macos-arm64")
    package static let macOSSkia = TaskID(rawValue: "core.skia.macos-arm64")
    package static let macOSNativeSDK = TaskID(rawValue: "core.native-sdk.macos-arm64")

    package static func skia(_ target: NativeLinuxTarget) -> TaskID {
        TaskID(rawValue: "core.skia.\(target.identifier)")
    }

    package static func nativeSDK(_ target: NativeLinuxTarget) -> TaskID {
        TaskID(rawValue: "core.native-sdk.\(target.identifier)")
    }
}

public enum CoreColliderRecipe {
    package struct ComponentArtifacts: Sendable {
        package let component: ComponentDefinition
        /// Each Linux target's prebuilt Skia, as the consumer task installs it:
        /// `lib/` with its archives, ICU's included, and `include/skia/` with
        /// its headers in Skia's source layout.
        package let linuxSkia: [NativeLinuxTarget: NativeDependencyArtifacts]
        /// Skia's prebuilts, for the `native-deps` component.
        package let nativeDependencies: NativeDependencyComponent.Contribution
        package let nativeSDKs: [NativeLinuxTarget: ArtifactReferenceSet]
    }

    package struct SkiaSourceArtifacts: Sendable {
        package let tasks: [TaskDeclaration]
        /// Where the DEPS checkouts are materialized, mirroring the paths
        /// Skia's own build names them by.
        package let materializationRoot: FilePath
        package let externalSources: ArtifactReference
        /// Skia's source root as the Linux and Android sandbox read it.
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

    package static func prepare(
        in context: RecipeContext,
        native: LinuxHostGraph
    ) throws -> ComponentArtifacts {
        let root = context.componentRoot(descriptor)
        let skiaInputRoot = context.cacheRoot.appending("inputs/skia")
        let skiaSourceRoot = skiaMaterializationRoot(cacheRoot: context.cacheRoot)
        let sources = try prepareSkiaDependencies(
            root: root,
            downloadRoot: skiaInputRoot,
            materializationRoot: skiaSourceRoot,
            environment: context.environment,
            builder: native.builder.base)
        // Skia's own build is the producer side of its prebuilt: reached only
        // from `native-deps`, never from a consumer entrypoint.
        let layout = NativeDependencyLayout(cacheRoot: context.cacheRoot)
        var tasks = sources.tasks
        var nativeDependencies = NativeDependencyComponent.Contribution()
        var skiaBuilds: [(NativeDependency, TaskID)] = []
        var roots: Set<TaskID> = []
        var nativeSDKs: [NativeLinuxTarget: ArtifactReferenceSet] = [:]
        var linuxSkia: [NativeLinuxTarget: NativeDependencyArtifacts] = [:]
        func prebuilt(
            _ dependency: NativeDependency,
            build: SkiaBuildArtifacts
        ) throws -> NativeDependencyArtifacts {
            tasks.append(build.task)
            skiaBuilds.append((dependency, build.task.id))
            let checkout = root.appending("third-party/skia")
            return try nativeDependencies.add(
                dependency,
                fingerprint: try dependency.fingerprint(repositoryRoot: context.repositoryRoot),
                layout: layout,
                consuming: [build.buildDirectory, sources.externalSources],
                entries: [
                    .init(source: build.buildDirectory.path, destination: "lib", selection: .all)
                ]
                    + skiaHeaderSubtrees.map {
                        .init(
                            source: checkout.appending($0), destination: "include/skia/\($0)",
                            selection: .headers)
                    }
                    + [
                        .init(
                            source: sources.materializationRoot, destination: "include/skia",
                            selection: .headers)
                    ])
        }
        for architecture in NativeLinuxTarget.builtArchitectures {
            let target = NativeLinuxTarget(architecture: architecture)
            let sdkRoot = native.nativeSDK(for: target)
            let dependency = skiaDependency(
                platform: target.identifier, gnArguments: linuxGNArguments(target),
                archives: requiredArchives, builtOn: .linuxX86_64Native)
            let skia = try prebuilt(
                dependency,
                build: try buildSkiaLinux(
                    root: root,
                    exportDirectory: layout.exports(dependency),
                    environment: context.environment,
                    target: target,
                    sources: sources,
                    builder: native.builder))
            let sdk = try publishLinuxRenderSDK(
                root: root,
                sdkRoot: sdkRoot,
                target: target,
                skia: skia.tree)
            tasks.append(sdk.task)
            roots.insert(sdk.task.id)
            linuxSkia[target] = skia
            nativeSDKs[target] = sdk.outputs
        }
        let androidToolchain = try AndroidToolchainVersions.load(
            workspaceRoot: context.repositoryRoot)
        let ndk = NativeLinuxTarget.androidNDKRoot
        let androidSDKRoot = native.nativeSDKRoot.appending("android-arm64")
        let androidSkiaDependency = skiaDependency(
            platform: "android-arm64",
            gnArguments: androidGNArguments(
                ndk: native.builder.base.androidNDKRoot,
                minimumAndroidAPI: androidToolchain.minimumSDK),
            archives: requiredArchives, builtOn: .linuxX86_64Native,
            toolchain: [.value(name: "android-ndk", value: androidToolchain.ndk)])
        let androidSkia = try prebuilt(
            androidSkiaDependency,
            build: try buildSkiaAndroid(
                root: root,
                exportDirectory: layout.exports(androidSkiaDependency),
                minimumAndroidAPI: androidToolchain.minimumSDK,
                environment: context.environment,
                sources: sources,
                builder: native.builder))
        let androidNativeSDK = try publishAndroidRenderSDK(
            root: root,
            sdkRoot: androidSDKRoot,
            skia: androidSkia.tree)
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
        // Under `workspaces/`, beside the Linux build's compiler caches, which
        // CI restores between runs.
        let macOSSkiaCompilerCache = context.cacheRoot.appending(
            "workspaces/core-skia-ccache-macos-arm64")
        let macOSSkiaDependency = skiaDependency(
            platform: macOSNativeSDKName, gnArguments: macOSGNArguments,
            archives: skiaArchives(for: .macOS), builtOn: .macOSARM64Native)
        let macOSSkia = try prebuilt(
            macOSSkiaDependency,
            build: try buildSkiaMacOS(
                root: root,
                exportDirectory: layout.exports(macOSSkiaDependency),
                buildDirectory: context.buildRoot.appending("core/skia-macos-arm64"),
                environment: context.environment,
                sources: sources,
                compilerCache: macOSSkiaCompilerCache,
                tools: macOSTools))
        let macOSNativeSDK = try publishMacOSRenderSDK(
            root: root,
            sdkRoot: macOSSDKRoot,
            skia: macOSSkia.tree)
        let macOSSwiftPM = try context.swiftPM(.macOSARM64)
        let macOSTest = testMacOS(
            id: CoreTaskIDs.macOSTest,
            products: macOSTestProducts,
            swiftPM: macOSSwiftPM,
            environment: context.environment,
            nativeSDK: macOSNativeSDK.outputs)
        let macOSAppleGPUTest = testMacOS(
            id: CoreTaskIDs.macOSAppleGPUTest,
            products: macOSAppleGPUTestProducts,
            swiftPM: macOSSwiftPM,
            environment: context.environment,
            nativeSDK: macOSNativeSDK.outputs)
        var sdkArchive = TaskBuilder(
            id: TaskID(rawValue: "sdk.archive.macos-arm64"), component: descriptor.id)
        sdkArchive.consume(macOSSkia.tree)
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
        let skiaHeaderRoots = [macOSSkia.tree.path.appending("include/skia")]
        let graphiteBridge = packageRoot.appending("core/swift/Sources/NucleusSkiaGraphite/cxx")
        let textBridge = packageRoot.appending("core/render-cxx/skia")
        let sdkArchiveTask = sdkArchive.build(
            inputs: [graphiteBridge, textBridge].map { .sourceCheckout($0) },
            locks: [.checkout("core-sdk")],
            action: try AnyColliderAction(
                AssembleMacOSSkiaArchiveAction(
                    source: macOSSkia.tree.path.appending("lib"),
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
            skia: linuxSkia.mapValues(\.tree),
            headers: linuxSkia[NativeLinuxTarget(architecture: .x86_64)]!.tree,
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
                androidNativeSDK.task, androidHost.task,
                androidValidation.task, androidBuild, macOSNativeSDK.task,
                macOSTest, macOSAppleGPUTest, sdkArchiveTask, sdkSnapshotTask, sdkDocsTask,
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
                        || $0 == CoreTaskIDs.macOSCCacheDownload.rawValue
                        || $0 == CoreTaskIDs.macOSCCacheInstall.rawValue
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
                    producers: producers { $0 == CoreTaskIDs.nativeSDK(target).rawValue },
                    storageClass: .published,
                    root: sdkRoot.appending("render"),
                    safetyRoot: sdkRoot,
                    retentionPolicy: .singleWorkingSet))
        }
        storage.append(
            StorageDeclaration(
                id: "core-render-sdk-android-arm64",
                owner: descriptor.id,
                producers: [.task(CoreTaskIDs.androidNativeSDK)],
                storageClass: .published,
                root: androidSDKRoot.appending("render"),
                safetyRoot: androidSDKRoot,
                retentionPolicy: .singleWorkingSet))
        storage += [
            StorageDeclaration(
                id: "core-skia-ccache-macos-arm64",
                owner: descriptor.id,
                producers: [.task(CoreTaskIDs.macOSSkia)],
                storageClass: .cache,
                root: macOSSkiaCompilerCache,
                safetyRoot: macOSSkiaCompilerCache.removingLastComponent(),
                retentionPolicy: .toolManagedLimit(maximumBytes: 5 * 1_024 * 1_024 * 1_024)),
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
                producers: [.task(CoreTaskIDs.macOSNativeSDK)],
                storageClass: .published,
                root: macOSSDKRoot.appending("render"),
                safetyRoot: macOSSDKRoot,
                retentionPolicy: .singleWorkingSet),
        ]
        for (dependency, build) in skiaBuilds {
            storage.append(
                StorageDeclaration(
                    id: "native-builds-\(dependency.key)",
                    owner: descriptor.id,
                    producers: [.task(build)],
                    storageClass: .cache,
                    root: layout.exports(dependency),
                    safetyRoot: layout.exportsRoot,
                    retentionPolicy: .singleWorkingSet))
        }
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
                    id: CoreEntrypoints.testAppleGPU, roots: [macOSAppleGPUTest.id]),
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
            linuxSkia: linuxSkia,
            nativeDependencies: nativeDependencies,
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
        "NucleusRenderHostTests", "NucleusRenderModelTests", "NucleusRendererTests",
        "NucleusRuntimeGraphTests", "NucleusSkiaGraphiteTests",
        "NucleusUIEmbedderTests", "NucleusUITests", "NucleusUmbrellaTests",
        "EngineGPUTests", "EngineShaderTypesTests", "EngineShadersTests",
    ]

    /// The macOS bundles that need a real Apple GPU family, which hosted
    /// runners lack: the Apple GPU lane runs them by hand.
    package static let macOSAppleGPUTestProducts = [
        "EngineGPUMetalTests", "NucleusRendererMetalTests",
    ]

    package static func testMacOS(
        id: TaskID,
        products: [String],
        swiftPM: SwiftPMInvocation,
        environment: [String: String],
        nativeSDK: ArtifactReferenceSet
    ) -> TaskDeclaration {
        let options = SwiftTestOptions(scope: .product)
        let requirements = products.map {
            swiftPM.testProduct(
                package: "nucleus",
                testProduct: $0,
                packageRoot: swiftPM.context.packageRoot,
                environment: environment,
                compilationArtifacts: nativeSDK,
                options: options)
        }
        var builder = TaskBuilder(id: id, component: descriptor.id)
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
        package let ccache: ExecutableReference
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
        // The Linux Skia build compiles through the builder image's ccache;
        // the macOS one through this upstream release, so a rebuild of a
        // prebuilt with a changed fingerprint recompiles only what changed.
        let ccache = try installMacOSTool(
            "ccache",
            url:
                "https://github.com/ccache/ccache/releases/download/v4.14.4/ccache-4.14.4-darwin.tar.gz",
            sha256: "de1429cbcd37d761c5b01153aa99f6f7df7b9a6796d0bd6661bea72782954c72",
            member: "ccache-4.14.4-darwin/ccache",
            permittedRedirectOrigins: [
                "https://github.com",
                "https://objects.githubusercontent.com",
                "https://release-assets.githubusercontent.com",
            ],
            acceptedMediaTypes: ["application/octet-stream", "application/gzip"],
            downloadTask: CoreTaskIDs.macOSCCacheDownload,
            installTask: CoreTaskIDs.macOSCCacheInstall,
            downloadRoot: downloadRoot)
        return MacOSBuildTools(
            tasks: gn.tasks + ninja.tasks + ccache.tasks, gn: gn.executable,
            ninja: ninja.executable, ccache: ccache.executable)
    }

    /// Downloads a pinned archive holding one executable named `name` -- a zip
    /// with it at the root, or a gzipped tarball with it at `member` -- and
    /// unpacks it for host execution.
    private static func installMacOSTool(
        _ name: String,
        url: String,
        sha256: String,
        member: String? = nil,
        permittedRedirectOrigins: Set<String>,
        acceptedMediaTypes: Set<String>,
        downloadTask: TaskID,
        installTask: TaskID,
        downloadRoot: FilePath
    ) throws -> (tasks: [TaskDeclaration], executable: ExecutableReference) {
        let archivePath = downloadRoot.appending(
            "\(name)-mac-arm64" + (member == nil ? ".zip" : ".tar.gz"))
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
                    ExtractHostToolAction(
                        archive: archivePath, member: member, executable: path)))
        return ([download, install], executable)
    }

    /// Skia for the macOS host: Graphite on Metal, CoreText fonts, compiled by
    /// the Xcode toolchain. It runs on the host rather than in a container
    /// because the products link into host executables.
    package static func buildSkiaMacOS(
        root: FilePath,
        exportDirectory: FilePath,
        buildDirectory: FilePath,
        environment: [String: String],
        sources: SkiaSourceArtifacts,
        compilerCache: FilePath,
        tools: MacOSBuildTools
    ) throws -> SkiaBuildArtifacts {
        let archives = skiaArchives(for: .macOS)
        let gnArguments = macOSGNArguments
        var task = TaskBuilder(id: CoreTaskIDs.macOSSkia, component: descriptor.id)
        task.consume(sources.externalSources)
        task.consume(tools.gn)
        task.consume(tools.ninja)
        task.consume(tools.ccache)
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
                        ccache: tools.ccache,
                        compilerCache: compilerCache,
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
        let links = renderSDKLinks(root: root, skia: skia.path)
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
                    PublishRenderSDKAction(
                        sdk: sdk, executionPlatform: .macOSARM64Native, links: links)))
        return NativeSDKArtifacts(task: task, outputs: outputs)
    }

    /// Skia as a prebuilt for `platform`: the submodule's commit, which fixes
    /// DEPS and so every materialized dependency, the toolchain pins, and the
    /// build's arguments.
    package static func skiaDependency(
        platform: String,
        gnArguments: [String],
        archives: [String],
        builtOn: ExecutionPlatform,
        toolchain: [NativeDependency.Input] = []
    ) -> NativeDependency {
        NativeDependency(
            name: "skia", platform: platform, revision: 1,
            inputs: [
                .gitlink("core/third-party/skia"),
                .file("swift-sdk/toolchain-inputs.json"),
                .value(name: "gn-arguments", value: gnArguments.joined(separator: " ")),
                .value(name: "ninja-targets", value: ninjaTargets.joined(separator: " ")),
                .value(name: "archives", value: archives.joined(separator: " ")),
            ] + toolchain,
            builtOn: builtOn)
    }

    /// The Skia subtrees whose headers consumers compile against. Every DEPS
    /// checkout's headers join them at the same paths, under
    /// `third_party/externals`, so the prebuilt holds one header tree in
    /// Skia's own source layout.
    static let skiaHeaderSubtrees = ["include", "src", "modules", "third_party"]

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
        builder: LinuxHostBaseConfiguration
    ) throws -> SkiaSourceArtifacts {
        let skia = root.appending("third-party/skia")
        let gnArchive = downloadRoot.appending("gn-linux-x86_64.zip")
        guard
            let gnURL = URL(
                string:
                    "https://chrome-infra-packages.appspot.com/dl/gn/gn/linux-amd64/+/git_revision:b2afae122eeb6ce09c52d63f67dc53fc517dbdc8"
            ),
            let gnDigest = ArtifactDigest(
                sha256Hex:
                    "6a3bfc53d825bccac5e5b4b7bdcc10ce9396a04a689ac684ec3308ca5c7f3d9c")
        else {
            preconditionFailure("the pinned Linux x86_64 GN artifact is invalid")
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
                        environment: environment)))

        var installBuilder = TaskBuilder(
            id: CoreTaskIDs.gnInstall,
            component: ComponentID(rawValue: "core"))
        installBuilder.consume(archive)
        installBuilder.consume(builder.environmentRecord)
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
        let sourceViewPath = downloadRoot.appending("source-view")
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
                        dependencies: materializationRoot,
                        view: sourceViewPath)))
        return SkiaSourceArtifacts(
            tasks: [download, sources, install, view],
            materializationRoot: materializationRoot,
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
            #/(?m)^  ["']([^"']+)["']\s*:\s*["']((?:https|file)://[^"']+)@([0-9a-f]{40})["']\s*,?\s*$/#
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
        exportDirectory: FilePath,
        environment: [String: String],
        target: NativeLinuxTarget,
        sources: SkiaSourceArtifacts,
        builder: LinuxHostConfiguration
    ) throws -> SkiaBuildArtifacts {
        try skiaTask(
            id: CoreTaskIDs.skia(target),
            root: root,
            environment: environment,
            exportDirectory: exportDirectory,
            gnArguments: linuxGNArguments(target),
            mode: "linux",
            artifactTarget: target.artifactTarget,
            sandboxEnvironment: targetEnvironment(target),
            sources: sources,
            builder: builder)
    }

    /// Android's gn arguments, built with the image's own NDK, named by the
    /// manifest that puts it there. This was a literal, and an NDK bump moved
    /// the directory out from under it.
    package static func androidGNArguments(ndk: String, minimumAndroidAPI: UInt32) -> [String] {
        let target = "aarch64-linux-android\(minimumAndroidAPI)"
        let sysroot = "\(ndk)/toolchains/llvm/prebuilt/linux-x86_64/sysroot"
        return [
            #"target_os="android""#,
            #"target_cpu="arm64""#,
            #"ndk="\#(ndk)""#,
            "ndk_api=\(minimumAndroidAPI)",
            #"target_ar="/usr/bin/llvm-ar""#,
            #"target_cc="/usr/bin/clang --target=\#(target) --sysroot=\#(sysroot) -fno-addrsig""#,
            #"target_cxx="/usr/bin/clang++ --target=\#(target) --sysroot=\#(sysroot) -fno-addrsig""#,
            "skia_use_fontconfig=false",
        ] + commonGNArguments
    }

    package static func buildSkiaAndroid(
        root: FilePath,
        exportDirectory: FilePath,
        minimumAndroidAPI: UInt32,
        environment: [String: String],
        sources: SkiaSourceArtifacts,
        builder: LinuxHostConfiguration
    ) throws -> SkiaBuildArtifacts {
        try skiaTask(
            id: CoreTaskIDs.androidSkia,
            root: root,
            environment: environment,
            exportDirectory: exportDirectory,
            gnArguments: androidGNArguments(
                ndk: builder.base.androidNDKRoot, minimumAndroidAPI: minimumAndroidAPI),
            mode: "android",
            artifactTarget: .androidARM64(apiLevel: minimumAndroidAPI),
            sandboxEnvironment: [:],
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

    /// The render SDK's links, relative to its root: Skia's headers and
    /// archives from the installed prebuilt, and the Nucleus text backend's
    /// headers from the checkout.
    package static func renderSDKLinks(
        root: FilePath,
        skia: FilePath
    ) -> [(String, String)] {
        [
            ("include/skia", skia.appending("include/skia").string),
            ("include/skia-text", root.appending("render-cxx/skia").string),
            ("lib/skia-graphite", skia.appending("lib").string),
        ]
    }

    package static func publishAndroidRenderSDK(
        root: FilePath,
        sdkRoot: FilePath,
        skia: ArtifactReference
    ) throws -> NativeSDKArtifacts {
        let sdk = sdkRoot.appending("render")
        let links = renderSDKLinks(root: root, skia: skia.path)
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
                    PublishRenderSDKAction(
                        sdk: sdk, executionPlatform: .linuxBuild, links: links)))
        return NativeSDKArtifacts(task: task, outputs: outputs)
    }

    package static func publishLinuxRenderSDK(
        root: FilePath,
        sdkRoot: FilePath,
        target: NativeLinuxTarget,
        skia: ArtifactReference
    ) throws -> NativeSDKArtifacts {
        let sdk = sdkRoot.appending("render")
        let links = renderSDKLinks(root: root, skia: skia.path)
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
                    PublishRenderSDKAction(
                        sdk: sdk, executionPlatform: .linuxBuild, links: links)))
        return NativeSDKArtifacts(task: task, outputs: outputs)
    }
}

enum AndroidHostValidationFailure: Error {
    case invalidOutput(String)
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

enum SkiaDependencyFailure: Error {
    case noGitDependencies(FilePath)
    case invalidCheckout(String)
    case disabled(FilePath)
    /// `status` is what `git status --porcelain` reported.
    case trackedModifications(String, status: String)
    case wrongCommit(String, expected: String, actual: String)
}

let ninjaTargets = ["skia", "skshaper", "skparagraph", "skunicode", "svg"]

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
func skiaGNArguments(for platform: SkiaPlatform) -> [String] {
    let container = platform == .container
    return (container ? [#"cc_wrapper="ccache""#] : []) + [
        "is_official_build=true", "skia_enable_tools=false",
        // Graphite is the only backend Nucleus renders through; Ganesh is on
        // in Skia's defaults and would otherwise compile into every build.
        "skia_enable_graphite=true", "skia_enable_ganesh=false", "skia_use_dawn=false",
        "skia_use_vulkan=\(container)", "skia_use_freetype=\(container)",
    ] + sharedGNArguments
}

let commonGNArguments = skiaGNArguments(for: .container)

let macOSGNArguments =
    [
        #"target_os="mac""#, #"target_cpu="arm64""#,
        "skia_use_partition_alloc=false", "skia_use_fontconfig=false",
        "skia_use_metal=true", "skia_use_gl=false",
        // The toolchain the launcher selects, rather than the `cc` shim, so the
        // compiler that runs is the one the action declares. Skia supplies the
        // SDK root through `xcrun` itself.
        #"cc="clang""#, #"cxx="clang++""#,
    ] + skiaGNArguments(for: .macOS)

let sharedGNArguments = [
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
func linuxGNArguments(_ target: NativeLinuxTarget) -> [String] {
    let sysroot = target.sandboxSwiftSDKRoot
    // Skia's baseline x86-64 raster pipeline passes 8-wide vectors between
    // static inline helpers compiled for SSE alone. `-Wpsabi` reports the ABI
    // such a call would use across differently compiled code, which no call
    // here crosses, once per helper and instantiation.
    let abiWarning = #","-Wno-psabi""#
    return [
        #"target_os="linux""#,
        #"target_cpu="x64""#,
        "skia_use_partition_alloc=false",
        "skia_use_fontconfig=true",
        #"extra_cflags=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)","-idirafter/usr/include","-idirafter/usr/include/\#(target.gnuArchitecture)"\#(abiWarning)]"#,
        #"extra_cflags_cc=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)","-idirafter/usr/include","-idirafter/usr/include/\#(target.gnuArchitecture)"]"#,
        #"extra_asmflags=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)"]"#,
        #"extra_ldflags=["--target=\#(target.targetTriple)","--sysroot=\#(sysroot)","-fuse-ld=lld","-L\#(target.sandboxSysrootLibraryRoot)"]"#,
        #"cc="/usr/bin/clang""#,
        #"cxx="/usr/bin/clang++""#,
    ] + commonGNArguments
}

func targetEnvironment(
    _ target: NativeLinuxTarget
) -> [String: String] {
    [
        "PKG_CONFIG_LIBDIR":
            "/usr/lib/\(target.gnuArchitecture)/pkgconfig:/usr/share/pkgconfig"
    ]
}

func androidNDKReadELFPath(_ ndk: FilePath) -> FilePath {
    #if os(macOS)
    let host = "darwin-x86_64"
    #else
    let host = "linux-x86_64"
    #endif
    return ndk.appending(
        "toolchains/llvm/prebuilt/\(host)/bin/llvm-readelf")
}

func androidNDKCxxRuntimePath(_ ndk: FilePath) -> FilePath {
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
func skiaDependencyRoots(_ dependencies: [SkiaGitDependency]) -> [String] {
    let externals = "third_party/externals/"
    let outside = dependencies.map(\.relativePath).filter {
        !$0.hasPrefix(externals)
    }
    return [String(externals.dropLast())] + outside.sorted()
}

func skiaTask(
    id: TaskID,
    root: FilePath,
    environment: [String: String],
    exportDirectory: FilePath,
    gnArguments: [String],
    mode: String,
    artifactTarget: ArtifactTarget,
    sandboxEnvironment: [String: String],
    sources: CoreColliderRecipe.SkiaSourceArtifacts,
    builder: LinuxHostConfiguration
) throws -> CoreColliderRecipe.SkiaBuildArtifacts {
    let gn = sources.gn
    let skia = root.appending("third-party/skia")
    let buildWorkspace = builder.workspace(
        PersistentWorkspaceDeclaration(
            identity: PersistentWorkspaceIdentity(
                key: "core-skia-intermediates",
                artifactTarget: artifactTarget,
                role: "build"),
            capacityBytes: 100 * 1_024 * 1_024 * 1_024))
    let compilerCache = builder.workspace(
        PersistentWorkspaceDeclaration(
            identity: PersistentWorkspaceIdentity(
                key: "core-skia-ccache",
                artifactTarget: artifactTarget,
                role: "compiler-cache"),
            capacityBytes: 50 * 1_024 * 1_024 * 1_024,
            retentionPolicy: .toolManagedLimit(maximumBytes: 50 * 1_024 * 1_024 * 1_024)))
    let buildDirectory = buildWorkspace.directory
    let processEnvironment = builder.commandEnvironment(
        builder.environment,
        adding: sandboxEnvironment.merging(
            [
                "CCACHE_DIR": compilerCache.directory.string,
                "CCACHE_LOGFILE": compilerCache.directory.appending("ccache.log").string,
            ],
            uniquingKeysWith: { configured, _ in configured }))
    func command(_ executable: CommandSpec.Executable, _ arguments: [String]) -> LinuxCommand {
        LinuxCommand(
            artifactTarget: artifactTarget,
            environmentRecord: builder.environmentRecordPath,
            executable: executable,
            arguments: arguments,
            workingDirectory: sources.sourceViewPath,
            environment: processEnvironment,
            inputs: [
                sources.sourceViewPath, skia, sources.materializationRoot,
                gn.path.removingLastComponent(),
            ],
            outputs: [exportDirectory],
            workspaces: [buildWorkspace, compilerCache])
    }
    let commands = [
        command(
            .path(gn.path),
            [
                "gen", buildDirectory.string,
                "--args=" + gnArguments.joined(separator: " "),
            ]),
        command(.named("ninja"), ["-C", buildDirectory.string] + ninjaTargets),
        // Exports exactly the required archives, replacing what an earlier
        // build exported.
        command(
            .named("bash"),
            [
                "-euc",
                #"build="$1"; export="$2"; shift 2; "#
                    + #"find "$export" -mindepth 1 -maxdepth 1 -delete; "#
                    + #"for archive; do install --mode=0644 "$build/$archive" "$export/$archive"; done"#,
                "skia-export", buildDirectory.string, exportDirectory.string,
            ] + requiredArchives),
    ]
    var task = TaskBuilder(
        id: id,
        component: ComponentID(rawValue: "core"))
    task.consume(sources.externalSources)
    task.consume(sources.sourceView)
    task.consume(gn)
    task.consume(builder.environmentRecord)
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
                    commands: commands,
                    exportDirectory: exportDirectory))
    )
    return CoreColliderRecipe.SkiaBuildArtifacts(
        task: declaration,
        buildDirectory: directory,
        icuLibrary: icuLibrary)
}

enum SkiaSourceViewFailure: Error, CustomStringConvertible {
    case unsupportedDependencyRoot(String)

    var description: String {
        switch self {
        case .unsupportedDependencyRoot(let root):
            "Skia DEPS names \(root), which lies beneath another dependency root"
        }
    }
}
