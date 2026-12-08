import CEFColliderRecipe
import ColliderCore
import ColliderPersistence
import ColliderRuntime
import CompositorColliderRecipe
import CoreColliderRecipe
import Foundation
import LinuxColliderRecipe
import LinuxHostColliderRecipe
import ReactNativeColliderRecipe
import ReleaseGateColliderRecipe
import ShellColliderRecipe
import SwiftAndroidSDKColliderRecipe
import SystemPackage
import VulkanColliderRecipe
import WaylandColliderRecipe

private struct NativeSDKCompilerConfiguration {
    let cFlags: [String]
    let cxxFlags: [String]
    let linkerFlags: [String]
    /// The host directories `linkerFlags` searches.
    let libraryDirectories: [FilePath]
}

package struct ComponentRegistry {
    package let context: WorkspaceContext

    package init(context: WorkspaceContext) {
        self.context = context
    }

    /// Builds the catalog in five typed stages, each consuming only what the
    /// stages before it produced: source inputs, role and toolchain contexts,
    /// prepared recipes, cross-recipe wiring, and the catalog with its routes.
    package func componentCatalog(
        environment environmentOverride: [String: String]? = nil,
        hostAugmentation explicitHostAugmentation: HostCatalogAugmentation? = nil
    ) async throws -> ComponentCatalog {
        let hostAugmentation = explicitHostAugmentation ?? defaultHostCatalogAugmentation
        let inputs = try catalogInputs(environment: environmentOverride)
        let roles = try await roleContexts(inputs)
        let recipes = try prepareRecipes(inputs, roles)
        let wiring = try wire(recipes, inputs, roles)
        return try await assembleCatalog(
            inputs: inputs, roles: roles, recipes: recipes, wiring: wiring,
            hostAugmentation: hostAugmentation)
    }

    /// Stage 1: the environments recipes read and the pinned inputs every
    /// role's contexts are made from.
    private struct CatalogInputs {
        let recipeEnvironment: [String: String]
        let productEnvironment: [String: String]
        let linuxHost: LinuxHostArtifacts
        let androidToolchain: AndroidToolchainVersions
        let androidSDK: SwiftAndroidSDKColliderRecipe.Artifacts
    }

    private func catalogInputs(environment override: [String: String]?) throws -> CatalogInputs {
        var recipeEnvironment = override ?? context.taskEnvironment
        let provenance = context.productProvenanceEnvironment(from: override)
        for name in provenance.keys { recipeEnvironment.removeValue(forKey: name) }
        let store = context.cacheRoot
        return CatalogInputs(
            recipeEnvironment: recipeEnvironment,
            productEnvironment: recipeEnvironment.merging(provenance) { _, value in value },
            linuxHost: try LinuxHostColliderRecipe.prepare(
                repositoryRoot: context.root,
                cacheRoot: store.appending("linux-host"),
                workspaceRoot: store.appending("workspaces"),
                ccache: store.appending("ccache/native"),
                environment: recipeEnvironment),
            androidToolchain: try AndroidToolchainVersions.load(workspaceRoot: context.root),
            // Android compiles on the linux-x86_64 role with the host's
            // swift.org toolchain against swift.org's Android SDK for the
            // same release.
            androidSDK: try SwiftAndroidSDKColliderRecipe.prepare(
                inputsFile: context.layout.swiftSDK.appending("toolchain-inputs.json"),
                cacheRoot: store.appending("swift-android-sdk"),
                ndkRoot: NativeLinuxTarget.androidNDKRoot))
    }

    /// Stage 2: every SwiftPM context a recipe may name, and the Linux host
    /// configuration native commands run under.
    private struct RoleContexts {
        let native: LinuxHostConfiguration
        let buildContexts: [RecipeBuildContextID: SwiftPMInvocation]
        let linuxRelease: [PlatformArchitecture: SwiftPMInvocation]
        let assembler: SwiftPMInvocation
    }

    private func roleContexts(_ inputs: CatalogInputs) async throws -> RoleContexts {
        let native = LinuxHostConfiguration(
            base: inputs.linuxHost.configuration,
            nativeSysroot: inputs.linuxHost.configuration.environmentRecord)
        var buildContexts: [RecipeBuildContextID: SwiftPMInvocation] = [
            .hostDebug: try await context.swiftPMInvocation(),
            .macOSARM64: try await macOSSwiftPMInvocation(),
        ]
        var linuxRelease: [PlatformArchitecture: SwiftPMInvocation] = [:]
        for architecture in NativeLinuxTarget.builtArchitectures {
            let invocation = try await linuxSwiftPMInvocation(
                architecture: architecture, configuration: .release, builder: native)
            linuxRelease[architecture] = invocation
            buildContexts[.linux(architecture, configuration: .release)] = invocation
        }
        let assembler = try await linuxAssemblerSwiftPMInvocation(builder: native)
        buildContexts[.linuxAssembler] = assembler
        for sanitizer in SanitizerKind.allCases {
            buildContexts[
                .linux(
                    NativeLinuxTarget.builder.architecture, configuration: .debug,
                    sanitizer: sanitizer.rawValue)
            ] = try await linuxSwiftPMInvocation(
                sanitizer: sanitizer.rawValue,
                linkerFlags: sanitizer == .undefined ? ["-lubsan"] : [],
                builder: native)
        }
        buildContexts[.androidARM64(apiLevel: inputs.androidToolchain.minimumSDK)] =
            try await androidSwiftPMInvocation(
                toolchain: inputs.androidToolchain, sdk: inputs.androidSDK, builder: native)
        return RoleContexts(
            native: native, buildContexts: buildContexts, linuxRelease: linuxRelease,
            assembler: assembler)
    }

    /// Stage 3: the recipes whose artifacts other recipes consume, prepared
    /// against the Linux host before any target artifacts are wired.
    private struct PreparedRecipes {
        let recipeContext: RecipeContext
        let linuxHost: LinuxHostGraph
        let core: CoreColliderRecipe.ComponentArtifacts
        let wayland: WaylandColliderRecipe.ComponentArtifacts
        let reactNative: ReactNativeColliderRecipe.PreparedComponent
        let cef: ComponentDefinition
    }

    private func prepareRecipes(
        _ inputs: CatalogInputs, _ roles: RoleContexts
    ) throws -> PreparedRecipes {
        let recipeContext = RecipeContext(
            repositoryRoot: context.root,
            cacheRoot: context.cacheRoot,
            buildRoot: context.hostBuildRoot,
            artifactRoot: context.artifactRoot,
            logRoot: context.logRoot,
            environment: inputs.recipeEnvironment,
            identityPathMap: context.identityPathMap,
            buildContexts: roles.buildContexts)
        let linuxHost = LinuxHostGraph(
            builder: roles.native, nativeSDKRoot: context.nativeSDKRoot.removingLastComponent())
        let core = try CoreColliderRecipe.prepare(in: recipeContext, native: linuxHost)
        return PreparedRecipes(
            recipeContext: recipeContext,
            linuxHost: linuxHost,
            core: core,
            wayland: try WaylandColliderRecipe.prepare(in: recipeContext, native: linuxHost),
            reactNative: try ReactNativeColliderRecipe.prepare(
                in: recipeContext, native: linuxHost,
                skiaExternalSources: core.skiaExternalSources,
                icuLibraries: core.linuxICULibraries),
            cef: try CEFColliderRecipe.makeComponent(in: recipeContext, native: linuxHost))
    }

    /// Stage 4: what one recipe's artifacts give another: the native SDKs
    /// every Linux target compiles against, and the runtime artifact lanes.
    private struct CrossRecipeWiring {
        let linuxHost: LinuxHostGraph
        let runtimeArtifact: LinuxRuntimeArtifactConfiguration
    }

    private func wire(
        _ recipes: PreparedRecipes, _ inputs: CatalogInputs, _ roles: RoleContexts
    ) throws -> CrossRecipeWiring {
        var targetArtifacts: [NativeLinuxTarget: ArtifactReferenceSet] = [:]
        for artifacts in [
            recipes.core.nativeSDKs, recipes.reactNative.artifacts.nativeSDKs,
            recipes.wayland.nativeSDKs,
        ] {
            for (target, references) in artifacts {
                targetArtifacts[target, default: ArtifactReferenceSet()]
                    .append(contentsOf: references)
            }
        }
        for architecture in NativeLinuxTarget.builtArchitectures {
            targetArtifacts[
                NativeLinuxTarget(architecture: architecture), default: ArtifactReferenceSet()
            ].append(roles.native.nativeSysroot)
        }
        return CrossRecipeWiring(
            linuxHost: LinuxHostGraph(
                builder: roles.native,
                nativeSDKRoot: context.nativeSDKRoot.removingLastComponent(),
                targetArtifacts: targetArtifacts),
            runtimeArtifact: try runtimeArtifactConfiguration(inputs, roles))
    }

    private func runtimeArtifactConfiguration(
        _ inputs: CatalogInputs, _ roles: RoleContexts
    ) throws -> LinuxRuntimeArtifactConfiguration {
        return LinuxRuntimeArtifactConfiguration(
            lanes: try Dictionary(
                uniqueKeysWithValues: NativeLinuxTarget.builtArchitectures.map {
                    architecture in
                    guard let invocation = roles.linuxRelease[architecture]
                    else {
                        throw WorkspaceFailure.message(
                            "missing Linux release context for "
                                + architecture.rawValue)
                    }
                    let linuxTarget = NativeLinuxTarget(
                        architecture: architecture)
                    let waylandLibraries = context.nativeSDKRoot(
                        for: linuxTarget
                    ).appending("wayland/lib")
                    return (
                        architecture,
                        LinuxRuntimeArtifactLane(
                            runtimeSwiftPM: invocation,
                            artifactRoot: context.artifactRoot.appending(
                                "runtime/linux-\(architecture.rawValue)"),
                            packageRoot: context.artifactRoot.appending(
                                "packages/linux-\(architecture.rawValue)"),
                            packageWorkRoot: context.artifactRoot.appending(
                                "package-work/linux-\(architecture.rawValue)"),
                            productPublicationRoot: context.artifactRoot.appending(
                                "package-publication/linux-"
                                    + architecture.rawValue),
                            qualificationRoot: context.artifactRoot.appending(
                                "package-qualification/linux-"
                                    + architecture.rawValue),
                            targetLibraryRoots:
                                NucleusLinuxABI.targetLibraryRoots(
                                    gnuArchitecture: linuxTarget
                                        .gnuArchitecture)
                                + [
                                    // Wayland is host-owned, so the payload
                                    // does not ship it, but staging still
                                    // resolves every dependency to check
                                    // its architecture, and the native SDK
                                    // is where this build's libwayland is.
                                    waylandLibraries
                                ])
                    )
                }),
            assemblerSwiftPM: roles.assembler,
            packageSourceSnapshotRoot: context.hostBuildRoot.appending(
                "product-source/linux-packages"),
            productStoreRoot: context.artifactRoot.appending(
                "product-store"),
            sessionPackage: context.layout.compositorSessionPackage,
            environmentRecord: roles.native.environmentRecord,
            environment: inputs.productEnvironment,
            buildEnvironment: inputs.recipeEnvironment)
    }

    /// Stage 5: every component, the selection groups, and the routes and
    /// public entrypoints that name them.
    private func assembleCatalog(
        inputs: CatalogInputs,
        roles: RoleContexts,
        recipes: PreparedRecipes,
        wiring: CrossRecipeWiring,
        hostAugmentation: HostCatalogAugmentation
    ) async throws -> ComponentCatalog {
        let recipeContext = recipes.recipeContext
        let native = wiring.linuxHost
        let components = [
            try ColliderStorageComponent.makeComponent(in: context),
            try await ColliderSelfComponent.makeComponent(in: context),
            inputs.linuxHost.component,
            recipes.cef,
            recipes.core.component,
            recipes.reactNative.component,
            recipes.wayland.component,
            inputs.androidSDK.component,
            try BenchmarkColliderRecipe.makeComponent(in: recipeContext, native: native),
            try SanitizerColliderRecipe.makeComponent(in: recipeContext, native: native),
            try ReleaseGateColliderRecipe.makeComponent(in: recipeContext, native: native),
            try ShellColliderRecipe.makeComponent(
                in: recipeContext, developmentRuntime: hostAugmentation.developmentRuntime),
            try LinuxColliderRecipe.makeComponent(
                in: recipeContext, native: native, runtimeArtifact: wiring.runtimeArtifact),
            try CompositorColliderRecipe.makeComponent(in: recipeContext, native: native),
            try VulkanColliderRecipe.makeComponent(in: recipeContext),
        ]
        let core = CoreColliderRecipe.descriptor.id
        let wayland = WaylandColliderRecipe.descriptor.id
        let reactNative = ReactNativeColliderRecipe.descriptor.id
        let linux = LinuxColliderRecipe.descriptor.id
        let shell = ShellColliderRecipe.descriptor.id
        let collider = ColliderSelfComponent.descriptor.id
        let runtime = Set([
            LinuxHostColliderRecipe.descriptor.id,
            core,
            reactNative,
            wayland,
            linux,
            CompositorColliderRecipe.descriptor.id,
            ShellColliderRecipe.descriptor.id,
            VulkanColliderRecipe.descriptor.id,
        ])
        let runtimeSpellings = [
            "tracy", "vulkan", "wayland", "core", "config", "ipc",
            "rn", "compositor", "shell",
        ]
        let linuxBuild = ComponentEntrypointReference(
            component: linux,
            entrypoint: .build)
        let linuxTest = ComponentEntrypointReference(
            component: linux,
            entrypoint: .testDefault)
        // Generated sources are authored: a human adopts what generation
        // produced, so a build proves the committed copy still matches rather
        // than rewriting it. Each component that commits generated sources
        // verifies them in its own test lane.
        let generatedSourceVerifications: [String: ComponentEntrypointReference] = [
            "vulkan": ComponentEntrypointReference(
                component: VulkanColliderRecipe.descriptor.id,
                entrypoint: ComponentEntrypointID.verifyGeneratedSources),
            "wayland": ComponentEntrypointReference(
                component: WaylandColliderRecipe.descriptor.id,
                entrypoint: ComponentEntrypointID.verifyGeneratedSources),
        ]
        var shellBootstrapDestinations = [
            ComponentEntrypointReference(
                component: core,
                entrypoint: .bootstrap),
            ComponentEntrypointReference(
                component: wayland,
                entrypoint: .bootstrap),
            ComponentEntrypointReference(
                component: reactNative,
                entrypoint: .bootstrap),
        ]
        if hostAugmentation.exposesLinuxOperations {
            shellBootstrapDestinations.append(
                ComponentEntrypointReference(
                    component: shell,
                    entrypoint: .bootstrap))
        }
        // A component whose own test lane runs beside the Linux one. The core
        // closure's macOS lane is the only such lane: everything else a
        // component spelling tests is in the Linux package tests.
        let componentTestLanes: [String: ComponentEntrypointReference] = [
            "core": ComponentEntrypointReference(component: core, entrypoint: .testDefault)
        ]
        var routes = runtimeSpellings.flatMap { spelling in
            [
                ComponentEntrypointRoute(
                    spelling: spelling,
                    requestedEntrypoint: .build,
                    destinations: [linuxBuild]),
                ComponentEntrypointRoute(
                    spelling: spelling,
                    requestedEntrypoint: .testDefault,
                    destinations: [linuxTest]
                        + [generatedSourceVerifications[spelling], componentTestLanes[spelling]]
                        .compactMap { $0 }),
            ]
        }
        routes += [
            ComponentEntrypointRoute(
                spelling: "linux-runtime",
                requestedEntrypoint: LinuxEntrypoints.packageRuntime,
                destinations: [
                    ComponentEntrypointReference(
                        component: linux,
                        entrypoint: LinuxEntrypoints.packageRuntime)
                ]),
            ComponentEntrypointRoute(
                spelling: "linux-runtime",
                requestedEntrypoint: .build,
                destinations: [
                    ComponentEntrypointReference(
                        component: linux,
                        entrypoint: LinuxEntrypoints.runtimeArtifact)
                ]),
            ComponentEntrypointRoute(
                spelling: "linux",
                requestedEntrypoint: .bootstrap,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: .bootstrap),
                    ComponentEntrypointReference(
                        component: wayland,
                        entrypoint: .bootstrap),
                ]),
            ComponentEntrypointRoute(
                spelling: "compositor",
                requestedEntrypoint: .bootstrap,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: .bootstrap),
                    ComponentEntrypointReference(
                        component: wayland,
                        entrypoint: .bootstrap),
                    ComponentEntrypointReference(
                        component: reactNative,
                        entrypoint: .bootstrap),
                ]),
            ComponentEntrypointRoute(
                spelling: "shell",
                requestedEntrypoint: .bootstrap,
                destinations: shellBootstrapDestinations),
            ComponentEntrypointRoute(
                spelling: "android",
                requestedEntrypoint: .build,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: CoreEntrypoints.androidBuild)
                ]),
            ComponentEntrypointRoute(
                spelling: "android",
                requestedEntrypoint: .testDefault,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: CoreEntrypoints.androidVerify)
                ]),
            ComponentEntrypointRoute(
                spelling: "macos",
                requestedEntrypoint: .testDefault,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: .testDefault)
                ]),
            ComponentEntrypointRoute(
                spelling: "sdk",
                requestedEntrypoint: .testDefault,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: CoreEntrypoints.sdkConsumer)
                ]),
            ComponentEntrypointRoute(
                spelling: "sdk",
                requestedEntrypoint: .build,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: CoreEntrypoints.sdkExport)
                ]),
            ComponentEntrypointRoute(
                spelling: "sdk-docs",
                requestedEntrypoint: .build,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: CoreEntrypoints.macSDKDocs)
                ]),
            ComponentEntrypointRoute(
                spelling: "android-native",
                requestedEntrypoint: .build,
                destinations: [
                    ComponentEntrypointReference(
                        component: core,
                        entrypoint: CoreEntrypoints.androidNative)
                ]),
            ComponentEntrypointRoute(
                spelling: "gpu-headless",
                requestedEntrypoint: .testDefault,
                destinations: [
                    ComponentEntrypointReference(
                        component: linux,
                        entrypoint: LinuxEntrypoints.testGPUHeadless)
                ]),
            ComponentEntrypointRoute(
                spelling: "gpu-drm",
                requestedEntrypoint: .testDefault,
                destinations: [
                    ComponentEntrypointReference(
                        component: CompositorColliderRecipe.descriptor.id,
                        entrypoint: CompositorEntrypoints.testGPUDRM)
                ]),
            ComponentEntrypointRoute(
                spelling: "loader",
                requestedEntrypoint: .testDefault,
                destinations: [
                    ComponentEntrypointReference(
                        component: linux,
                        entrypoint: ComponentEntrypointID(rawValue: "test.loader"))
                ]),
        ]
        if hostAugmentation.exposesLinuxOperations {
            routes.append(
                ComponentEntrypointRoute(
                    spelling: "tracy",
                    requestedEntrypoint: .bootstrap,
                    destinations: [
                        ComponentEntrypointReference(
                            component: shell,
                            entrypoint: .bootstrap)
                    ]))
        }
        let catalog = ComponentCatalog(
            components: components,
            groups: [
                ComponentSelectionGroup(
                    name: "all",
                    components: runtime.union([collider])),
                ComponentSelectionGroup(name: "runtime", components: runtime),
            ],
            routes: routes,
            publicEntrypoints: publicEntrypoints(
                includeLinuxOperations: hostAugmentation.exposesLinuxOperations,
                includeDevelopmentRuntime: hostAugmentation.developmentRuntime != nil))
        try StorageCatalog.validate(
            catalog.storage,
            forbiddenRemovalRoots: [
                FilePath("/"), context.root,
                context.cacheRoot,
                FilePath(FileManager.default.homeDirectoryForCurrentUser),
            ])
        try StorageCatalog.validateProducers(catalog.storage, tasks: catalog.tasks)
        try StorageCatalog.validateWritableEffects(catalog.storage, tasks: catalog.tasks)
        return catalog
    }

    private func publicEntrypoints(
        includeLinuxOperations: Bool,
        includeDevelopmentRuntime: Bool
    ) -> [ComponentEntrypointRequest] {
        var requests: [ComponentEntrypointRequest] = []
        func expose(
            _ entrypoint: ComponentEntrypointID,
            to spellings: [String]
        ) {
            requests += spellings.map {
                ComponentEntrypointRequest(
                    spelling: $0,
                    entrypoint: entrypoint)
            }
        }

        let runtimeSpellings = [
            "all", "runtime", "linux", "tracy", "vulkan", "wayland",
            "core", "config", "ipc", "rn", "compositor", "shell",
        ]
        expose(
            .build,
            to: runtimeSpellings
                + [
                    "android", "android-native", "cef",
                    "linux-runtime", "sdk", "sdk-docs",
                ])
        expose(
            .testDefault,
            to: runtimeSpellings
                + [
                    "android", "macos", "cef", "gpu-headless",
                    "gpu-drm", "loader", "sdk",
                ])
        expose(.testDefault, to: ["collider"])
        var bootstrapSpellings = [
            "all", "runtime", "linux", "linux-host", "core",
            "react-native", "rn", "wayland", "compositor", "shell",
            "cef",
        ]
        if includeLinuxOperations { bootstrapSpellings.append("tracy") }
        expose(.bootstrap, to: bootstrapSpellings)
        expose(.generate, to: ["vulkan", "wayland"])
        expose(LinuxEntrypoints.packageRuntime, to: ["linux-runtime"])
        if includeDevelopmentRuntime {
            expose(ShellEntrypoints.developmentRuntime, to: ["shell"])
        }
        expose(BenchmarkEntrypoints.run, to: ["benchmark"])
        expose(SanitizerKind.address.entrypoint, to: ["sanitize"])
        expose(SanitizerKind.undefined.entrypoint, to: ["sanitize"])
        expose(SanitizerKind.thread.entrypoint, to: ["sanitize"])
        expose(ReleaseGateEntrypoints.test, to: ["release-gate"])
        expose(CoreEntrypoints.androidBuild, to: ["core"])
        expose(CoreEntrypoints.androidNative, to: ["core"])
        expose(CoreEntrypoints.androidVerify, to: ["core"])
        expose(CoreEntrypoints.sdkRelease, to: ["core"])
        return requests
    }

    func build(
        selection: String?,
        controls: TaskControls
    ) async throws {
        try await checkCEFPrerequisites(selection: selection, controls: controls)
        let catalog = try await componentCatalog()
        try await context.execute(
            catalog: catalog,
            requests: [
                ComponentEntrypointRequest(
                    entrypoint: .build,
                    selection: selection)
            ],
            controls: controls)
    }

    func bootstrap(
        selection: String?,
        controls: TaskControls
    ) async throws {
        try await checkCEFPrerequisites(selection: selection, controls: controls)
        let catalog = try await componentCatalog()
        try await context.execute(
            catalog: catalog,
            requests: [
                ComponentEntrypointRequest(
                    entrypoint: .bootstrap,
                    selection: selection)
            ],
            controls: controls)
    }

    func test(
        selection: String?,
        controls: TaskControls
    ) async throws {
        try await checkCEFPrerequisites(selection: selection, controls: controls)
        let catalog = try await componentCatalog()
        if selection == ReleaseGateColliderRecipe.descriptor.canonicalName {
            try await context.execute(
                catalog: catalog,
                requests: [
                    ComponentEntrypointRequest(
                        entrypoint: ReleaseGateEntrypoints.test,
                        selection: selection)
                ],
                controls: controls)
            return
        }
        var requests = [
            ComponentEntrypointRequest(
                entrypoint: .testDefault,
                selection: selection)
        ]
        if selection == nil || selection == "all" {
            requests.append(
                ComponentEntrypointRequest(
                    entrypoint: ReleaseGateEntrypoints.test,
                    selection: ReleaseGateColliderRecipe.descriptor.canonicalName))
        }
        try await context.execute(
            catalog: catalog,
            requests: requests,
            controls: controls)
    }

    func verify(
        selection: String?,
        controls: TaskControls
    ) async throws {
        try await checkCEFPrerequisites(selection: selection, controls: controls)
        let catalog = try await componentCatalog()
        if Self.verificationCoversEveryLane(selection) {
            // The CEF prerequisite is checked the way the CEF commands check
            // it. `checkCEFPrerequisites` answers only to a selection naming
            // CEF, and this selection names everything, so asking it about
            // "all" skips the check the CEF lane depends on.
            try await checkCEFPrerequisites(
                selection: "cef",
                controls: controls)
        }
        try await context.execute(
            catalog: catalog,
            requests: Self.verificationRequests(selection: selection),
            controls: controls)
    }

    static func verificationCoversEveryLane(_ selection: String?) -> Bool {
        selection == nil || selection == "all"
    }

    /// The entrypoints a verification sweep asks for.
    ///
    /// Separated from executing them because which lanes a sweep covers is a
    /// policy worth stating on its own. Requesting `.build` for CEF without
    /// `.testDefault` left its focused suites absent from the plan
    /// rather than skipped as clean, and nothing anywhere failed to say so.
    static func verificationRequests(
        selection: String?
    ) -> [ComponentEntrypointRequest] {
        var requests = [
            ComponentEntrypointRequest(
                entrypoint: .build,
                selection: selection),
            ComponentEntrypointRequest(
                entrypoint: .testDefault,
                selection: selection),
        ]
        guard verificationCoversEveryLane(selection) else { return requests }
        // The CEF lane answers to its own spelling. `.build` under "all"
        // reaches the runtime components, and no package consumes the CEF
        // binary distribution, so nothing else reaches it. Naming "cef" is
        // what packages it and links its external consumer, and without that
        // the lane is verified by nobody until an application first embeds it.
        requests.append(
            ComponentEntrypointRequest(
                entrypoint: .build,
                selection: "cef"))
        requests.append(
            ComponentEntrypointRequest(
                entrypoint: ReleaseGateEntrypoints.test,
                selection: ReleaseGateColliderRecipe.descriptor.canonicalName))
        // Build a consumer through the SDK URL to exercise SwiftPM's
        // third-party dependency rules on the same revision as the host.
        requests.append(
            ComponentEntrypointRequest(
                entrypoint: .testDefault,
                selection: "sdk"))
        // Packaging belongs to verification rather than after it. Building and
        // testing prove the products compile and behave; packaging is what
        // proves they assemble and qualify into the cohorts actually
        // delivered, and a lane no automated run selects is one whose breakage
        // is found by whoever next tries to ship. It is last because it
        // consumes what the other two produce. The SDK release, its
        // documentation included, is one of those packages: `package sdk`
        // only copies out what the sweep already built.
        requests.append(
            ComponentEntrypointRequest(
                entrypoint: LinuxEntrypoints.packageRuntime,
                selection: "linux-runtime"))
        requests.append(sdkReleaseRequest)
        return requests
    }

    /// The SDK release bundle: the XCFramework, the Linux Skia bundle, and the
    /// documentation, assembled into what publication uploads.
    static let sdkReleaseRequest = ComponentEntrypointRequest(
        entrypoint: CoreEntrypoints.sdkRelease,
        selection: CoreColliderRecipe.descriptor.canonicalName)

    func generate(
        _ selection: String,
        controls: TaskControls
    ) async throws {
        let catalog = try await componentCatalog()
        try await context.execute(
            catalog: catalog,
            requests: [
                ComponentEntrypointRequest(
                    entrypoint: .generate,
                    selection: selection)
            ],
            controls: controls)
    }

    /// Copies what generation produced into the checkout.
    ///
    /// This is the adoption half of the generated-source contract and the only
    /// supported way generated sources enter the checkout. A build cannot do
    /// it: the identity that executes builds is denied write access to the
    /// checkout precisely so that a build cannot rewrite what it reads. So a
    /// build proves the two copies agree, and this makes them agree.
    ///
    /// Writing the checkout is an edit, not an execution, so this takes neither
    /// the execution lease nor a run record. It is the same act as opening the
    /// file and saving it, performed by the account that owns the checkout.
    func adoptGeneratedSources(
        _ selection: String
    ) async throws -> GeneratedSourceAdoption {
        let catalog = try await componentCatalog()
        let components = catalog.components.filter {
            $0.descriptor.canonicalName == selection
                || $0.descriptor.aliases.contains(selection)
        }
        guard !components.isEmpty else {
            throw WorkspaceFailure.message("unknown component: \(selection)")
        }
        let mappings = components.flatMap(\.generatedSources)
        guard !mappings.isEmpty else {
            throw WorkspaceFailure.message(
                "component '\(selection)' commits no generated sources")
        }
        let files = context.runtime.actionFileSystem()
        var adopted: [FilePath] = []
        var current: [FilePath] = []
        for mapping in mappings {
            guard try files.metadata(for: mapping.generated) != nil else {
                throw WorkspaceFailure.message(
                    "generated sources are not in the build store: "
                        + "\(mapping.generated)\n"
                        + "  run 'collider generate \(selection)' first")
            }
            if try files.metadata(for: mapping.committed) != nil,
                try files.contentsEqual(at: mapping.generated, and: mapping.committed)
            {
                current.append(mapping.committed)
                continue
            }
            // Through a sibling so an interrupted adoption leaves either the
            // old tree or the new one, never a half-replaced mixture of both.
            guard let name = mapping.committed.lastComponent?.string else {
                throw WorkspaceFailure.message(
                    "generated source destination has no name: \(mapping.committed)")
            }
            let staging = mapping.committed.removingLastComponent()
                .appending("\(name).collider-adopting")
            try files.remove(staging)
            try files.copyTree(from: mapping.generated, to: staging)
            try files.remove(mapping.committed)
            try files.move(from: staging, to: mapping.committed)
            adopted.append(mapping.committed)
        }
        return GeneratedSourceAdoption(
            component: selection,
            adopted: adopted.map(\.string),
            current: current.map(\.string))
    }

    func packageLinuxRuntime(controls: TaskControls) async throws {
        let catalog = try await componentCatalog()
        try await context.execute(
            catalog: catalog,
            requests: [
                ComponentEntrypointRequest(
                    entrypoint: LinuxEntrypoints.packageRuntime,
                    selection: "linux-runtime")
            ],
            controls: controls)
    }

    /// Copies the SDK release bundle to `output`, which protected main uploads
    /// for the publication job. The verification sweep builds the bundle, so
    /// after one this plans only clean tasks; run alone, it builds what the
    /// bundle needs first. The bundle stays in the build store; the copy is
    /// the only thing that leaves it.
    func packageSDK(output: FilePath, controls: TaskControls) async throws {
        let catalog = try await componentCatalog()
        guard
            let release = catalog.tasks.first(where: { $0.id == CoreTaskIDs.sdkRelease }),
            release.outputs.count == 1
        else {
            throw WorkspaceFailure.message("the SDK release is not in this catalog")
        }
        try await context.execute(
            catalog: catalog,
            requests: [Self.sdkReleaseRequest],
            controls: controls)
        guard !controls.dryRun else { return }
        let files = context.runtime.actionFileSystem()
        if try files.metadataWithoutFollowingSymlinks(for: output) != nil {
            throw WorkspaceFailure.message("the SDK release destination exists: \(output)")
        }
        try files.copyTree(from: release.outputs[0].path, to: output)
        try context.console.diagnostic(
            "SDK release → \(CommandConsole.render(path: output.string))")
    }

    func runAndroid(
        _ entrypoint: ComponentEntrypointID,
        controls: TaskControls
    ) async throws {
        let catalog = try await componentCatalog()
        try await context.execute(
            catalog: catalog,
            requests: [
                ComponentEntrypointRequest(
                    entrypoint: entrypoint,
                    selection: CoreColliderRecipe.descriptor.canonicalName)
            ],
            controls: controls)
    }

    private func checkCEFPrerequisites(
        selection: String?,
        controls: TaskControls
    ) async throws {
        guard !controls.dryRun,
            selection == "cef"
        else { return }
        try await WorkspaceDoctor(context: context).run(
            scope: .cef,
            dryRun: false,
            quiet: true)
    }

    package func shellDevelopmentRuntimeConfiguration(
        selection: RuntimeBuildSelection
    ) async throws -> ShellDevelopmentRuntimeConfiguration {
        let swiftPM = try await context.swiftPMInvocation(
            configuration: selection.optimization == .debug ? .debug : .release,
            sanitizer: selection.sanitizer?.rawValue,
            cFlags: selection.tracy ? ["-DTRACY_ENABLE"] : [],
            linkerFlags: selection.sanitizer == .undefined ? ["-lubsan"] : [])
        return ShellDevelopmentRuntimeConfiguration(
            swiftPM: swiftPM,
            runtime: context.layout.developmentRuntime,
            sessionPackage: context.layout.compositorSessionPackage,
            buildMetadata: selection.metadata,
            environment: context.taskEnvironment)
    }

    func linuxSwiftPMInvocation(
        architecture: PlatformArchitecture = .x86_64,
        triple: String? = nil,
        artifactTarget: ArtifactTarget? = nil,
        configuration: SwiftBuildConfiguration = .debug,
        sanitizer: String? = nil,
        linkerFlags additionalLinkerFlags: [String] = [],
        builder: LinuxHostConfiguration
    ) async throws -> SwiftPMInvocation {
        let root = context.layout.root
        let target = NativeLinuxTarget(architecture: architecture)
        let resolvedTriple = triple ?? target.targetTriple
        let resolvedArtifactTarget = artifactTarget ?? target.artifactTarget
        let sourceID = try LinuxToolchainPin.load(
            from: context.layout.swiftSDK.appending("toolchain-inputs.json")
        ).compilerIdentity
        let toolchainIdentity = "nucleus-linux-build-\(sourceID)-\(architecture.rawValue)"
        // C and C++ targets import Swift annotations from <swift/bridging>,
        // which ships in the toolchain rather than the system include path.
        let swiftIncludeRoot = NativeLinuxTarget.swiftToolchainRoot.appending("usr/include")
        let nativeSDK = context.nativeSDKRoot(for: target)
        let waylandSDK = nativeSDK.appending("wayland")
        let swiftPMRoot = context.cacheRoot.appending(
            "swiftpm/\(target.identifier)")
        let targetRuntimeLibraryDirectory = "/usr/lib/\(target.gnuArchitecture)"
        let hostSwiftRuntimeLibraryDirectory = "/opt/swift/usr/lib/swift/linux"
        // A debug build links the development build of React Native, which
        // DevTools attaches to; a release build links what applications ship.
        let nativeCompiler = nativeSDKCompilerConfiguration(
            nativeSDK: nativeSDK,
            flavor: configuration == .release ? .release : .development)
        let execution = SwiftPMExecution(
            platform: .linuxBuild,
            artifactTarget: resolvedArtifactTarget,
            environment: builder.commandEnvironment(
                [:],
                adding: [
                    "NUCLEUS_NATIVE_SDK_ROOT": nativeSDK.string,
                    "NUCLEUS_REACT_TEST_TREE": ReactNativeColliderRecipe.javaScriptTestTree(
                        cacheRoot: context.cacheRoot
                    ).string,
                    "NUCLEUS_TARGET_LIBRARY_PATH": [
                        hostSwiftRuntimeLibraryDirectory,
                        waylandSDK.appending("lib").string,
                        "/lib/\(target.gnuArchitecture)",
                        "/usr/lib/\(target.gnuArchitecture)",
                    ].joined(separator: ":"),
                    "LD_LIBRARY_PATH": [
                        hostSwiftRuntimeLibraryDirectory,
                        waylandSDK.appending("lib").string,
                    ].joined(separator: ":"),
                    "PKG_CONFIG_PATH":
                        "/usr/lib/\(target.gnuArchitecture)/pkgconfig:/usr/share/pkgconfig",
                    "VK_DRIVER_FILES": "/usr/share/vulkan/icd.d/lvp_icd.json",
                    "VK_ICD_FILENAMES": "/usr/share/vulkan/icd.d/lvp_icd.json",
                ]
            ).filter { $0.key != "PATH" },
            inputArtifacts: [builder.environmentRecord],
            dependencyCache: context.cacheRoot.appending("swiftpm-user/cache"))
        return try await context.swiftPMInvocation(
            buildSystem: .swiftbuild,
            configuration: configuration,
            sanitizer: sanitizer,
            cFlags: nativeCompiler.cFlags + [
                "-I\(waylandSDK.appending("include").string)",
                "-I\(swiftIncludeRoot.string)",
            ],
            cxxFlags: nativeCompiler.cxxFlags + [
                "-I\(waylandSDK.appending("include").string)",
                "-I\(swiftIncludeRoot.string)",
            ],
            linkerFlags: nativeCompiler.linkerFlags + [
                "-L\(waylandSDK.appending("lib").string)",
                "-L\(targetRuntimeLibraryDirectory)",
            ] + additionalLinkerFlags,
            linkedLibraryDirectories: nativeCompiler.libraryDirectories,
            toolsets: [root.appending("swift-sdk/linux-builder-toolset.json")],
            target: .host(identity: resolvedTriple),
            execution: execution,
            toolchainIdentity: toolchainIdentity,
            scratchRoot: swiftPMRoot,
            swiftExecutable: .path("/opt/swift/usr/bin/swift"))
    }

    private func linuxAssemblerSwiftPMInvocation(
        builder: LinuxHostConfiguration
    ) async throws -> SwiftPMInvocation {
        let sourceID = try LinuxToolchainPin.load(
            from: context.layout.swiftSDK.appending("toolchain-inputs.json")
        ).compilerIdentity
        let execution = SwiftPMExecution(
            platform: .linuxBuild,
            artifactTarget: .linuxBuild,
            environment: [
                "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux",
                "PKG_CONFIG_PATH": context.layout.swiftSDK.appending("pkgconfig").string,
            ],
            inputArtifacts: [builder.environmentRecord],
            dependencyCache: context.cacheRoot.appending("swiftpm-user/cache"))
        return try await context.swiftPMInvocation(
            packageRoot: context.layout.root.appending("collider"),
            configuration: .release,
            debugInformationFormat: SwiftDebugInformationFormat.none,
            swiftFlags: ["-use-ld=lld"],
            target: .host(identity: NativeLinuxTarget.builder.targetTriple),
            execution: execution,
            toolchainIdentity: "nucleus-linux-build-\(sourceID)-assembler",
            scratchRoot: context.cacheRoot.appending("swiftpm-tools/runtime-assembler"),
            swiftExecutable: .path("/opt/swift/usr/bin/swift"))
    }

    /// Android builds on the Linux role, which cross-compiles with the NDK.
    package func androidSwiftPMInvocation(
        toolchain: AndroidToolchainVersions,
        sdk: SwiftAndroidSDKColliderRecipe.Artifacts,
        builder: LinuxHostConfiguration
    ) async throws -> SwiftPMInvocation {
        let swiftIncludeRoot = NativeLinuxTarget.swiftToolchainRoot.appending("usr/include")
        let nativeSDK = context.nativeSDKRoot(named: "android-arm64")
        let nativeCompiler = nativeSDKCompilerConfiguration(
            nativeSDK: nativeSDK,
            flavor: .release)
        let swiftCxxLibraries = sdk.sdkRoot.path.appending(
            "\(sdk.bundleID).artifactbundle/swift-android/"
                + "swift-resources/usr/lib/swift-aarch64/android")
        return try await context.swiftPMInvocation(
            configuration: .release,
            swiftFlags: ["-disable-cmo"],
            cFlags: nativeCompiler.cFlags
                + ["-I\(swiftIncludeRoot.string)"],
            cxxFlags: nativeCompiler.cxxFlags
                + ["-I\(swiftIncludeRoot.string)"],
            linkerFlags: nativeCompiler.linkerFlags
                + ["-L\(swiftCxxLibraries.string)"],
            linkedLibraryDirectories: nativeCompiler.libraryDirectories,
            staticSwiftStandardLibrary: true,
            target: .swiftSDK(
                name: sdk.bundleID,
                targetTriple: "aarch64-unknown-linux-android\(toolchain.minimumSDK)"),
            execution: SwiftPMExecution(
                platform: .linuxBuild,
                artifactTarget: .androidARM64(apiLevel: toolchain.minimumSDK),
                environment: builder.commandEnvironment(
                    [:], adding: ["LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux"]
                ).filter { $0.key != "PATH" },
                inputArtifacts: [builder.environmentRecord],
                dependencyCache: context.cacheRoot.appending("swiftpm-user/cache")),
            toolchainIdentity: "\(sdk.snapshot)-android",
            swiftExecutable: .path(NativeLinuxTarget.swiftToolchainRoot.appending("usr/bin/swift")))
    }

    /// The flags that compile and link against a native SDK, with React
    /// Native's `flavor` of Hermes and ReactCommon.
    private func nativeSDKCompilerConfiguration(
        nativeSDK: FilePath,
        flavor: ReactNativeNativeFlavor
    ) -> NativeSDKCompilerConfiguration {
        let root = context.layout.root
        let render = nativeSDK.appending("render")
        let rn = nativeSDK.appending("rn")
        let reactNative = rn.appending("include/react-native")
        let reactCommon = reactNative.appending("ReactCommon")
        // Skia's source root, for the part of it that is materialized rather
        // than checked out. Skia's own tree spells a vendored header from this
        // root -- `third_party/externals/icu/source/common/unicode/uchar.h` --
        // and so does the Nucleus text backend built against it, which is what
        // makes the root itself a search path rather than only the directories
        // under it. Named by the recipe that materializes them, because a
        // second spelling of the same layout is a second thing to keep true.
        let skiaSources = CoreColliderRecipe.skiaMaterializationRoot(
            cacheRoot: context.cacheRoot)
        let externals = skiaSources.appending("third_party/externals")
        let icu = externals.appending("icu/source")
        let includeDirectories = [
            root.appending("react-native/swiftpm/cmodules/NucleusReactRuntimeCxxBridge"),
            root.appending("react-native/swift/Sources/NucleusReactRuntime/cxx/include"),
            root.appending("core/render-cxx/skia/include"),
            // Ahead of the staged Skia link, and that order is load-bearing.
            // The link resolves to the checkout, where externals from before
            // they were materialized elsewhere may still sit; a host
            // compilation reads real directories rather than a container's
            // mounts, so it would find that copy first. Searching the root
            // that is written ahead of the link that is not settles which tree
            // a root-relative include reaches, and this root can shadow
            // nothing else: what is materialized under it is what DEPS names,
            // and no include here is spelled from any of those but
            // `third_party/externals`.
            skiaSources,
            render.appending("include/skia"),
            render.appending("include/skia/src"),
            render.appending("include/skia/include/third_party/vulkan"),
            render.appending("include/skia/src/gpu/vk/vulkanmemoryallocator"),
            // Left where the paths these replace sat, after Skia's own
            // vendored Vulkan headers. Skia checks a copy of the Khronos
            // headers into `include/third_party/vulkan/vulkan` under the same
            // names DEPS fetches into `vulkan-headers`, so their order decides
            // which copy every Vulkan include resolves to. Moving them is a
            // change to that answer, not to where a directory is read from.
            externals.appending("vulkanmemoryallocator/include"),
            externals.appending("vulkan-headers/include"),
            rn.appending("include"),
            reactCommon.appending("jsi"),
            rn.appending("include/hermes/API"),
            rn.appending("include/hermes/public"),
            rn.appending("include/hermes/include"),
            rn.appending("include/folly"),
            rn.appending("include/boost"),
            rn.appending("include/glog-gen"),
            rn.appending("include/glog/src"),
            rn.appending("include/fmt/include"),
            rn.appending("include/fast_float/include"),
            rn.appending("include/rn-codegen"),
            rn.appending("include/rn-codegen/FBReactNativeSpec"),
            rn.appending("include/react-native-worklets"),
            rn.appending("include/react-native-reanimated"),
            rn.appending("include/react-native-reanimated-native-view"),
            rn.appending("include/rn-library-codegen"),
            reactNative,
            reactNative.appending("React"),
            rn.appending("include/react-cxx-platform"),
            reactCommon,
            reactCommon.appending("callinvoker"),
            reactCommon.appending("jsiexecutor"),
            reactCommon.appending("yoga"),
            reactCommon.appending("runtimeexecutor"),
            reactCommon.appending("react/nativemodule/core"),
            reactCommon.appending("react/renderer/components/view/platform/cxx"),
            reactCommon.appending("react/renderer/components/scrollview/platform/cxx"),
            reactCommon.appending("react/renderer/components/textinput/platform/ios"),
            reactCommon.appending("react/renderer/graphics/platform/cxx"),
            reactCommon.appending("react/renderer/imagemanager"),
            reactCommon.appending("react/renderer/imagemanager/platform/cxx"),
            reactCommon.appending("react/utils/platform/cxx"),
            reactCommon.appending("react/renderer/components/text/platform/cxx"),
            reactCommon.appending("react/renderer/textlayoutmanager/platform/cxx"),
            reactCommon.appending("reactperflogger"),
            // The ReactCommon modules that publish an umbrella header in a
            // `React/` directory, which React Native's own headers include as
            // `<React/Module.h>`: each module directory is an include root, as
            // React Native's CMake declares it. The React Native CMake build
            // finds the same directories by glob.
            reactCommon.appending("cxxreact"),
            reactCommon.appending("react/bridging"),
            reactCommon.appending("react/debug"),
            reactCommon.appending("react/renderer/componentregistry"),
            reactCommon.appending("react/renderer/components/image"),
            reactCommon.appending("react/renderer/components/view"),
            reactCommon.appending("react/renderer/core"),
            reactCommon.appending("react/renderer/debug"),
            reactCommon.appending("react/renderer/graphics"),
            reactCommon.appending("react/renderer/mapbuffer"),
            reactCommon.appending("react/timing"),
            reactCommon.appending("react/utils"),
        ]
        let icuIncludeFlags = [icu.appending("common"), icu.appending("i18n")]
            .flatMap { ["-iquote", $0.string] }
        let includeFlags = includeDirectories.map { "-I\($0.string)" }
        let libraryDirectories = [
            render.appending("lib/skia-graphite"),
            render.appending("lib/skia-graphite-android-arm64"),
            rn.appending("\(flavor.libraryRoot)/hermes"),
            rn.appending("\(flavor.libraryRoot)/runtime/reactnative"),
            rn.appending("\(flavor.libraryRoot)/runtime/glog"),
            rn.appending("lib/rn/support/fmt"),
            rn.appending("lib/rn/support/double-conversion/src"),
        ]
        let flavorDefinitions = flavor.compileDefinitions.map { "-D\($0)" }
        return NativeSDKCompilerConfiguration(
            cFlags: flavorDefinitions + icuIncludeFlags
                + includeFlags,
            cxxFlags: flavorDefinitions + icuIncludeFlags
                + includeFlags,
            linkerFlags: libraryDirectories.map { "-L\($0.string)" },
            libraryDirectories: libraryDirectories)
    }

    /// The macOS host build against the Metal render SDK.
    ///
    /// Skia's headers arrive through the SDK's include links, which resolve to
    /// this checkout, and their root-relative vendored includes through the
    /// materialized DEPS root, searched first for the reason the container
    /// contexts give. Both are system directories: third-party headers held to
    /// the host compiler's warnings would fail a build that treats them as
    /// errors, for code Nucleus does not own.
    private func macOSSwiftPMInvocation() async throws -> SwiftPMInvocation {
        let render = context.nativeSDKRoot(
            named: CoreColliderRecipe.macOSNativeSDKName
        ).appending("render")
        let skiaSources = CoreColliderRecipe.skiaMaterializationRoot(
            cacheRoot: context.cacheRoot)
        let includeFlags = [
            skiaSources,
            render.appending("include/skia"),
            render.appending("include/skia/src"),
        ].flatMap { ["-isystem", $0.string] }
        let skiaLibraries = render.appending("lib/skia-graphite")
        return try await context.swiftPMInvocation(
            cFlags: includeFlags,
            cxxFlags: includeFlags,
            linkerFlags: ["-L\(skiaLibraries.string)"],
            linkedLibraryDirectories: [skiaLibraries])
    }

}

/// `path` cut to two components below `root`, or `path` where it is already
/// that shallow, never stopping on a package root.
///
/// Widening rests on a target's siblings being more of the same. That holds
/// inside a source directory and fails at a package root, which is where
/// `.build` and `.git` sit. Widening `collider/engine/Sources/ColliderCore` to
/// `collider/engine` mounted 51,514 files of host SwiftPM output -- the exact
/// category established as unable to be an input to any build -- so a
/// candidate landing on a package root takes one more component instead.
///
/// Package roots come from the resolved graph's manifests rather than from
/// probing for build output, so the mount set stays a function of what the
/// package declares rather than of the filesystem it was planned against.
/// A path's components without constructing a `FilePath.ComponentView`.
///
/// That view validates itself on construction by rebuilding an entire path, so
/// a debug build pays a path construction for every decomposition -- and this
/// file decomposes every candidate, every include path, and every link, several
/// times over. Splitting the string does the same job for the absolute,
/// already-normalized paths these comparisons run on.
private func pathComponents(_ path: FilePath) -> [String] {
    path.string.split(separator: "/").map(String.init)
}

private func coalesced(
    _ path: FilePath,
    components: [String],
    under root: FilePath,
    rootComponents: [String],
    avoiding packageRoots: Set<[String]>
) -> (components: [String], path: FilePath) {
    guard components.starts(with: rootComponents) else { return (components, path) }
    let relative = components.dropFirst(rootComponents.count)
    var depth = 2
    while depth < relative.count {
        let candidate = rootComponents + relative.prefix(depth)
        if !packageRoots.contains(candidate) {
            // Built once, and only for the depth that answered.
            return (candidate, relative.prefix(depth).reduce(root) { $0.appending($1) })
        }
        depth += 1
    }
    return (components, path)
}
