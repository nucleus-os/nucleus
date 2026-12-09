import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import NativeDependencyColliderRecipe
import SystemPackage

package enum ReactNativeTaskIDs {
    package static func nativeSDK(_ target: NativeLinuxTarget) -> TaskID {
        TaskID(rawValue: "rn.native-sdk.\(target.identifier)")
    }
}

package struct BoostArtifacts: Sendable {
    package let tasks: [TaskDeclaration]
    package let active: ArtifactReference
}

package struct JavaScriptDependencyArtifacts: Sendable {
    package let task: TaskDeclaration
    /// The whole materialized workspace: the staged manifests, lockfile and
    /// patches as well as `node_modules`. Code generation and the test tree
    /// read the manifests, so a product restored from the store carries them.
    package let workspace: ArtifactReference
}

package struct ReactNativeCodegenArtifacts: Sendable {
    package let task: TaskDeclaration
    package let output: ArtifactReference
}

/// The two builds of Hermes and ReactCommon a native SDK carries. The release
/// build is what applications ship; the development build carries Hermes's
/// debugger and React Native's inspector, which React Native DevTools attaches
/// to, and debug configurations link it, as React Native's debug builds do.
package enum ReactNativeNativeFlavor: String, CaseIterable, Sendable {
    case release
    case development

    /// Whether the build carries Hermes's debugger and the inspector.
    package var debuggerEnabled: Bool { self == .development }

    /// The preprocessor definitions every unit compiled against the flavor
    /// declares, so headers agree with the libraries on what they contain.
    package var compileDefinitions: [String] {
        debuggerEnabled
            ? [
                "HERMES_ENABLE_DEBUGGER=1", "REACT_NATIVE_DEBUGGER_ENABLED=1",
                "REACT_NATIVE_DEBUGGER_ENABLED_DEVONLY=1",
            ]
            : []
    }

    /// The flavor's library directory within a native SDK's `rn` root.
    package var libraryRoot: String { "lib/rn/\(rawValue)" }
}

package struct HermesArtifacts: Sendable {
    package let task: TaskDeclaration
    package let libraries: [ArtifactReference]
    package let compiler: ExecutableReference
}

package struct SupportLibraryArtifacts: Sendable {
    package let task: TaskDeclaration
    package let libraries: [ArtifactReference]
}

package struct CxxRuntimeArtifacts: Sendable {
    package let task: TaskDeclaration
    package let outputs: [ArtifactReference]
}

public enum ReactNativeColliderRecipe {
    package struct Artifacts: Sendable {
        package let nativeSDKs: [NativeLinuxTarget: ArtifactReferenceSet]
        package let nativeDependencies: NativeDependencyComponent.Contribution
    }

    /// The third-party submodules the prebuilt is compiled from, under
    /// `react-native/third-party`.
    static let thirdPartyCheckouts = [
        "hermes", "folly", "glog", "fmt", "fast_float", "react-native", "double-conversion",
    ]

    /// Hermes, glog, the React Native C++ runtime, and their support
    /// libraries, in both flavors, with `hermesc` and the third-party headers
    /// the SDK compiles against. Everything that decides those bytes: the
    /// submodule pins (Skia's for the ICU Hermes links), the JavaScript
    /// dependency lock and its patches -- which decide the React Native,
    /// worklets, and reanimated sources and library codegen the runtime
    /// compiles -- the CMake project and archive merger, and the toolchain
    /// pins. Raise `revision` with any change to the build commands here.
    package static func dependency(for target: NativeLinuxTarget) -> NativeDependency {
        NativeDependency(
            name: "react-native",
            platform: target.identifier,
            revision: 1,
            inputs: thirdPartyCheckouts.map { .gitlink("react-native/third-party/\($0)") } + [
                .gitlink("core/third-party/skia"),
                .file("react-native/package.json"),
                .file("react-native/bun.lock"),
                .directory("react-native/patches"),
                .directory("core/swiftpm/cmake/reactnative"),
                .file("tools/merge-static-archives.sh"),
                .file("swift-sdk/toolchain-inputs.json"),
                .value(
                    name: "flavors",
                    value: ReactNativeNativeFlavor.allCases.map(\.rawValue).joined(separator: ",")),
                .value(name: "boost", value: boostVersion),
            ],
            builtOn: .linuxX86_64Native)
    }

    /// Where the prebuilt's third-party headers sit in its tree, and the
    /// checkout directory each is copied from. The destinations are the
    /// SDK's include links, so its search paths are unchanged.
    static let headerTrees: [(destination: String, checkout: String)] = [
        ("include/hermes/API", "third-party/hermes/API"),
        ("include/hermes/public", "third-party/hermes/public"),
        ("include/hermes/include", "third-party/hermes/include"),
        ("include/folly/folly", "third-party/folly/folly"),
        ("include/glog/src", "third-party/glog/src"),
        ("include/fmt/include", "third-party/fmt/include"),
        ("include/fast_float/include", "third-party/fast_float/include"),
        ("include/double-conversion", "third-party/double-conversion/src"),
        (
            "include/react-cxx-platform",
            "third-party/react-native/packages/react-native/ReactCxxPlatform"
        ),
    ]

    package struct PreparedComponent: Sendable {
        package let component: ComponentDefinition
        package let artifacts: Artifacts
    }

    package struct NativeSDKArtifacts: Sendable {
        package let task: TaskDeclaration
        package let outputs: ArtifactReferenceSet
    }

    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "rn"),
        canonicalName: "react-native",
        directoryName: "react-native",
        aliases: ["rn"])

    package static func prepare(
        in context: RecipeContext,
        native: LinuxHostGraph,
        skia: [NativeLinuxTarget: NativeDependencyArtifacts]
    ) throws -> PreparedComponent {
        let root = context.componentRoot(descriptor)
        let layout = NativeDependencyLayout(cacheRoot: context.cacheRoot)
        var nativeDependencies = NativeDependencyComponent.Contribution()
        var exportRoots: [NativeLinuxTarget: FilePath] = [:]
        let javascript = try installJavaScriptDependencies(
            root: root,
            cacheRoot: context.cacheRoot,
            environment: context.environment)
        let codegen = try generateReactNativeCode(
            root: root,
            cacheRoot: context.cacheRoot,
            dependencies: javascript.workspace,
            environment: context.environment)
        let boost = try provisionBoost(
            root: root,
            cacheRoot: context.cacheRoot,
            environment: context.environment)
        let testTree = try assembleJavaScriptTestTree(
            root: root,
            cacheRoot: context.cacheRoot,
            dependencies: javascript.workspace)
        var tasks = [javascript.task, codegen.task, testTree.task] + boost.tasks
        var bootstrapRoots: Set<TaskID> = []
        var nativeSDKs: [NativeLinuxTarget: ArtifactReferenceSet] = [:]
        let nodeModules = javaScriptWorkspace(cacheRoot: context.cacheRoot)
            .appending("node_modules")
        for architecture in NativeLinuxTarget.builtArchitectures {
            let target = NativeLinuxTarget(architecture: architecture)
            guard let skia = skia[target] else {
                throw ReactNativeRecipeFailure.missingSkia(target)
            }
            let dependency = dependency(for: target)
            let exportRoot = layout.exports(dependency)
            exportRoots[target] = exportRoot
            var hermes: [ReactNativeNativeFlavor: HermesArtifacts] = [:]
            for flavor in ReactNativeNativeFlavor.allCases {
                let build = try buildHermes(
                    root: root,
                    nodeModules: nodeModules,
                    exportRoot: exportRoot,
                    environment: context.environment,
                    target: target,
                    flavor: flavor,
                    dependencies: javascript.workspace,
                    skia: skia.build,
                    builder: native.builder)
                hermes[flavor] = build
            }
            let support = try buildSupportLibraries(
                root: root,
                nodeModules: nodeModules,
                exportRoot: exportRoot,
                environment: context.environment,
                target: target,
                dependencies: javascript.workspace,
                builder: native.builder)
            var cxx: [ReactNativeNativeFlavor: CxxRuntimeArtifacts] = [:]
            for flavor in ReactNativeNativeFlavor.allCases {
                cxx[flavor] = try buildCxxRuntime(
                    root: root,
                    nodeModules: nodeModules,
                    exportRoot: exportRoot,
                    environment: context.environment,
                    target: target,
                    flavor: flavor,
                    dependencies: javascript.workspace,
                    codegen: codegen.output,
                    boost: boost.active,
                    hermes: hermes[flavor]!,
                    support: support,
                    builder: native.builder)
            }
            let builds =
                ReactNativeNativeFlavor.allCases.flatMap {
                    hermes[$0]!.libraries + [hermes[$0]!.compiler.artifact] + cxx[$0]!.outputs
                } + support.libraries
            let prebuilt = try nativeDependencies.add(
                dependency,
                fingerprint: try dependency.fingerprint(repositoryRoot: context.repositoryRoot),
                layout: layout,
                consuming: builds,
                entries: [
                    .init(
                        source: exportRoot.appending("lib"), destination: "lib", selection: .all)
                ]
                    + headerTrees.map {
                        .init(
                            source: root.appending($0.checkout), destination: $0.destination,
                            selection: .headers)
                    })
            let sdk = try publishNativeSDK(
                root: root,
                nodeModules: javaScriptWorkspace(cacheRoot: context.cacheRoot)
                    .appending("node_modules"),
                codegen: codegen.output,
                sdkRoot: native.nativeSDK(for: target),
                target: target,
                dependencies: javascript.workspace,
                boost: boost.active,
                prebuilt: prebuilt.tree)
            tasks += ReactNativeNativeFlavor.allCases.flatMap { [hermes[$0]!.task, cxx[$0]!.task] }
            tasks += [support.task, sdk.task]
            bootstrapRoots.insert(sdk.task.id)
            var outputs = sdk.outputs
            outputs.append(testTree.tree)
            nativeSDKs[target] = outputs
        }
        func producers(_ matches: (String) -> Bool) -> Set<StorageProducer> {
            Set(tasks.compactMap { matches($0.id.rawValue) ? .task($0.id) : nil })
        }
        let javascriptProducers = producers { $0 == "rn.javascript-dependencies" }
        let codegenProducers = producers { $0 == "rn.codegen" }
        let testTreeProducers = producers { $0 == "rn.javascript-test-tree" }
        let boostProducers = producers {
            $0 == "rn.boost-download" || $0 == "rn.boost"
        }
        var storage = [
            StorageDeclaration(
                id: "rn-boost-inputs",
                owner: descriptor.id,
                producers: boostProducers,
                storageClass: .cache,
                root: context.cacheRoot.appending("inputs/react-native/boost"),
                safetyRoot: context.cacheRoot.appending("inputs/react-native"),
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                // The materialized workspace, manifests and installed packages
                // alike: it is one derived working set, and the installer
                // writes all of it.
                id: "rn-javascript-workspace",
                owner: descriptor.id,
                producers: javascriptProducers,
                storageClass: .incremental,
                root: ReactNativeColliderRecipe.javaScriptWorkspace(
                    cacheRoot: context.cacheRoot),
                safetyRoot: context.cacheRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "rn-javascript-test-tree",
                owner: descriptor.id,
                producers: testTreeProducers,
                storageClass: .incremental,
                root: ReactNativeColliderRecipe.javaScriptTestTree(
                    cacheRoot: context.cacheRoot),
                safetyRoot: context.cacheRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "rn-codegen",
                owner: descriptor.id,
                producers: codegenProducers,
                storageClass: .incremental,
                root: ReactNativeColliderRecipe.codegenRoot(
                    cacheRoot: context.cacheRoot),
                safetyRoot: context.cacheRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "rn-javascript-cache",
                owner: descriptor.id,
                producers: javascriptProducers,
                storageClass: .cache,
                root: context.cacheRoot.appending("bun/linux-multiarch"),
                safetyRoot: context.cacheRoot.appending("bun"),
                retentionPolicy: .singleWorkingSet),
        ]
        for architecture in NativeLinuxTarget.builtArchitectures {
            let target = NativeLinuxTarget(architecture: architecture)
            let sdkRoot = native.nativeSDK(for: target)
            storage.append(
                StorageDeclaration(
                    id: "rn-sdk-\(target.identifier)",
                    owner: descriptor.id,
                    producers: producers { $0 == "rn.native-sdk.\(target.identifier)" },
                    storageClass: .published,
                    root: sdkRoot.appending("rn"),
                    safetyRoot: sdkRoot,
                    retentionPolicy: .singleWorkingSet))
            // The builds the prebuilt packages, reached only by
            // `collider build native-deps`.
            let exportRoot = exportRoots[target]!
            storage.append(
                StorageDeclaration(
                    id: "native-builds-\(dependency(for: target).key)",
                    owner: descriptor.id,
                    producers: producers { id in
                        id == "rn.support.\(target.identifier)"
                            || ReactNativeNativeFlavor.allCases.contains {
                                id == "rn.hermes.\($0.rawValue).\(target.identifier)"
                                    || id == "rn.cxx.\($0.rawValue).\(target.identifier)"
                            }
                    },
                    storageClass: .incremental,
                    root: exportRoot,
                    safetyRoot: exportRoot.removingLastComponent(),
                    retentionPolicy: .singleWorkingSet))
        }
        let component = try ComponentDefinition(
            descriptor: descriptor,
            tasks: tasks,
            entrypoints: [
                ComponentEntrypoint(id: .bootstrap, roots: bootstrapRoots)
            ],
            storage: storage)
        return PreparedComponent(
            component: component,
            artifacts: Artifacts(
                nativeSDKs: nativeSDKs, nativeDependencies: nativeDependencies))
    }

    /// The materialized JavaScript workspace. It is derived from the checkout
    /// and lives in declared storage, so no build writes the tree it reads.
    package static func javaScriptWorkspace(cacheRoot: FilePath) -> FilePath {
        cacheRoot.appending("js-workspace")
    }

    /// The installed workspace with every member's sources in place: what
    /// tests bundle and serve React Native applications from. It is separate
    /// from the workspace the native build reads, so a JavaScript change
    /// reaches the tests without reinstalling or rebuilding anything native.
    package static func javaScriptTestTree(cacheRoot: FilePath) -> FilePath {
        cacheRoot.appending("js-test-tree")
    }

    package static func assembleJavaScriptTestTree(
        root: FilePath,
        cacheRoot: FilePath,
        dependencies: ArtifactReference
    ) throws -> (task: TaskDeclaration, tree: ArtifactReference) {
        let output = javaScriptTestTree(cacheRoot: cacheRoot)
        var builder = TaskBuilder(
            id: TaskID(rawValue: "rn.javascript-test-tree"),
            component: ComponentID(rawValue: "rn"))
        builder.consume(dependencies)
        let tree: ArtifactReference = try builder.output(
            "javascript-test-tree",
            path: output,
            validation: .nonEmptyDirectory)
        let task = builder.build(
            inputs: [.sourceCheckout(root)],
            locks: [.checkout("rn-javascript-test-tree")],
            action: try AnyColliderAction(
                AssembleJavaScriptTestTreeAction(
                    root: root,
                    workspace: javaScriptWorkspace(cacheRoot: cacheRoot),
                    output: output)))
        return (task, tree)
    }

    /// Generated JavaScript-side sources, derived from the workspace and the
    /// checkout and therefore stored beside the workspace rather than in the
    /// checkout they are derived from.
    package static func codegenRoot(cacheRoot: FilePath) -> FilePath {
        cacheRoot.appending("codegen")
    }

    package static func installJavaScriptDependencies(
        root: FilePath,
        cacheRoot: FilePath,
        environment: [String: String]
    ) throws -> JavaScriptDependencyArtifacts {
        let packageManifest = root.appending("package.json")
        let lockfile = root.appending("bun.lock")
        // The materialized JavaScript workspace, in declared storage rather
        // than in the checkout it is derived from.
        let workspace = javaScriptWorkspace(cacheRoot: cacheRoot)
        var task = TaskBuilder(
            id: TaskID(rawValue: "rn.javascript-dependencies"),
            component: ComponentID(rawValue: "rn"))
        let installed: ArtifactReference = try task.output(
            "workspace",
            path: workspace,
            validation: .nonEmptyDirectory)
        let cache = cacheRoot.appending("bun/linux-multiarch")
        let declaration = task.build(
            inputs: [
                .file(lockfile),
                .file(packageManifest),
                .sourceCheckout(root),
            ],
            locks: [
                .checkout("rn-javascript-dependencies"),
                .shared(cache.appending(".collider.lock")),
            ],
            action:
                try AnyColliderAction(
                    InstallReactNativeJavaScriptDependenciesAction(
                        root: root,
                        workspace: workspace,
                        cache: cache,
                        environment: environment)))
        return JavaScriptDependencyArtifacts(
            task: declaration,
            workspace: installed)
    }

    package static func generateReactNativeCode(
        root: FilePath,
        cacheRoot: FilePath,
        dependencies: ArtifactReference,
        environment: [String: String]
    ) throws -> ReactNativeCodegenArtifacts {
        let output = codegenRoot(cacheRoot: cacheRoot)
        var builder = TaskBuilder(
            id: TaskID(rawValue: "rn.codegen"),
            component: ComponentID(rawValue: "rn"))
        builder.consume(dependencies)
        let artifact: ArtifactReference = try builder.output(
            "codegen",
            path: output,
            validation: .nonEmptyDirectory)
        let task = builder.build(
            inputs: [
                .file(root.appending("package.json")),
                .file(root.appending("bun.lock")),
            ],
            locks: [.checkout("rn-codegen")],
            action: try AnyColliderAction(
                GenerateReactNativeCodeAction(
                    root: root,
                    nodeModules: javaScriptWorkspace(cacheRoot: cacheRoot)
                        .appending("node_modules"),
                    output: output,
                    environment: environment)))
        return ReactNativeCodegenArtifacts(task: task, output: artifact)
    }

    package static func provisionBoost(
        root: FilePath,
        cacheRoot: FilePath,
        environment: [String: String]
    ) throws -> BoostArtifacts {
        guard let digest = ArtifactDigest(sha256Hex: boostArchiveSHA256),
            let url = URL(
                string:
                    "https://archives.boost.io/release/\(boostVersion)/source/"
                    + boostArchiveName)
        else {
            throw ReactNativeRecipeFailure.invalidBoostSpecification
        }
        let download = try DownloadSpec(
            url: url,
            permittedRedirectOrigins: ["https://archives.boost.io"],
            expectedDigest: digest,
            maximumResponseSize: 200 * 1_024 * 1_024,
            acceptedMediaTypes: [
                "application/gzip",
                "application/octet-stream",
                "application/x-gzip",
            ])
        let boostRoot = cacheRoot.appending("inputs/react-native/boost")
        let archive = boostRoot.appending("downloads/\(boostArchiveName)")
        let generations = boostRoot.appending("generations")
        let candidate = generations.appending(
            ".candidate-\(boostArchiveSHA256)")
        let generation = generations.appending(boostArchiveSHA256)
        let active = generations.appending("current")
        var downloadBuilder = TaskBuilder(
            id: TaskID(rawValue: "rn.boost-download"),
            component: ComponentID(rawValue: "rn"))
        let downloadedArchive: ArtifactReference = try downloadBuilder.output(
            "archive",
            path: archive,
            validation: .regularFile)
        let downloadTask = downloadBuilder.build(
            locks: [.checkout("rn-boost")],
            action:
                try AnyColliderAction(
                    DownloadBoostAction(
                        specification: download,
                        destination: archive)))

        var boostBuilder = TaskBuilder(
            id: TaskID(rawValue: "rn.boost"),
            component: ComponentID(rawValue: "rn"))
        boostBuilder.consume(downloadedArchive)
        // The whole extracted tree, not a file in it: what a task declares is
        // what the product store restores, and a fetched generation holding
        // only `version.hpp` left every other Boost header missing.
        let _: ArtifactReference = try boostBuilder.output(
            "generation",
            path: generation,
            validation: .nonEmptyDirectory)
        let activeArtifact: ArtifactReference = try boostBuilder.output(
            "active-generation",
            path: active,
            validation: .symlinkTarget)
        let boostTask = boostBuilder.build(
            // The archive's digest fixes the extracted tree, so the tool that
            // unpacks it is not an input: a different tar on the host reaches
            // the same headers.
            inputs: [
                .string(
                    name: "boost-version",
                    value: boostVersion)
            ],
            locks: [.checkout("rn-boost")],
            action:
                try AnyColliderAction(
                    ProvisionBoostAction(
                        archive: archive,
                        candidate: candidate,
                        generation: generation,
                        active: active,
                        workingDirectory: root,
                        environment: environment)))
        return BoostArtifacts(
            tasks: [downloadTask, boostTask],
            active: activeArtifact)
    }

    package static func buildHermes(
        root: FilePath,
        nodeModules: FilePath,
        exportRoot: FilePath,
        environment: [String: String],
        target: NativeLinuxTarget,
        flavor: ReactNativeNativeFlavor,
        dependencies: ArtifactReference,
        skia: ArtifactReference,
        builder: LinuxHostConfiguration
    ) throws -> HermesArtifacts {
        let source = root.appending("third-party/hermes")
        let artifacts = exportRoot.appending("\(flavor.libraryRoot)/hermes")
        let combined = artifacts.appending("libhermes_lean_combined.a")
        let hermesc = artifacts.appending("bin/hermesc")
        let sources = ReactNativeNativeSources(root: root, nodeModules: nodeModules)
        let workspaces = ReactNativeBuildWorkspaces(
            component: "hermes-\(flavor.rawValue)",
            target: target,
            builder: builder)
        // Hermes links the ICU Skia builds, from Skia's packaged build: its
        // archive beside Skia's and its headers in Skia's DEPS layout.
        let icuSource = skia.path.appending("include/skia/third_party/externals/icu/source")
        let icuLibraryDirectory = skia.path.appending("lib")
        var taskBuilder = TaskBuilder(
            id: TaskID(rawValue: "rn.hermes.\(flavor.rawValue).\(target.identifier)"),
            component: ComponentID(rawValue: "rn"))
        taskBuilder.consume(builder.environmentRecord)
        taskBuilder.consume(builder.nativeSysroot)
        taskBuilder.consume(dependencies)
        taskBuilder.consume(skia)
        let combinedArtifact: ArtifactReference = try taskBuilder.output(
            "combined-library",
            path: combined,
            validation: .regularFile)
        let compilerArtifact: ExecutableReference = try taskBuilder.executableOutput(
            "compiler",
            path: hermesc)
        let task = taskBuilder.build(
            inputs: [
                .sourceCheckout(source),
                .file(root.appending("../tools/merge-static-archives.sh").lexicallyNormalized()),
            ],
            locks: [.checkout("rn-hermes-\(flavor.rawValue)-\(target.identifier)")],
            action:
                try AnyColliderAction(
                    RunReactNativeNativeBuildAction(
                        artifactRoots: [artifacts],
                        executions: [
                            nativeCMake(
                                source: "\(sources.thirdParty.string)/hermes",
                                build: "\(workspaces.build)/hermes",
                                arguments: [
                                    "-DBUILD_SHARED_LIBS=OFF",
                                    "-DHERMES_BUILD_SHARED_JSI=OFF",
                                    "-DHERMES_BUILD_APPLE_FRAMEWORK=OFF",
                                    "-DHERMES_ENABLE_DEBUGGER=\(flavor.debuggerEnabled ? "ON" : "OFF")",
                                    "-DHERMES_ENABLE_INTL=ON",
                                    "-DJSI_DIR=\(sources.reactNative.string)/ReactCommon/jsi",
                                    "-DICU_FOUND=ON",
                                    "-DICU_INCLUDE_DIRS=\(icuSource.string)/common;\(icuSource.string)/i18n",
                                    "-DICU_LIBRARIES=\(icuLibraryDirectory.string)/libicu.a",
                                ],
                                root: root,
                                nodeModules: nodeModules,
                                environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces,
                                compileDefinitions: [
                                    "U_DISABLE_RENAMING=1",
                                    "U_STATIC_IMPLEMENTATION",
                                ],
                                additionalCXXFlags: [
                                    "-I\(icuSource.string)/common",
                                    "-I\(icuSource.string)/i18n",
                                ],
                                inputs: [
                                    icuSource.appending("common"), icuSource.appending("i18n"),
                                    icuLibraryDirectory,
                                ]),
                            nativeNinja(
                                build: "\(workspaces.build)/hermes",
                                targets: ["hermesvmlean", "jsi", "hermesc"],
                                root: root,
                                nodeModules: nodeModules,
                                environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces,
                                inputs: [
                                    icuSource.appending("common"), icuSource.appending("i18n"),
                                    icuLibraryDirectory,
                                ]),
                            nativeOperation(
                                root: root,
                                nodeModules: nodeModules,
                                builder: builder,
                                command: [
                                    "\(sources.tools.string)/merge-static-archives.sh",
                                    "\(workspaces.build)/hermes",
                                    "\(workspaces.build)/hermes/libhermes_lean_combined.a",
                                    "libgtest",
                                ],
                                environment: environment,
                                target: target,
                                workspaces: workspaces),
                            nativeOperation(
                                root: root,
                                nodeModules: nodeModules,
                                builder: builder,
                                command: [
                                    "bash", "-lc",
                                    "install -d \(artifacts.string)/bin"
                                        + " && install -m 0644"
                                        + " \(workspaces.build)/hermes/libhermes_lean_combined.a"
                                        + " \(artifacts.string)/libhermes_lean_combined.a"
                                        + " && install -m 0755 \(workspaces.build)/hermes/bin/hermesc"
                                        + " \(artifacts.string)/bin/hermesc",
                                ],
                                environment: environment,
                                target: target,
                                workspaces: workspaces,
                                outputs: [artifacts]),
                        ]))
        )
        return HermesArtifacts(
            task: task,
            libraries: [combinedArtifact],
            compiler: compilerArtifact)
    }

    package static func buildSupportLibraries(
        root: FilePath,
        nodeModules: FilePath,
        exportRoot: FilePath,
        environment: [String: String],
        target: NativeLinuxTarget,
        dependencies: ArtifactReference,
        builder: LinuxHostConfiguration
    ) throws -> SupportLibraryArtifacts {
        let artifacts = exportRoot.appending("lib/rn/support")
        let sources = ReactNativeNativeSources(root: root, nodeModules: nodeModules)
        let workspaces = ReactNativeBuildWorkspaces(
            component: "support",
            target: target,
            builder: builder)
        var taskBuilder = TaskBuilder(
            id: TaskID(rawValue: "rn.support.\(target.identifier)"),
            component: ComponentID(rawValue: "rn"))
        taskBuilder.consume(dependencies)
        taskBuilder.consume(builder.environmentRecord)
        taskBuilder.consume(builder.nativeSysroot)
        let fmt: ArtifactReference = try taskBuilder.output(
            "fmt-library",
            path: artifacts.appending("fmt/libfmt.a"),
            validation: .regularFile)
        let conversion: ArtifactReference = try taskBuilder.output(
            "double-conversion-library",
            path: artifacts.appending(
                "double-conversion/src/libdouble-conversion.a"),
            validation: .regularFile)
        let task = taskBuilder.build(
            inputs: [
                .sourceCheckout(root.appending("third-party/fmt")),
                .sourceCheckout(
                    root.appending(
                        "third-party/double-conversion")),
            ],
            locks: [.checkout("rn-support-\(target.identifier)")],
            action:
                try AnyColliderAction(
                    RunReactNativeNativeBuildAction(
                        artifactRoots: [artifacts],
                        executions: [
                            nativeCMake(
                                source: "\(sources.thirdParty.string)/fmt",
                                build: "\(workspaces.build)/fmt",
                                arguments: [
                                    "-DFMT_TEST=OFF", "-DFMT_DOC=OFF", "-DFMT_INSTALL=OFF",
                                ],
                                root: root,
                                nodeModules: nodeModules,
                                environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces),
                            nativeNinja(
                                build: "\(workspaces.build)/fmt",
                                targets: ["fmt"],
                                root: root,
                                nodeModules: nodeModules, environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces),
                            nativeCMake(
                                source: "\(sources.thirdParty.string)/double-conversion",
                                build: "\(workspaces.build)/double-conversion",
                                arguments: [
                                    "-DCMAKE_POLICY_VERSION_MINIMUM=3.5",
                                    "-DCMAKE_EXPORT_NO_PACKAGE_REGISTRY=ON",
                                ],
                                root: root,
                                nodeModules: nodeModules,
                                environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces),
                            nativeNinja(
                                build: "\(workspaces.build)/double-conversion",
                                targets: ["double-conversion"],
                                root: root,
                                nodeModules: nodeModules, environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces),
                            nativeOperation(
                                root: root,
                                nodeModules: nodeModules,
                                builder: builder,
                                command: [
                                    "bash", "-lc",
                                    "install -d \(artifacts.string)/fmt \(artifacts.string)/double-conversion/src"
                                        + " && install -m 0644 \(workspaces.build)/fmt/libfmt.a"
                                        + " \(artifacts.string)/fmt/libfmt.a"
                                        + " && install -m 0644"
                                        + " \(workspaces.build)/double-conversion/src/libdouble-conversion.a"
                                        + " \(artifacts.string)/double-conversion/src/libdouble-conversion.a",
                                ],
                                environment: environment,
                                target: target,
                                workspaces: workspaces,
                                outputs: [artifacts]),
                        ]))
        )
        return SupportLibraryArtifacts(
            task: task,
            libraries: [fmt, conversion])
    }

    package static func buildCxxRuntime(
        root: FilePath,
        nodeModules: FilePath,
        exportRoot: FilePath,
        environment: [String: String],
        target: NativeLinuxTarget,
        flavor: ReactNativeNativeFlavor,
        dependencies: ArtifactReference,
        codegen: ArtifactReference,
        boost: ArtifactReference,
        hermes: HermesArtifacts,
        support: SupportLibraryArtifacts,
        builder: LinuxHostConfiguration
    ) throws -> CxxRuntimeArtifacts {
        let artifacts = exportRoot.appending("\(flavor.libraryRoot)/runtime")
        let sources = ReactNativeNativeSources(root: root, nodeModules: nodeModules)
        let workspaces = ReactNativeBuildWorkspaces(
            component: "runtime-\(flavor.rawValue)",
            target: target,
            builder: builder)
        var taskBuilder = TaskBuilder(
            id: TaskID(rawValue: "rn.cxx.\(flavor.rawValue).\(target.identifier)"),
            component: ComponentID(rawValue: "rn"))
        taskBuilder.consume(builder.environmentRecord)
        taskBuilder.consume(builder.nativeSysroot)
        taskBuilder.consume(dependencies)
        taskBuilder.consume(codegen)
        taskBuilder.consume(boost)
        for library in hermes.libraries + support.libraries {
            taskBuilder.consume(library)
        }
        taskBuilder.consume(hermes.compiler)
        var outputArtifacts: [ArtifactReference] = []
        let generatedGlogHeaders =
            ["logging.h", "raw_logging.h", "stl_logging.h", "vlog_is_on.h"].map {
                artifacts.appending("glog/glog/\($0)")
            }
        let runtimeOutputs =
            [artifacts.appending("glog/libglog.a")]
            + generatedGlogHeaders
            + [
                "libfolly_runtime.a", "libjsi.a", "libreact_native.a", "libworklets.a",
                "libreanimated.a",
                "libreact_cxx_platform.a", "libyogacore.a",
            ].map({ artifacts.appending("reactnative/\($0)") })
        for output in runtimeOutputs {
            let artifact: ArtifactReference = try taskBuilder.output(
                OutputSlotID(rawValue: output.lastComponent?.string ?? "output"),
                path: output,
                validation: .regularFile)
            outputArtifacts.append(artifact)
        }
        let task = taskBuilder.build(
            inputs: [
                .sourceCheckout(root.appending("third-party/glog")),
                .sourceCheckout(root.appending("third-party/folly")),
                .sourceCheckout(root.appending("third-party/fast_float")),
                .sourceCheckout(root.appending("third-party/hermes")),
                .sourceCheckout(root.appending("third-party/react-native")),
                .sourceCheckout(
                    root.appending("../core/swiftpm/cmake/reactnative").lexicallyNormalized()),
            ],
            locks: [.checkout("rn-runtime-\(flavor.rawValue)-\(target.identifier)")],
            action:
                try AnyColliderAction(
                    RunReactNativeNativeBuildAction(
                        artifactRoots: [artifacts],
                        executions: [
                            nativeCMake(
                                source: "\(sources.thirdParty.string)/glog",
                                build: "\(workspaces.build)/glog",
                                arguments: [
                                    "-DCMAKE_POLICY_VERSION_MINIMUM=3.5",
                                    "-DCMAKE_EXPORT_NO_PACKAGE_REGISTRY=ON",
                                    "-DWITH_GFLAGS=OFF", "-DBUILD_TESTING=OFF",
                                    "-DHAVE_EXECINFO_H=0", "-DHAVE_UNWIND_H=0",
                                ],
                                root: root,
                                nodeModules: nodeModules,
                                environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces),
                            nativeNinja(
                                build: "\(workspaces.build)/glog",
                                targets: ["glog"],
                                root: root,
                                nodeModules: nodeModules, environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces),
                            nativeCMake(
                                source: "\(sources.coreCMake.string)",
                                build: "\(workspaces.build)/reactnative",
                                arguments: [
                                    "-DFOLLY_DIR=\(sources.thirdParty.string)/folly",
                                    "-DBOOST_INC=\(boost.path.removingLastComponent().string)/current",
                                    "-DGLOG_INC=\(workspaces.build)/glog",
                                    "-DGLOG_SRC_INC=\(sources.thirdParty.string)/glog/src",
                                    "-DDOUBLE_CONVERSION_SOURCE_DIR=\(sources.thirdParty.string)/double-conversion/src",
                                    "-DFMT_INC=\(sources.thirdParty.string)/fmt/include",
                                    "-DFAST_FLOAT_INC=\(sources.thirdParty.string)/fast_float/include",
                                    "-DJSI_DIR=\(sources.reactNative.string)/ReactCommon/jsi",
                                    "-DRN_ROOT=\(sources.reactNative.string)",
                                    "-DRCXXP_ROOT=\(sources.thirdParty.string)/react-native/packages/react-native/ReactCxxPlatform",
                                    "-DRN_CODEGEN_ROOT=\(sources.reactNative.string)/React/FBReactNativeSpec",
                                    "-DHERMES_DIR=\(sources.thirdParty.string)/hermes",
                                    "-DWORKLETS_ROOT=\(sources.worklets.string)",
                                    "-DREANIMATED_ROOT=\(sources.reanimated.string)",
                                    "-DRN_LIBRARY_CODEGEN_ROOT=\(codegen.path.string)/android/app/build/generated/source/codegen/jni",
                                    "-DNUCLEUS_REACT_NATIVE_DEBUGGER=\(flavor.debuggerEnabled ? "ON" : "OFF")",
                                ],
                                root: root,
                                nodeModules: nodeModules,
                                environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces,
                                inputs: [boost.path.removingLastComponent(), codegen.path]),
                            nativeNinja(
                                build: "\(workspaces.build)/reactnative",
                                targets: [
                                    "folly_runtime", "jsi", "react_native",
                                    "react_cxx_platform", "yogacore", "worklets", "reanimated",
                                ],
                                root: root,
                                nodeModules: nodeModules,
                                environment: environment,
                                target: target,
                                builder: builder,
                                workspaces: workspaces,
                                inputs: [boost.path.removingLastComponent(), codegen.path]),
                            nativeOperation(
                                root: root,
                                nodeModules: nodeModules,
                                builder: builder,
                                command: [
                                    "bash", "-lc",
                                    "install -d \(artifacts.string)/glog/glog \(artifacts.string)/reactnative"
                                        + " && install -m 0644 \(workspaces.build)/glog/libglog.a"
                                        + " \(artifacts.string)/glog/libglog.a"
                                        + " && for header in"
                                        + " logging.h raw_logging.h stl_logging.h"
                                        + " vlog_is_on.h; do"
                                        + " install -m 0644 \(workspaces.build)/glog/glog/$header"
                                        + " \(artifacts.string)/glog/glog/$header; done"
                                        + " && for library in"
                                        + " libfolly_runtime.a libjsi.a libreact_native.a"
                                        + " libreact_cxx_platform.a libyogacore.a"
                                        + " libworklets.a libreanimated.a; do"
                                        + " install -m 0644 \(workspaces.build)/reactnative/$library"
                                        + " \(artifacts.string)/reactnative/$library; done",
                                ],
                                environment: environment,
                                target: target,
                                workspaces: workspaces,
                                outputs: [artifacts]),
                        ]))
        )
        return CxxRuntimeArtifacts(task: task, outputs: outputArtifacts)
    }

    /// The SDK's include and library links: the third-party headers,
    /// libraries, and `hermesc` from the installed prebuilt, Nucleus's own
    /// bridge headers from the checkout, and the JavaScript packages' native
    /// sources and codegen from the materialized workspace.
    package static func publishNativeSDK(
        root: FilePath,
        nodeModules: FilePath,
        codegen: ArtifactReference,
        sdkRoot: FilePath,
        target: NativeLinuxTarget,
        dependencies: ArtifactReference,
        boost: ArtifactReference,
        prebuilt: ArtifactReference
    ) throws -> NativeSDKArtifacts {
        let sdk = sdkRoot.appending("rn")
        let tree = prebuilt.path
        let boostHeaders = sdk.appending("include/boost")
        // One link per top-level header directory: `include/hermes` holds
        // `API`, `public`, and `include`, each a search path.
        var prebuiltHeaders: [String] = []
        for (destination, _) in headerTrees {
            let link = destination.split(separator: "/").prefix(2).joined(separator: "/")
            if !prebuiltHeaders.contains(link) { prebuiltHeaders.append(link) }
        }
        let links: [(String, String)] =
            prebuiltHeaders.map { ($0, tree.appending($0).string) }
            + [
                ("lib", tree.appending("lib").string),
                // glog's generated headers are the same in every flavor.
                (
                    "include/glog-gen",
                    tree.appending(
                        "\(ReactNativeNativeFlavor.release.libraryRoot)/runtime/glog"
                    ).string
                ),
                (
                    "include/react-bridge",
                    root.appending("swiftpm/cmodules/NucleusReactRuntimeCxxBridge").string
                ),
                (
                    "include/react-runtime",
                    root.appending("swift/Sources/NucleusReactRuntime/cxx").string
                ),
                (
                    "include/rn-codegen",
                    nodeModules.appending("react-native/React/FBReactNativeSpec").string
                ),
                ("include/react-native", nodeModules.appending("react-native").string),
                (
                    "include/react-native-worklets",
                    nodeModules.appending("react-native-worklets/Common/cpp").string
                ),
                (
                    "include/react-native-reanimated",
                    nodeModules.appending("react-native-reanimated/Common/cpp").string
                ),
                (
                    "include/react-native-reanimated-native-view",
                    nodeModules.appending("react-native-reanimated/Common/NativeView").string
                ),
                (
                    "include/rn-library-codegen",
                    codegen.path.appending("android/app/build/generated/source/codegen/jni")
                        .string
                ),
            ]
        var builder = TaskBuilder(
            id: TaskID(rawValue: "rn.native-sdk.\(target.identifier)"),
            component: ComponentID(rawValue: "rn"))
        builder.consume(prebuilt)
        builder.consume(dependencies)
        // The library codegen headers are linked, not copied, so the SDK
        // consumes the task that writes them.
        builder.consume(codegen)
        builder.consume(boost)
        // The tree itself, so a build through these links changes identity
        // with the prebuilt rather than only with the links' text.
        var outputs = ArtifactReferenceSet(prebuilt)
        let boostOutput: ArtifactReference = try builder.output(
            OutputSlotID(rawValue: "include/boost"),
            path: boostHeaders,
            validation: .nonEmptyDirectory)
        outputs.append(boostOutput)
        for (name, _) in links {
            let output: ArtifactReference = try builder.output(
                OutputSlotID(rawValue: name),
                path: sdk.appending(name),
                validation: .symlink)
            outputs.append(output)
        }
        let task = builder.build(
            inputs: links.map { .string(name: $0.0, value: $0.1) },
            locks: [
                .shared(sdkRoot.appending(".rn.lock"))
            ],
            action:
                try AnyColliderAction(
                    PublishReactNativeSDKAction(
                        sdk: sdk,
                        boostSource: boost.path,
                        boostHeaders: boostHeaders,
                        links: links))
        )
        return NativeSDKArtifacts(task: task, outputs: outputs)
    }

}

let boostVersion = "1.84.0"
// What is extracted and how deeply it is unwrapped, named once so the identity
// and the command cannot describe different extractions. The identity's bare
// `2` read as a revision marker until the command was consulted.
let boostArchiveMember = "boost_1_84_0/boost"
let boostStrippedComponents = 2
let boostArchiveName = "boost_1_84_0.tar.gz"
let boostArchiveSHA256 =
    "a5800f405508f5df8114558ca9855d2640a2de8f0445f051fa1c7c3383045724"

package enum ReactNativeRecipeFailure: Error, CustomStringConvertible {
    case invalidBoostSpecification
    case missingSkia(NativeLinuxTarget)
    case missingWorkspaces

    package var description: String {
        switch self {
        case .invalidBoostSpecification:
            "the pinned Boost download specification is invalid"
        case .missingSkia(let target):
            "React Native is missing Core's Skia prebuilt for \(target.identifier)"
        case .missingWorkspaces:
            "the React Native workspace manifest declares no workspaces"
        }
    }
}

func commonCMakeArguments(
    _ target: NativeLinuxTarget,
    compileDefinitions: [String] = [],
    additionalCXXFlags: [String] = []
) -> [String] {
    let sysroot = target.sandboxSwiftSDKRoot
    let definitions = compileDefinitions.map { "-D\($0)" }.joined(separator: " ")
    // Compile flags only. `-fuse-ld=lld` lives on the link lines below and
    // nowhere else: CMake forwards these variables to every compile, so a
    // linker flag there costs a `-Wunused-command-line-argument` per
    // translation unit and buys nothing.
    let cxxFlags =
        [
            "-idirafter/usr/include",
            "-idirafter/usr/include/\(target.gnuArchitecture)",
            definitions,
        ] + additionalCXXFlags
    let joinedCXXFlags = cxxFlags.filter { !$0.isEmpty }.joined(separator: " ")
    return [
        "-G", "Ninja",
        "-DCMAKE_BUILD_TYPE=Release",
        "-DCMAKE_POSITION_INDEPENDENT_CODE=ON",
        "-DCMAKE_SYSTEM_NAME=Linux",
        "-DCMAKE_SYSTEM_PROCESSOR=\(target.architecture.rawValue)",
        "-DCMAKE_C_COMPILER=/usr/bin/clang",
        "-DCMAKE_CXX_COMPILER=/usr/bin/clang++",
        "-DCMAKE_C_COMPILER_TARGET=\(target.targetTriple)",
        "-DCMAKE_CXX_COMPILER_TARGET=\(target.targetTriple)",
        "-DCMAKE_ASM_COMPILER_TARGET=\(target.targetTriple)",
        "-DCMAKE_SYSROOT=\(sysroot)",
        "-DCMAKE_C_FLAGS=-idirafter/usr/include -idirafter/usr/include/\(target.gnuArchitecture)",
        "-DCMAKE_CXX_FLAGS=\(joinedCXXFlags)",
        "-DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -L\(target.sandboxSysrootLibraryRoot)",
        "-DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld -L\(target.sandboxSysrootLibraryRoot)",
        "-DCMAKE_C_COMPILER_LAUNCHER=ccache",
        "-DCMAKE_CXX_COMPILER_LAUNCHER=ccache",
    ]
}

/// The persistent build tree and compiler cache of one native React Native
/// build, at their directories in the store.
struct ReactNativeBuildWorkspaces {
    let intermediates: LinuxCommandWorkspace
    let compilerCache: LinuxCommandWorkspace

    init(component: String, target: NativeLinuxTarget, builder: LinuxHostConfiguration) {
        intermediates = builder.workspace(
            PersistentWorkspaceDeclaration(
                identity: PersistentWorkspaceIdentity(
                    key: "rn-\(component)-intermediates",
                    artifactTarget: target.artifactTarget,
                    role: "build"),
                capacityBytes: 100 * 1_024 * 1_024 * 1_024))
        compilerCache = builder.workspace(
            PersistentWorkspaceDeclaration(
                identity: PersistentWorkspaceIdentity(
                    key: "rn-\(component)-ccache",
                    artifactTarget: target.artifactTarget,
                    role: "compiler-cache"),
                capacityBytes: 50 * 1_024 * 1_024 * 1_024,
                retentionPolicy: .toolManagedLimit(maximumBytes: 50 * 1_024 * 1_024 * 1_024)))
    }

    /// The build tree's root.
    var build: String { intermediates.directory.string }
}

/// The checkouts and packages every native React Native build reads.
struct ReactNativeNativeSources {
    let thirdParty: FilePath
    let reactNative: FilePath
    let worklets: FilePath
    let reanimated: FilePath
    let coreCMake: FilePath
    let tools: FilePath

    init(root: FilePath, nodeModules: FilePath) {
        thirdParty = root.appending("third-party")
        reactNative = nodeModules.appending("react-native")
        worklets = nodeModules.appending("react-native-worklets")
        reanimated = nodeModules.appending("react-native-reanimated")
        coreCMake = root.appending("../core/swiftpm/cmake/reactnative").lexicallyNormalized()
        tools = root.appending("../tools").lexicallyNormalized()
    }

    var all: [FilePath] { [thirdParty, reactNative, worklets, reanimated, coreCMake, tools] }
}

func nativeCMake(
    source: String,
    build: String,
    arguments: [String],
    root: FilePath,
    nodeModules: FilePath,
    environment: [String: String],
    target: NativeLinuxTarget,
    builder: LinuxHostConfiguration,
    workspaces: ReactNativeBuildWorkspaces,
    compileDefinitions: [String] = [],
    additionalCXXFlags: [String] = [],
    inputs: [FilePath] = []
) -> LinuxCommand {
    nativeOperation(
        root: root,
        nodeModules: nodeModules,
        builder: builder,
        command: ["cmake", "-S", source, "-B", build]
            + commonCMakeArguments(
                target,
                compileDefinitions: compileDefinitions,
                additionalCXXFlags: additionalCXXFlags) + arguments,
        environment: environment,
        target: target,
        workspaces: workspaces,
        inputs: inputs)
}

func nativeNinja(
    build: String,
    targets: [String],
    root: FilePath,
    nodeModules: FilePath,
    environment: [String: String],
    target: NativeLinuxTarget,
    builder: LinuxHostConfiguration,
    workspaces: ReactNativeBuildWorkspaces,
    inputs: [FilePath] = []
) -> LinuxCommand {
    nativeOperation(
        root: root,
        nodeModules: nodeModules,
        builder: builder,
        command: ["ninja", "-C", build] + targets,
        environment: environment,
        target: target,
        workspaces: workspaces,
        inputs: inputs)
}

/// One command of a native React Native build, run in the third-party
/// checkout with the build tree and compiler cache of `workspaces`.
func nativeOperation(
    root: FilePath,
    nodeModules: FilePath,
    builder: LinuxHostConfiguration,
    command: [String],
    environment: [String: String],
    target: NativeLinuxTarget,
    workspaces: ReactNativeBuildWorkspaces,
    inputs: [FilePath] = [],
    outputs: [FilePath] = []
) -> LinuxCommand {
    let sources = ReactNativeNativeSources(root: root, nodeModules: nodeModules)
    return LinuxCommand(
        artifactTarget: target.artifactTarget,
        environmentRecord: builder.environmentRecordPath,
        executable: .named(command[0]),
        arguments: Array(command.dropFirst()),
        workingDirectory: sources.thirdParty,
        environment: builder.commandEnvironment(
            environment,
            adding: [
                "CCACHE_DIR": workspaces.compilerCache.directory.string,
                "PKG_CONFIG_LIBDIR":
                    "/usr/lib/\(target.gnuArchitecture)/pkgconfig:/usr/share/pkgconfig",
            ]),
        inputs: sources.all + inputs,
        outputs: outputs,
        workspaces: [workspaces.intermediates, workspaces.compilerCache])
}

/// The workspace's members, as the root manifest's `workspaces` patterns
/// name them: each `*` matches one directory, and a member is a matched
/// directory holding a `package.json`. The manifest is the only list, so a
/// new member directory is found without any action changing.
func reactNativeWorkspaceMembers(
    root: FilePath,
    in context: ActionContext
) throws -> [String] {
    let manifest = try JSONSerialization.jsonObject(
        with: Data(try context.files.read(root.appending("package.json"))))
    guard let patterns = (manifest as? [String: Any])?["workspaces"] as? [String] else {
        throw ReactNativeRecipeFailure.missingWorkspaces
    }
    var members: Set<String> = []
    for pattern in patterns {
        var matches = [""]
        for component in pattern.split(separator: "/").map(String.init) {
            matches = matches.flatMap { prefix -> [String] in
                let directory = prefix.isEmpty ? root : root.appending(prefix)
                let children = (try? context.files.listDirectory(directory)) ?? []
                return children.compactMap { child -> String? in
                    guard child.metadata.type == .directory else { return nil }
                    let name = child.path.lastComponent?.string ?? ""
                    guard component == "*" || component == name else { return nil }
                    return prefix.isEmpty ? name : "\(prefix)/\(name)"
                }
            }
        }
        for match in matches {
            let entries = try context.files.listDirectory(root.appending(match))
            if entries.contains(where: {
                $0.path.lastComponent?.string == "package.json"
                    && $0.metadata.type == .regular
            }) {
                members.insert(match)
            }
        }
    }
    return members.sorted()
}
