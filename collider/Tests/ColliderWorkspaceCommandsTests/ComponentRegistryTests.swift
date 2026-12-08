import ColliderCore
import ColliderPersistence
import ColliderPlanning
import ColliderRuntime
import ColliderSwiftPM
import ColliderTesting
import CompositorColliderRecipe
import CoreColliderRecipe
import Foundation
import LinuxColliderRecipe
import LinuxPackageContracts
import LinuxHostColliderRecipe
import ReactNativeColliderRecipe
import ReleaseGateColliderRecipe
import ShellColliderRecipe
import SwiftAndroidSDKColliderRecipe
import Synchronization
import SystemPackage
import Testing
import VulkanColliderRecipe
import WaylandColliderRecipe

@testable import ColliderWorkspaceCommands

private let fixtureSwiftPackageRoot = FilePath("/workspace")

@Test func linuxRuntimePublicationUsesOnlyDeclaredFilesystemInputs() async throws {
    let root = FilePath("/workspace")
    func invocation(packageRoot: FilePath, scratch: String) -> SwiftPMInvocation {
        SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: packageRoot, configuration: .release,
                target: .host(identity: "x86_64-unknown-linux-gnu"),
                toolchainIdentity: "fixture",
                execution: SwiftPMExecution(
                    platform: .linuxX86_64Native, artifactTarget: .linuxX86_64)),
            scratchPath: FilePath(scratch))
    }
    let artifactRoot = FilePath("/cache/runtime-artifact")
    let session = root.appending("compositor/packages/session")
    let runtime = invocation(packageRoot: root, scratch: "/cache/runtime")
    let action = try PublishLinuxRuntimeArtifactAction(
        runtimeSwiftPM: runtime,
        assemblerSwiftPM: invocation(
            packageRoot: root.appending("collider"), scratch: "/cache/assembler"),
        architecture: .x86_64, targetLibraryRoots: [], artifactRoot: artifactRoot,
        generationsRoot: artifactRoot.appending("generations"),
        packageManifestsRoot: artifactRoot.appending("package-manifests"),
        rollbackGenerationCount: 1, sessionPackage: session,
        environmentRecord: "/cache/host-environment", environment: [:])
    let effects = action.requirements.effects
    #expect(effects.contains(ActionEffect(.readWrite, scope: .output(artifactRoot))))
    #expect(effects.contains(ActionEffect(.read, scope: .input(session))))
    #expect(effects.contains(ActionEffect(.read, scope: .input(runtime.productsDirectory))))
    #expect(!effects.contains(ActionEffect(.read, scope: .input(root))))
    let command = try #require(
        try await actionCommands(in: AnyColliderAction(action)).first)
    #expect(command.workingDirectory == artifactRoot)
    #expect(command.arguments.contains(session.string))
}

// The materialized JavaScript workspace and codegen output live in the cache
// rather than the checkout, so fixtures resolve them exactly as the recipe does.
private let fixtureJavaScriptWorkspace =
    ReactNativeColliderRecipe
    .javaScriptWorkspace(cacheRoot: FilePath("/cache"))
private let fixtureCodegenRoot =
    ReactNativeColliderRecipe
    .codegenRoot(cacheRoot: FilePath("/cache"))
private let fixtureRepositoryRoot = FilePath(
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent().path)
/// Builds the fixture catalog once for the whole suite. Constructing it now
/// suspends, so tests share the in-flight construction rather than a lock held
/// across it.
private struct FixtureWorkspace: Sendable {
    let context: WorkspaceContext
    let catalog: ComponentCatalog
}

private actor SharedFixtureCatalog {
    static let shared = SharedFixtureCatalog()
    private var construction: Task<FixtureWorkspace, any Error>?

    func workspace() async throws -> FixtureWorkspace {
        if let construction { return try await construction.value }
        let construction = Task {
            let context = WorkspaceContext(
                root: fixtureRepositoryRoot,
                environment: [:],
                runtime: ColliderRuntime())
            return FixtureWorkspace(
                context: context,
                catalog: try await ComponentRegistry(context: context)
                    .componentCatalog(hostAugmentation: HostCatalogAugmentation.none))
        }
        self.construction = construction
        do {
            return try await construction.value
        } catch {
            self.construction = nil
            throw error
        }
    }
}

private func sharedFixtureCatalog() async throws -> ComponentCatalog {
    try await SharedFixtureCatalog.shared.workspace().catalog
}

private struct RelocatableStorageSignature: Equatable {
    let id: String
    let owner: String
    let producers: [String]
    let storageClass: StorageClass
    let root: String
    let safetyRoot: String
    let retentionPolicy: StorageRetentionPolicy
    let activeGenerationLink: String?
    let interruptedCandidateNaming: String?
}

private func selectedTasks(
    in catalog: ComponentCatalog,
    entrypoint: ComponentEntrypointID,
    selection: String?
) throws -> [TaskID] {
    try ColliderPlanner().selectedTasks(
        in: catalog,
        requests: [
            ComponentEntrypointRequest(entrypoint: entrypoint, selection: selection)
        ])
}

private func selectedTestTasks(
    in catalog: ComponentCatalog,
    selection: String?
) throws -> [TaskID] {
    var requests = [
        ComponentEntrypointRequest(entrypoint: .testDefault, selection: selection)
    ]
    if selection == nil || selection == "all" {
        requests.append(
            ComponentEntrypointRequest(
                spelling: "release-gate",
                entrypoint: ReleaseGateEntrypoints.test))
    }
    return try ColliderPlanner().selectedTasks(in: catalog, requests: requests)
}

@Test
func normalizedRootVerbsResolveTheRetiredDomainOperations() async throws {
    let catalog = try await sharedFixtureCatalog()

    #expect(
        try selectedTasks(in: catalog, entrypoint: .build, selection: "android-native")
            == selectedTasks(
                in: catalog,
                entrypoint: CoreEntrypoints.androidNative,
                selection: CoreColliderRecipe.descriptor.canonicalName))
    #expect(
        try selectedTasks(in: catalog, entrypoint: .testDefault, selection: "android")
            == selectedTasks(
                in: catalog,
                entrypoint: CoreEntrypoints.androidVerify,
                selection: CoreColliderRecipe.descriptor.canonicalName))
    #expect(
        try selectedTasks(in: catalog, entrypoint: .testDefault, selection: "android")
            .contains(CoreTaskIDs.androidBuild))
}

@Test func macOSCacheOwnershipIgnoresProcessWideXDGOverrides() async throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-storage-relocation-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let home = temporary.appendingPathComponent("home", isDirectory: true)
    let overriddenCache = temporary.appendingPathComponent(
        "overridden-cache", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: overriddenCache,
        withIntermediateDirectories: true)
    let defaultContext = WorkspaceContext(
        root: fixtureRepositoryRoot,
        environment: ["HOME": home.path],
        runtime: ColliderRuntime())
    let overriddenContext = WorkspaceContext(
        root: fixtureRepositoryRoot,
        environment: [
            "HOME": home.path,
            "XDG_CACHE_HOME": overriddenCache.path,
        ],
        runtime: ColliderRuntime())
    // Two independent catalogs, built at once for the same reason.
    async let defaultCatalogTask = ComponentRegistry(context: defaultContext)
        .componentCatalog(hostAugmentation: HostCatalogAugmentation.none)
    async let overriddenCatalogTask = ComponentRegistry(context: overriddenContext)
        .componentCatalog(hostAugmentation: HostCatalogAugmentation.none)
    let defaultCatalog = try await defaultCatalogTask
    let overriddenCatalog = try await overriddenCatalogTask

    #expect(
        storageSignatures(defaultCatalog.storage, context: defaultContext)
            == storageSignatures(
                overriddenCatalog.storage,
                context: overriddenContext))
    #expect(
        defaultContext.cacheRoot
            == FilePath(
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Caches/Nucleus/Collider").path))
    #expect(overriddenContext.cacheRoot == defaultContext.cacheRoot)
}

private func storageSignatures(
    _ declarations: [StorageDeclaration],
    context: WorkspaceContext
) -> [RelocatableStorageSignature] {
    declarations.map { declaration in
        RelocatableStorageSignature(
            id: declaration.id,
            owner: declaration.owner.rawValue,
            producers: declaration.producers.map { producer in
                switch producer {
                case .task(let task): "task:\(task.rawValue)"
                case .runtime(let runtime): "runtime:\(runtime)"
                }
            }.sorted(),
            storageClass: declaration.storageClass,
            root: storageCoordinate(declaration.root, context: context),
            safetyRoot: storageCoordinate(declaration.safetyRoot, context: context),
            retentionPolicy: declaration.retentionPolicy,
            activeGenerationLink: declaration.activeGenerationLink.map {
                storageCoordinate($0, context: context)
            },
            interruptedCandidateNaming: declaration.interruptedCandidateNaming?.rawValue)
    }.sorted { $0.id < $1.id }
}

private func storageCoordinate(
    _ path: FilePath,
    context: WorkspaceContext
) -> String {
    if let relative = path.relativeSubpath(from: context.cacheRoot) {
        return "$CACHE/\(relative)"
    }
    if let relative = path.relativeSubpath(from: context.root) {
        return "$WORKSPACE/\(relative)"
    }
    return path.string
}

@Test
func explicitHostCatalogAugmentationAloneControlsLinuxOperationExposure() async throws {
    let root = try #require(
        discoverWorkspaceRoot(from: FileManager.default.currentDirectoryPath))
    let registry = ComponentRegistry(
        context: WorkspaceContext(
            root: root,
            environment: [:],
            runtime: ColliderRuntime()))
    let developmentRuntime = try await registry.shellDevelopmentRuntimeConfiguration(
        selection: RuntimeBuildSelection())

    // Concurrently: constructing a catalog is the expensive part of this suite
    // and these two share nothing, so running them in sequence made this test
    // cost two of them back to back.
    async let withoutLinuxOperationsTask = registry.componentCatalog(
        hostAugmentation: HostCatalogAugmentation.none)
    async let withLinuxOperationsTask = registry.componentCatalog(
        hostAugmentation: .linux(developmentRuntime: developmentRuntime))
    let withoutLinuxOperations = try await withoutLinuxOperationsTask
    let withLinuxOperations = try await withLinuxOperationsTask

    #expect(
        Set(withoutLinuxOperations.storage.map(\.id)).count
            == withoutLinuxOperations.storage.count)
    #expect(withoutLinuxOperations.storage.allSatisfy { !$0.producers.isEmpty })
    let storageOwners = Dictionary(
        uniqueKeysWithValues: withoutLinuxOperations.storage.map { ($0.id, $0.owner.rawValue) })
    #expect(storageOwners["collider-state"] == ColliderStorageComponent.descriptor.id.rawValue)
    #expect(storageOwners["linux-host-metadata"] == "linux-host")
    #expect(storageOwners["core-skia-inputs"] == "core")
    #expect(storageOwners["rn-boost-inputs"] == "rn")
    #expect(storageOwners["linux-x86_64-runtime-generations"] == "linux")
    #expect(storageOwners["linux-x86_64-native-package-generations"] == "linux")
    #expect(storageOwners["linux-package-source-snapshot"] == "linux")
    #expect(storageOwners["cef-downloads"] == "cef")
    #expect(storageOwners["cef-distributions"] == "cef")
    let sandboxHostEnvironment = try #require(
        withoutLinuxOperations.tasks.first {
            $0.id == SandboxTaskIDs.dependencies
        })
    #expect(sandboxHostEnvironment.dependencies.isEmpty)
    #expect(
        sandboxHostEnvironment.action?.kind
            == "linux-host.record-environment")
    let selectedNativeBootstrap = Set(
        try selectedTasks(
            in: withoutLinuxOperations,
            entrypoint: .bootstrap,
            selection: "linux-host"))
    #expect(selectedNativeBootstrap.contains(SandboxTaskIDs.dependencies))
    let persistentWorkspaces = withoutLinuxOperations.components.flatMap(
        \.persistentWorkspaces)
    for workspace in persistentWorkspaces where workspace.identity.role == "compiler-cache" {
        guard case .toolManagedLimit(let maximumBytes) = workspace.retentionPolicy else {
            Issue.record("compiler cache lacks a tool-managed limit: \(workspace.identity.key)")
            continue
        }
        #expect(maximumBytes > 0)
        #expect(maximumBytes <= workspace.capacityBytes)
    }
    let shellDevelopmentRuntime = ComponentEntrypointRequest(
        spelling: "shell",
        entrypoint: ShellEntrypoints.developmentRuntime)
    let tracyBootstrap = ComponentEntrypointRequest(
        spelling: "tracy",
        entrypoint: .bootstrap)
    #expect(!withoutLinuxOperations.publicEntrypoints.contains(shellDevelopmentRuntime))
    #expect(!withoutLinuxOperations.publicEntrypoints.contains(tracyBootstrap))
    #expect(withLinuxOperations.publicEntrypoints.contains(shellDevelopmentRuntime))
    #expect(withLinuxOperations.publicEntrypoints.contains(tracyBootstrap))
    // Linux operations alone, as every Linux catalog but `collider run`'s has
    // them, plan no development runtime.
    let linuxWithoutRuntime = try await registry.componentCatalog(
        hostAugmentation: .linux())
    #expect(linuxWithoutRuntime.publicEntrypoints.contains(tracyBootstrap))
    #expect(!linuxWithoutRuntime.publicEntrypoints.contains(shellDevelopmentRuntime))
    #expect(
        !withoutLinuxOperations.routes.contains {
            $0.spelling == "tracy" && $0.requestedEntrypoint == .bootstrap
        })
    #expect(
        withLinuxOperations.routes.contains {
            $0.spelling == "tracy" && $0.requestedEntrypoint == .bootstrap
        })
}

@Test func linuxNativePackageCohortsConsumeExactArchitecturePublications()
    async throws
{
    let root = fixtureRepositoryRoot
    let catalog = try await sharedFixtureCatalog()
    let selected = Set(
        try selectedTasks(
            in: catalog,
            entrypoint: LinuxEntrypoints.packageRuntime,
            selection: "linux-runtime"))
    let sourceSnapshot = try #require(
        catalog.tasks.first {
            $0.id == LinuxTaskIDs.packageSourceSnapshot
        })
    let sourceSnapshotOutput = try #require(sourceSnapshot.outputs.first?.path)
    #expect(sourceSnapshot.assessmentPolicy == .incremental)
    #expect(sourceSnapshot.action?.kind == "linux.capture-package-source")
    #expect(
        sourceSnapshot.action?.requirements.executionPlatform
            == .linuxBuild)
    #expect(
        sourceSnapshot.action?.requirements.effects.contains(
            ActionEffect(
                .readWrite,
                scope: .output(sourceSnapshotOutput.removingLastComponent())))
            == true)
    // Reachability is not the only thing roots decide. Rebuilding forces what
    // a selection names rather than everything beneath it, so the cohort and
    // the publication that stores it are named too -- otherwise a request to
    // rebuild the packages rebuilds none of them, and the delivery phase has
    // no way to ask a cohort to re-assemble at the identity it already has.
    #expect(
        selected
            == Set(
                [PlatformArchitecture.x86_64].flatMap {
                    [
                        LinuxTaskIDs.packageCohort($0),
                        LinuxTaskIDs.packageProductPublication($0),
                        LinuxTaskIDs.packageLifecycleQualification($0),
                    ]
                }))
    let packageExecutionTasks = catalog.tasks.filter {
        guard let kind = $0.action?.kind else { return false }
        return kind == "linux.package-runtime-payload"
            || kind == "linux.package-control-payloads"
            || kind == "linux.package-runtime-adapter"
            || kind == "linux.package-control-adapters"
    }
    #expect(packageExecutionTasks.count == 6)
    for architecture in NativeLinuxTarget.builtArchitectures {
        let packageNames = LinuxNativePackageName.allCases
        for package in packageNames where !package.isControlOnly {
            let payloadID = LinuxTaskIDs.packagePayload(architecture, package)
            let payload = try #require(
                catalog.tasks.first { $0.id == payloadID })
            #expect(payload.action?.kind == "linux.package-runtime-payload")
            #expect(payload.assessmentPolicy == .incremental)
            for family in LinuxDistributionFamily.allCases {
                let adapterID = LinuxTaskIDs.packageAdapter(
                    architecture,
                    family,
                    package)
                let adapter = try #require(
                    catalog.tasks.first { $0.id == adapterID })
                #expect(adapter.action?.kind == "linux.package-runtime-adapter")
                #expect(adapter.assessmentPolicy == .incremental)
                #expect(adapter.dependencies.contains(payloadID))
                #expect(adapter.locks.count == 1)
            }
        }
        let controlPayloadID = LinuxTaskIDs.packageControlPayloads(architecture)
        let controlPayload = try #require(
            catalog.tasks.first { $0.id == controlPayloadID })
        #expect(controlPayload.action?.kind == "linux.package-control-payloads")
        #expect(controlPayload.assessmentPolicy == .incremental)
        #expect(controlPayload.outputs.count == 3)
        #expect(controlPayload.locks.count == 3)
        for package in LinuxNativePackageName.controlOnly {
            #expect(
                controlPayload.outputs.contains {
                    $0.path.string.hasSuffix("/\(package.rawValue)/current")
                })
        }
        let controlAdapterID = LinuxTaskIDs.packageControlAdapters(architecture)
        let controlAdapter = try #require(
            catalog.tasks.first { $0.id == controlAdapterID })
        #expect(controlAdapter.action?.kind == "linux.package-control-adapters")
        #expect(controlAdapter.assessmentPolicy == .incremental)
        #expect(controlAdapter.dependencies.contains(controlPayloadID))
        #expect(controlAdapter.outputs.count == 9)
        #expect(controlAdapter.locks.count == 9)
        for family in LinuxDistributionFamily.allCases {
            for package in LinuxNativePackageName.controlOnly {
                #expect(
                    controlAdapter.outputs.contains {
                        $0.path.string.hasSuffix(
                            "/\(family.rawValue)/\(package.rawValue)/current")
                    })
            }
        }
        let id = LinuxTaskIDs.packageCohort(architecture)
        let productPublicationID = LinuxTaskIDs.packageProductPublication(
            architecture)
        let qualificationID = LinuxTaskIDs.packageLifecycleQualification(
            architecture)
        #expect(catalog.tasks.contains { $0.id == qualificationID })
        let task = try #require(catalog.tasks.first { $0.id == id })
        #expect(
            Set(task.swiftProducts.map(\.qualifiedProduct)) == [
                "collider-cli:nucleus-linux-assembler"
            ])
        let assembler = try #require(task.swiftProducts.first)
        let assemblerExecution = assembler.invocation.context.execution
        #expect(assemblerExecution.platform == .linuxX86_64Native)
        #expect(
            assemblerExecution.environment["PKG_CONFIG_PATH"]
                == fixtureRepositoryRoot.appending("swift-sdk/pkgconfig").string)
        #expect(
            assembler.inputs.contains {
                artifactInput($0, containsPathComponent: "LinuxPackageAssembly")
            })
        let dependencies = Set(task.dependencies)
        #expect(task.assessmentPolicy == .incremental)
        #expect(dependencies.contains(sourceSnapshot.id))
        #expect(dependencies.contains(LinuxTaskIDs.runtimeArtifact(architecture)))
        #expect(!dependencies.contains { $0.rawValue.hasPrefix("cef.") })
        for package in packageNames {
            for family in LinuxDistributionFamily.allCases {
                #expect(
                    dependencies.contains(
                        LinuxTaskIDs.adapterProducer(
                            architecture,
                            family,
                            package)))
            }
        }
        let action = try #require(task.action)
        #expect(action.kind == "linux.package-runtime-cohort")
        #expect(action.requirements.networkAccess == .none)
        #expect(task.locks.count == 1)
        #expect(action.requirements.executionPlatform == .linuxX86_64Native)
        #expect(action.requirements.artifactTarget?.architecture == architecture)
        #expect(
            action.requirements.effects.contains(
                ActionEffect(
                    .read, scope: .input(sourceSnapshotOutput.removingLastComponent()))))
        #expect(!action.requirements.effects.contains(ActionEffect(.read, scope: .input(root))))
        #expect(
            !action.requirements.effects.contains {
                $0.scope.root.string.hasSuffix("/product-store")
            })
        let command = try #require(
            try await actionCommands(
                in: action,
                files: nativePackageObservationFileSystem()
            ).first)
        #expect(command.arguments.contains(sourceSnapshotOutput.string))
        #expect(command.executable.spelledPath.hasSuffix("nucleus-linux-assembler"))

        let productPublication = try #require(
            catalog.tasks.first { $0.id == productPublicationID })
        #expect(productPublication.assessmentPolicy == .incremental)
        #expect(productPublication.dependencies == [id])
        #expect(productPublication.locks.count == 2)
        let productPublicationAction = try #require(productPublication.action)
        #expect(
            productPublicationAction.kind
                == "linux.publish-runtime-package-products")
        #expect(
            productPublicationAction.requirements.executionPlatform
                == .linuxBuild)
        #expect(
            productPublicationAction.requirements.effects.contains {
                guard case .publication(let path) = $0.scope else {
                    return false
                }
                return $0.access == .readWrite
                    && path.string.hasSuffix("/artifacts/product-store")
            })

        let qualification = try #require(
            catalog.tasks.first { $0.id == qualificationID })
        #expect(qualification.assessmentPolicy == .incremental)
        #expect(!qualification.dependencies.contains(id))
        #expect(qualification.dependencies.contains(productPublicationID))
        #expect(qualification.locks.count == 1)
        #expect(
            Set(qualification.swiftProducts.map(\.qualifiedProduct)) == [
                "collider-cli:nucleus-linux-package-qualifier"
            ])
        let qualificationAction = try #require(qualification.action)
        #expect(qualificationAction.kind == "linux.qualify-runtime-packages")
        #expect(qualificationAction.requirements.networkAccess == .none)
        #expect(
            qualificationAction.requirements.executionPlatform == .linuxX86_64Native)
        #expect(
            qualificationAction.requirements.effects.contains {
                $0.access == .read && $0.scope.root.string.hasSuffix("/product-store")
            })
        #expect(
            qualificationAction.requirements.effects.contains {
                $0.access == .readWrite
                    && $0.scope.root.string.contains("/package-qualification/")
            })
        #expect(
            !qualificationAction.requirements.effects.contains(
                ActionEffect(.read, scope: .input(root))))
        let qualificationCommands = try await actionCommands(in: qualificationAction)
        #expect(qualificationCommands.count == LinuxDistributionFamily.allCases.count)
        for qualificationCommand in qualificationCommands {
            #expect(
                qualificationCommand.executable.spelledPath.hasSuffix(
                    "nucleus-linux-package-qualifier"))
            #expect(
                qualificationCommand.arguments.contains {
                    $0.hasSuffix("/product-store")
                })
        }
    }
}

extension CommandSpec.Executable {
    /// The name or path the command runs, however it is declared.
    fileprivate var spelledPath: String {
        switch self {
        case .named(let name), .operationalNamed(let name): name
        case .path(let path), .taskOutput(let path): path.string
        case .artifact(let reference): reference.path.string
        }
    }
}

private func nativePackageObservationFileSystem() -> ActionFileSystem {
    let observations = LinuxNativePackageStage.assemblyCases.map {
        ActionStageObservation(
            name: $0.observationName,
            durationNanoseconds: 1,
            inputByteCount: 1,
            outputByteCount: 1)
    }
    let bytes = try! Array(JSONEncoder().encode(observations))
    return ActionFileSystem(
        metadata: { _ in nil },
        metadataNoFollow: { _ in nil },
        contentsEqual: { _, _ in true },
        createDirectory: { _ in },
        copy: { _, _ in },
        read: { _ in bytes },
        remove: { _ in },
        setPermissions: { _, _ in },
        write: { _, _ in })
}

private func fixtureSandbox(
    environmentRecordPath: FilePath,
    ccache: FilePath,
    environment: [String: String]
) throws -> LinuxHostConfiguration {
    var producer = TaskBuilder(
        id: TaskID(rawValue: "linux-host.environment"),
        component: ComponentID(rawValue: "linux-host"))
    let environmentRecord: ArtifactReference = try producer.output(
        "image-id",
        path: environmentRecordPath,
        validation: .regularFile)
    return LinuxHostConfiguration(
        base: LinuxHostBaseConfiguration(
            environmentRecord: environmentRecord,
            ccache: ccache,
            workspaceRoot: environmentRecordPath.removingLastComponent().appending("workspaces"),
            environment: environment,
            androidNDKRoot: "/opt/android-ndk-r30"),
        nativeSysroot: environmentRecord)
}

private func fixtureSkiaPrebuilt(_ target: NativeLinuxTarget) throws -> ArtifactReference {
    var consumer = TaskBuilder(
        id: TaskID(rawValue: "native-deps.skia.\(target.identifier)"),
        component: ComponentID(rawValue: "core"))
    return try consumer.output(
        "tree",
        path: FilePath("/cache/native-deps/skia-\(target.identifier)/tree"),
        validation: .nonEmptyDirectory)
}

private func fixtureReactNativeNodeModules(
    root: FilePath
) throws -> ArtifactReference {
    var producer = TaskBuilder(
        id: TaskID(rawValue: "rn.javascript-dependencies"),
        component: ComponentID(rawValue: "rn"))
    return try producer.output(
        "node-modules",
        path: root.appending("node_modules"),
        validation: .nonEmptyDirectory)
}

@Test func linuxBuildLaneUsesTheHostToolchainAtRealPaths() async throws {
    let environment = ["HOME": "/tmp/nucleus-fixture"]
    let registry = ComponentRegistry(
        context: WorkspaceContext(
            root: fixtureRepositoryRoot,
            environment: environment,
            runtime: ColliderRuntime()))
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/native/ccache"),
        environment: environment)
    let invocation = try await registry.linuxSwiftPMInvocation(builder: builder)

    #expect(
        invocation.context.maximumParallelism
            == SwiftBuildContext.defaultMaximumParallelism)
    #expect(invocation.context.buildSystem == .swiftbuild)
    #expect(invocation.context.packageRoot == fixtureRepositoryRoot)
    let execution = invocation.context.execution
    #expect(execution.platform == .linuxX86_64Native)
    #expect(execution.artifactTarget == .linuxX86_64)
    #expect(invocation.swiftExecutable == .path(FilePath("/opt/swift/usr/bin/swift")))
    #expect(execution.inputArtifacts == [builder.environmentRecord])
    let targetLibraryRoots = try #require(
        execution.environment["NUCLEUS_TARGET_LIBRARY_PATH"]
    ).split(separator: ":").map(String.init)
    let nativeSDK = registry.context.nativeSDKRoot(
        for: NativeLinuxTarget(architecture: .x86_64))
    #expect(targetLibraryRoots.contains(nativeSDK.appending("wayland/lib").string))
    #expect(
        Array(targetLibraryRoots.suffix(2))
            == ["/lib/x86_64-linux-gnu", "/usr/lib/x86_64-linux-gnu"])
    #expect(execution.environment["PATH"] == nil)
    #expect(execution.dependencyCache?.string.hasSuffix("/swiftpm-user/cache") == true)
}

/// Nucleus C++ compiled against Skia spells a vendored header the way Skia's
/// own tree does, from the source root: `third_party/externals/icu/...`. The
/// flags search Skia's prebuilt header tree, which holds those headers at the
/// same paths, and never a Skia checkout or its DEPS materialization.
@Test func skiaHeadersAreSearchedInThePrebuilt() async throws {
    let environment = ["HOME": "/tmp/nucleus-fixture"]
    let registry = ComponentRegistry(
        context: WorkspaceContext(
            root: fixtureRepositoryRoot,
            environment: environment,
            runtime: ColliderRuntime()))
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/native/ccache"),
        environment: environment)
    let invocation = try await registry.linuxSwiftPMInvocation(
        architecture: .x86_64,
        builder: builder)
    let flags = invocation.context.cFlags + invocation.context.cxxFlags
    let skia = registry.context.nativeSDKRoot(
        for: NativeLinuxTarget(architecture: .x86_64)
    ).appending("render/include/skia")

    #expect(flags.contains("-I\(skia.string)"))
    #expect(
        flags.contains(skia.appending("third_party/externals/icu/source/common").string))

    let checkout = fixtureRepositoryRoot.appending("core/third-party/skia").string
    let materialized = CoreColliderRecipe.skiaMaterializationRoot(
        cacheRoot: registry.context.cacheRoot
    ).string
    #expect(!flags.contains { $0.contains(checkout) || $0.contains(materialized) })
}

@Test func reactNativeDependencyInstallRunsOnEveryRole() async throws {
    // A workspace whose manifest names its members by pattern: one matched
    // directory is a member, the other holds no manifest and is not.
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-react-native-install-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let rootURL = temporary.appendingPathComponent("react-native", isDirectory: true)
    let sources: [String: String] = [
        "package.json": #"{"workspaces": ["packages/*"]}"#,
        "bun.lock": "{}",
        "packages/app/package.json": #"{"name": "@nucleus-os/app"}"#,
        "packages/notes/README.md": "not a member",
        "patches/react@19.3.1.patch": "patch",
    ]
    for (relative, contents) in sources {
        let file = rootURL.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
    }
    let root = FilePath(rootURL.path)
    let cacheRoot = FilePath(temporary.appendingPathComponent("cache").path)
    let task = try ReactNativeColliderRecipe.installJavaScriptDependencies(
        root: root,
        cacheRoot: cacheRoot,
        environment: ["PATH": "/usr/bin"]
    ).task
    let action = try #require(task.action)
    // Portable: each role installs its own.
    #expect(action.requirements.executionPlatform == nil)
    #expect(action.requirements.artifactTarget == nil)
    #expect(action.requirements.networkAccess == .unrestricted)

    let staged = Mutex<[String]>([])
    let execution = try await recordActionExecution(
        action,
        files: ColliderRuntime().actionFileSystem(),
        commandResult: { command in
            // bun runs in a workspace staged from exactly the manifests it
            // resolves the lockfile from, never in the checkout.
            let workspace = command.workingDirectory
            #expect(!workspace.starts(with: root))
            let entries =
                FileManager.default.enumerator(atPath: workspace.string)?.allObjects
                as? [String] ?? []
            let files = entries.filter { relative in
                let file = URL(fileURLWithPath: workspace.appending(relative).string)
                return (try? file.resourceValues(forKeys: [.isRegularFileKey]))?
                    .isRegularFile == true
            }
            staged.withLock { $0 = files.sorted() }
            #expect(command.executable == .named("bun"))
            #expect(command.arguments.contains("--os"))
            #expect(command.arguments.contains("linux"))
            #expect(command.arguments.contains("--cpu"))
            #expect(command.arguments.contains("*"))
            #expect(command.arguments.contains("--frozen-lockfile"))
            #expect(command.arguments.contains("--cache-dir"))
            return CommandResult(status: 0)
        })
    #expect(execution.commands.count == 1)
    #expect(
        staged.withLock { $0 } == [
            "bun.lock", "package.json", "packages/app/package.json",
            "patches/react@19.3.1.patch",
        ])
}

@Test func androidToolchainCatalogDrivesColliderVersionsAndNDKSelection() throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-android-toolchain-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let catalog = workspace.appendingPathComponent(
        "core/android/gradle/libs.versions.toml")
    try FileManager.default.createDirectory(
        at: catalog.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    try Data(
        """
        [versions]
        agp = "9.3.1"
        gradle = "9.5.0"
        compileSdkApi = "37"
        compileSdkMinor = "0"
        minSdk = "24"
        targetSdkApi = "37"
        buildTools = "37.0.0"
        ndk = "30.0.15729638"
        jvm = "17"

        [plugins]
        ignored = { id = "example" }
        """.utf8
    ).write(to: catalog)
    let versions = try AndroidToolchainVersions.load(workspaceRoot: FilePath(workspace.path))

    #expect(versions.androidGradlePlugin == "9.3.1")
    #expect(versions.gradle == "9.5.0")
    #expect(versions.compileSDKAPI == 37)
    #expect(versions.compileSDKMinor == 0)
    #expect(versions.minimumSDK == 24)
    #expect(versions.targetSDKAPI == 37)
    #expect(versions.buildTools == "37.0.0")
    #expect(versions.ndk == "30.0.15729638")
    #expect(versions.java == 17)
}

@Test func androidSwiftPMIncludesTheActiveToolchainInteropHeaders() async throws {
    let registry = ComponentRegistry(
        context: WorkspaceContext(
            root: fixtureRepositoryRoot,
            environment: ["HOME": "/tmp/nucleus-fixture"],
            runtime: ColliderRuntime()))
    let sdk = try SwiftAndroidSDKColliderRecipe.prepare(
        inputsFile: fixtureRepositoryRoot.appending("swift-sdk/toolchain-inputs.json"),
        cacheRoot: FilePath("/cache/swift-android-sdk"),
        ndkRoot: FilePath("/opt/android-ndk"))
    let toolchain = try AndroidToolchainVersions.load(
        workspaceRoot: fixtureRepositoryRoot)
    let invocation = try await registry.androidSwiftPMInvocation(
        toolchain: toolchain,
        sdk: sdk,
        builder: try fixtureSandbox(
            environmentRecordPath: "/cache/linux-host/environment",
            ccache: "/cache/ccache",
            environment: [:]))

    let includeFlag = "-I/opt/swift/usr/include"
    #expect(invocation.context.cFlags.contains(includeFlag))
    #expect(invocation.context.cxxFlags.contains(includeFlag))
    // The Linux role cross-compiles Android with the NDK.
    #expect(invocation.context.execution.platform == .linuxBuild)
}

@Test func runtimeTestSelectionsUseTheNativeLinuxLane() async throws {
    let catalog = try await sharedFixtureCatalog()
    let armBuild = try #require(
        catalog.tasks.first {
            $0.id == TaskID(rawValue: "linux.x86_64.build")
        })
    let x86Build = try #require(
        catalog.tasks.first {
            $0.id == TaskID(rawValue: "linux.x86_64.build")
        })
    #expect(
        armBuild.locks == [.checkout("linux-swiftpm-execution")])
    #expect(x86Build.locks == armBuild.locks)
    let nativeTest = try #require(
        catalog.tasks.first { $0.id == TaskID(rawValue: "linux.x86_64.test") })
    let nativeTestRequirement = try #require(nativeTest.swiftTests.first)
    #expect(nativeTestRequirement.options.parallel)
    #expect(
        nativeTestRequirement.options.workers
            == Int(SwiftBuildContext.defaultMaximumParallelism))
    #expect(nativeTestRequirement.options.skips == ["gpu(DRM|Loader|Headless)_"])
    #expect(
        nativeTestRequirement.invocation.context.maximumParallelism
            == SwiftBuildContext.defaultMaximumParallelism)
    #expect(
        nativeTestRequirement.invocation.context.execution.platform == .linuxX86_64Native)
    let all = try selectedTestTasks(in: catalog, selection: nil).map(\.rawValue)

    #expect(
        all == [
            "collider.test.cli",
            "collider.test.engine",
            "core.test.macos-arm64",
            "linux.x86_64.test",
            "test.release-gate.stress",
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "collider") == [
            ColliderSelfTaskIDs.cliTests,
            ColliderSelfTaskIDs.engineTests,
        ])
    for id in [ColliderSelfTaskIDs.cliTests, ColliderSelfTaskIDs.engineTests] {
        let task = try #require(catalog.tasks.first { $0.id == id })
        #expect(
            task.swiftTests.first?.invocation.context.debugInformationFormat
                == SwiftDebugInformationFormat.none)
    }
    #expect(
        try selectedTestTasks(in: catalog, selection: "runtime").map(\.rawValue) == [
            "core.test.macos-arm64", "linux.x86_64.test",
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "core").map(\.rawValue) == [
            "core.test.macos-arm64", "linux.x86_64.test",
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "macos").map(\.rawValue) == [
            "core.test.macos-arm64"
        ])
    let macOSTest = try #require(catalog.tasks.first { $0.id == CoreTaskIDs.macOSTest })
    #expect(macOSTest.swiftTests.map(\.testProduct) == CoreColliderRecipe.macOSTestProducts)
    for requirement in macOSTest.swiftTests {
        #expect(requirement.options.scope == .product)
        #expect(requirement.invocation.context.execution.platform == .macOSARM64Native)
    }
    #expect(
        try selectedTestTasks(in: catalog, selection: "config").map(\.rawValue) == [
            "linux.x86_64.test"
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "ipc").map(\.rawValue) == [
            "linux.x86_64.test"
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "compositor").map(\.rawValue) == [
            "linux.x86_64.test"
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "loader").map(\.rawValue) == [
            "linux.x86_64.test-loader"
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "gpu-headless").map(\.rawValue) == [
            "linux.x86_64.test-gpu-headless"
        ])
    #expect(
        try selectedTestTasks(in: catalog, selection: "gpu-drm").map(\.rawValue) == [
            "compositor-core.test-gpu-drm"
        ])
    #expect(throws: (any Error).self) {
        try selectedTestTasks(in: catalog, selection: "unknown")
    }
}

@Test func linuxRuntimeArtifactsBuildOncePerArchitectureAndPublishTypedOutputs()
    async throws
{
    let catalog = try await sharedFixtureCatalog()
    let selected = try selectedTasks(
        in: catalog,
        entrypoint: .build,
        selection: "linux-runtime")
    let expectedProducts = Set([
        "collider-cli:nucleus-linux-runtime-publisher",
        "nucleus:NucleusCompositor",
        "nucleus:NucleusSessionSupervisor",
        "nucleus:NucleusConfigService",
        "nucleus:NucleusControlService",
        "nucleus:NucleusShell",
        "nucleus:NucleusShellPamHelper",
        "nucleus:nucleus",
    ])
    for architecture in NativeLinuxTarget.builtArchitectures {
        let id = TaskID(
            rawValue: "linux.\(architecture.rawValue).runtime-artifact")
        #expect(selected.contains(id))
        let task = try #require(catalog.tasks.first { $0.id == id })
        #expect(Set(task.swiftProducts.map(\.qualifiedProduct)) == expectedProducts)
        let runtimePublisher = try #require(
            task.swiftProducts.first {
                $0.product == "nucleus-linux-runtime-publisher"
            })
        #expect(
            !runtimePublisher.inputs.contains {
                artifactInput($0, containsPathComponent: "LinuxPackageAssembly")
            })
        #expect(task.outputs.count == 2)
        #expect(task.outputs.allSatisfy { $0.validation == .symlinkTarget })
        let action = try #require(task.action)
        #expect(action.kind == "linux.publish-runtime-artifact")
        #expect(action.requirements.executionPlatform == .linuxX86_64Native)
        #expect(action.requirements.artifactTarget?.architecture == architecture)
        let commands = try await actionCommands(in: action)
        #expect(commands.count == 1)
        let command = try #require(commands.first)
        #expect(action.requirements.networkAccess == .none)
        #expect(command.executable.spelledPath.hasSuffix("nucleus-linux-runtime-publisher"))
        #expect(command.arguments.dropLast().last == architecture.rawValue)
        // The roots the payload is assembled from are named on the command
        // rather than inherited from the build environment: the pinned
        // toolchain's Swift runtime and the build host's own system, which is
        // the pinned environment the products were linked against.
        let assemblyRoots = try #require(command.arguments.last)
            .split(separator: ":").map(String.init)
        #expect(
            Array(assemblyRoots.prefix(3)) == [
                "/opt/swift/usr/lib/swift/linux",
                "/usr/lib/x86_64-linux-gnu",
                "/usr/lib",
            ])
        // Wayland is host-owned and never shipped, but staging resolves every
        // dependency to check its architecture.
        #expect(assemblyRoots.contains { $0.hasSuffix("/wayland/lib") })
        #expect(
            command.environment["LD_LIBRARY_PATH"]?.hasPrefix("/opt/swift/usr/lib/swift/linux")
                == true)
    }
}

private func artifactInput(
    _ input: ArtifactInput,
    containsPathComponent component: String
) -> Bool {
    switch input {
    case .file(let path), .tree(let path), .sourceCheckout(let path):
        path.components.contains { $0.string == component }
    case .sourceCheckoutClosure(let paths):
        paths.contains { path in
            path.components.contains { $0.string == component }
        }
    default:
        false
    }
}

@Test func unselectedWorkDoesNotRequireDRMHardware() async throws {
    let root = try #require(
        discoverWorkspaceRoot(from: FileManager.default.currentDirectoryPath))
    let registry = ComponentRegistry(
        context: WorkspaceContext(
            root: root,
            environment: ["SWIFTC": "/definitely/unavailable/swiftc"],
            runtime: ColliderRuntime()))
    let catalog = try await registry.componentCatalog()
    let declared = Set(catalog.tasks.map(\.id))
    for selection in [
        "runtime", "tracy", "vulkan", "wayland", "core", "config", "ipc",
        "linux", "rn", "compositor", "shell", "cef", "android", "macos",
        "loader", "gpu-headless",
    ] {
        #expect(
            declared.isSuperset(
                of: try selectedTasks(
                    in: catalog,
                    entrypoint: .testDefault,
                    selection: selection)))
    }

    for selection in [
        "all", "runtime", "tracy", "vulkan", "wayland", "core", "config",
        "ipc", "linux", "rn", "compositor", "shell", "cef",
        "android",
    ] {
        #expect(
            declared.isSuperset(
                of: try selectedTasks(
                    in: catalog,
                    entrypoint: .build,
                    selection: selection)))
    }
    for selection in ["loader", "gpu-headless", "gpu-drm"] {
        #expect(throws: (any Error).self) {
            try selectedTasks(
                in: catalog,
                entrypoint: .build,
                selection: selection)
        }
    }
}

@Test func incompatibleSwiftBuildContextsUseDifferentScratchPaths() {
    let layout = WorkspaceLayout(root: FilePath("/workspace"))
    let scratchRoot = FilePath("/host/build/swiftpm")
    let debug = SwiftBuildContext(
        packageRoot: fixtureSwiftPackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@first")
    let release = SwiftBuildContext(
        packageRoot: fixtureSwiftPackageRoot,
        configuration: .release,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@first")
    let otherToolchain = SwiftBuildContext(
        packageRoot: fixtureSwiftPackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@second")
    let otherJobCount = SwiftBuildContext(
        packageRoot: fixtureSwiftPackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@first",
        maximumParallelism: 4)

    #expect(
        layout.swiftScratch(for: debug, under: scratchRoot)
            != layout.swiftScratch(for: release, under: scratchRoot))
    #expect(
        layout.swiftScratch(for: debug, under: scratchRoot)
            != layout.swiftScratch(for: otherToolchain, under: scratchRoot))
    #expect(
        layout.swiftScratch(for: debug, under: scratchRoot)
            == layout.swiftScratch(for: otherJobCount, under: scratchRoot))
    #expect(
        layout.swiftScratch(for: debug, under: scratchRoot)
            == layout.swiftScratch(for: debug, under: scratchRoot))
}

@Test func hostScratchIdentityFollowsTheCompiler() async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-host-swift-identity-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    try FileManager.default.createDirectory(
        at: workspace, withIntermediateDirectories: true)
    try Data(
        """
        // swift-tools-version: 6.4
        import PackageDescription
        let package = Package(name: "Fixture")
        """.utf8
    ).write(
        to: workspace.appendingPathComponent("Package.swift"))
    let firstCompiler = workspace.appendingPathComponent("first-swiftc")
    let secondCompiler = workspace.appendingPathComponent("second-swiftc")
    try Data("first compiler".utf8).write(to: firstCompiler)
    try Data("second compiler".utf8).write(to: secondCompiler)

    // Resolving a package graph writes into the build root, and on a host with
    // a machine build store that root is the store, which this account may read
    // and not write. Setting HOME does not redirect it: the store is selected by
    // being installed, not by whose home is in the environment. A test that
    // builds its own workspace has to name its own build root, or it asks the
    // shared one to hold an entry for a fixture and fails on any host where
    // that entry is not already there.
    func invocation(compiler: URL) async throws -> SwiftPMInvocation {
        try await WorkspaceContext(
            root: FilePath(workspace.path),
            environment: [
                "HOME": workspace.path,
                "SWIFTC": compiler.path,
            ],
            runtime: ColliderRuntime(),
            cacheRoot: FilePath(workspace.path).appending("cache"),
            hostBuildRoot: FilePath(workspace.path).appending("build")
        ).swiftPMInvocation()
    }

    let first = try await invocation(compiler: firstCompiler)
    let again = try await invocation(compiler: firstCompiler)
    let changedCompiler = try await invocation(compiler: secondCompiler)

    #expect(first.scratchPath == again.scratchPath)
    #expect(first.context.identityBytes == again.context.identityBytes)
    #expect(first.scratchPath != changedCompiler.scratchPath)
    #expect(first.context.identityBytes != changedCompiler.context.identityBytes)
}

@Test func workspaceEnvironmentDefinesOneReviewedHostCCachePolicy() {
    let context = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: [
            "HOME": "/home/fixture",
            "XDG_CACHE_HOME": "/cache",
        ],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath("/cache"))

    #expect(context.taskEnvironment["CCACHE_BASEDIR"] == "/workspace")
    #expect(
        context.taskEnvironment["CCACHE_DIR"]
            == "/cache/host-ccache")
    #expect(context.taskEnvironment["CCACHE_COMPILERCHECK"] == "content")
    #expect(context.taskEnvironment["CCACHE_MAXSIZE"] == "50G")
    #expect(
        context.taskEnvironment["CCACHE_SLOPPINESS"]
            == "include_file_ctime,include_file_mtime,locale")
}

@Test func workspaceEnvironmentSynthesizesEffectiveAccountIdentity() {
    let context = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: ["HOME": "/home/fixture"],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath("/cache"))

    #expect(context.taskEnvironment["USER"] == NSUserName())
    #expect(context.taskEnvironment["LOGNAME"] == NSUserName())
}

@Test func workspacePolicyOwnsCacheNamespaceAndRunEnvironment() {
    let sourceCommit = String(repeating: "a", count: 40)
    let context = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: [
            "HOME": "/home/fixture",
            "XDG_CACHE_HOME": "/cache",
            "NUCLEUS_RUN_DIR": "/runs/current",
            "NUCLEUS_RUN_LOG": "/runs/current/run.log",
            "NUCLEUS_REVALIDATE_SOURCE": "1",
            "NUCLEUS_WORKSPACE_ROOT": "/workspace",
            "NUCLEUS_PRODUCT_SOURCE_AUTHORITY": "protected-main",
            "NUCLEUS_PRODUCT_SOURCE_COMMIT": sourceCommit,
            "NUCLEUS_PRODUCT_SOURCE_REF": "refs/heads/main",
            "NUCLEUS_PRODUCT_PRODUCER_TRUST_DOMAIN": "protected-main-ci",
        ],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath("/cache"))

    #expect(context.cacheRoot == FilePath("/cache"))
    #expect(
        ColliderCacheLayout(
            root: context.cacheRoot,
            downloadNamespace: FilePath("downloads")
        ).downloads
            == FilePath("/cache/downloads"))
    #expect(context.taskEnvironment["NUCLEUS_RUN_DIR"] == nil)
    #expect(context.taskEnvironment["NUCLEUS_RUN_LOG"] == nil)
    #expect(context.taskEnvironment["NUCLEUS_REVALIDATE_SOURCE"] == nil)
    #expect(context.taskEnvironment["NUCLEUS_WORKSPACE_ROOT"] == nil)
    #expect(context.taskEnvironment["NUCLEUS_PRODUCT_SOURCE_AUTHORITY"] == nil)
    #expect(context.taskEnvironment["NUCLEUS_PRODUCT_SOURCE_COMMIT"] == nil)
    #expect(context.taskEnvironment["NUCLEUS_PRODUCT_SOURCE_REF"] == nil)
    #expect(context.taskEnvironment["NUCLEUS_PRODUCT_PRODUCER_TRUST_DOMAIN"] == nil)
    #expect(context.environment["NUCLEUS_RUN_DIR"] == "/runs/current")
    #expect(
        context.productProvenanceEnvironment()
            == [
                "NUCLEUS_PRODUCT_SOURCE_AUTHORITY": "protected-main",
                "NUCLEUS_PRODUCT_SOURCE_COMMIT": sourceCommit,
                "NUCLEUS_PRODUCT_SOURCE_REF": "refs/heads/main",
                "NUCLEUS_PRODUCT_PRODUCER_TRUST_DOMAIN": "protected-main-ci",
            ])
}

@Test func invocationCoordinatesDoNotChangeTaskEnvironment() {
    let baseline = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: [
            "HOME": "/home/fixture",
            "XDG_CACHE_HOME": "/cache",
        ],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath("/cache"))
    let launched = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: [
            "HOME": "/home/fixture",
            "XDG_CACHE_HOME": "/cache",
            "NUCLEUS_REVALIDATE_SOURCE": "1",
            "NUCLEUS_RUN_DIR": "/runs/current",
            "NUCLEUS_RUN_LOG": "/runs/current/run.log",
            "NUCLEUS_WORKSPACE_ROOT": "/different-checkout-spelling",
        ],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath("/cache"))

    #expect(launched.taskEnvironment == baseline.taskEnvironment)
}

@Test func ambientSessionEnvironmentDoesNotChangeTaskEnvironment() {
    let baseline = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: ["HOME": "/home/fixture"],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath("/cache"))
    let interactive = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: [
            "HOME": "/home/fixture",
            "LANG": "en_US.UTF-8",
            "LC_ALL": "C.UTF-8",
            "PATH": "/developer/bin:/usr/bin:/bin",
            "SHELL": "/bin/zsh",
            "TERM": "xterm-256color",
            "TMPDIR": "/private/tmp/session",
        ],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath("/cache"))

    #expect(interactive.taskEnvironment == baseline.taskEnvironment)
    #expect(
        interactive.taskEnvironment["PATH"]
            == "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
}

@Test func workspaceEnvironmentRetainsEveryPackageBuildDescription() {
    let context = WorkspaceContext(
        root: FilePath("/workspace"),
        environment: ["HOME": "/home/fixture"],
        runtime: ColliderRuntime())

    // Every workspace package plans one Swift Build description for `build` and
    // one for `test` against the shared scratch directory. Retaining fewer than
    // the workspace produces purges descriptions the same run needs again, and
    // each purge re-plans that package graph from scratch.
    let descriptions = 40
    let onDisk = context.taskEnvironment["BuildDescriptionOnDiskCacheSize"]
        .flatMap(Int.init)
    let inMemory = context.taskEnvironment["BuildDescriptionInMemoryCacheSize"]
        .flatMap(Int.init)

    #expect((onDisk ?? 0) >= descriptions)
    #expect((inMemory ?? 0) >= descriptions)
}

@Test func languageServerPreparesInDeveloperOwnedStorage() throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-lsp-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    try FileManager.default.createDirectory(
        at: workspace, withIntermediateDirectories: true)
    let context = WorkspaceContext(
        root: FilePath(workspace.path),
        environment: ["HOME": "/home/fixture"],
        runtime: ColliderRuntime())
    func invocation(_ digest: String) -> SwiftPMInvocation {
        return SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: fixtureSwiftPackageRoot,
                configuration: .debug,
                target: .host(identity: "x86_64-linux"),
                toolchainIdentity: "swiftc@\(digest)"),
            scratchPath: FilePath(
                workspace.appendingPathComponent(
                    ".nucleus/swiftpm/unsanitized/sha256-\(digest)"
                ).path))
    }
    func published() throws -> [String: Any] {
        let data = try Data(
            contentsOf: workspace.appendingPathComponent(
                ".sourcekit-lsp/config.json"))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    try context.publishLanguageServerConfiguration(invocation("first"))
    let first = try published()
    let firstSwiftPM = first["swiftPM"] as! [String: Any]

    // The editor prepares in the developer's own storage, never in the build
    // scratch directory. Background preparation is a writer the machine
    // execution lease cannot serialize, and nothing the editor produces becomes
    // an artifact, so sharing one directory would put a second uncoordinated
    // writer inside the state deliveries are built from.
    #expect(
        firstSwiftPM["scratchPath"] as? String
            != invocation("first").scratchPath.string)
    #expect(
        firstSwiftPM["scratchPath"] as? String
            == nucleusDeveloperRoot(hostBuildRoot: context.hostBuildRoot)
            .appending("language-server/swiftpm").string)
    // The language server resolves a relative directory against each package it
    // finds, so the name has to be absolute to mean one directory.
    #expect((firstSwiftPM["scratchPath"] as? String)?.hasPrefix("/") == true)
    #expect(firstSwiftPM["configuration"] as? String == "debug")
    #expect(firstSwiftPM["workspacePlan"] == nil)
    #expect(first["backgroundPreparationMode"] as? String == "build")

    // Because the editor's directory does not follow the build's, a build
    // context that resolves somewhere new leaves the published configuration
    // alone rather than rewriting it on every invocation.
    try context.publishLanguageServerConfiguration(invocation("second"))
    #expect(
        (try published()["swiftPM"] as! [String: Any])["scratchPath"] as? String
            == firstSwiftPM["scratchPath"] as? String)
}

@Test func releaseGatesDeclareTheLinuxBuildContext() async throws {
    let catalog = try await sharedFixtureCatalog()
    let allTasks = catalog.tasks
    let releaseTasks = allTasks.filter {
        $0.component.rawValue == "release-gate"
    }

    #expect(
        Set(allTasks.map(\.id)).isSuperset(
            of: try selectedTasks(
                in: catalog,
                entrypoint: .testDefault,
                selection: "all")
                + selectedTasks(
                    in: catalog,
                    entrypoint: ReleaseGateEntrypoints.test,
                    selection: "release-gate")))
    // One invocation runs every stress suite, each a filter of the same tests.
    #expect(releaseTasks.count == 1)
    #expect(releaseTasks.first?.swiftTests.first?.options.filters.count == 6)
    #expect(
        releaseTasks.allSatisfy { task in
            task.swiftTests.count == 1
                && task.swiftTests[0].invocation.context.execution.platform
                    == .linuxX86_64Native
        })
}

@Test func drmSelectionResolvesTheRecipeOwnedTask() async throws {
    let repositoryRoot = try #require(
        discoverWorkspaceRoot(from: FileManager.default.currentDirectoryPath))
    let root = repositoryRoot.appending("compositor/compositor-core")
    let swiftPM = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: fixtureSwiftPackageRoot,
            configuration: .debug,
            target: .host(identity: "fixture-linux"),
            toolchainIdentity: "swiftc@fixture"),
        scratchPath: FilePath("/workspace/.nucleus/swiftpm/fixture"))
    let task = CompositorColliderRecipe.testDRMGPU(
        root: root,
        environment: [:],
        swiftPM: swiftPM,
        compilationArtifacts: .init())
    let catalog = try await sharedFixtureCatalog()

    #expect(task.id == CompositorTaskIDs.testGPUDRM)
    #expect(try selectedTestTasks(in: catalog, selection: "gpu-drm") == [task.id])
}

@Test func drmLaneRejectsAConfiguredNonRenderNode() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-not-a-render-node-\(UUID().uuidString)")
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }

    #expect(throws: (any Error).self) {
        try requiredDRMRenderNode(environment: [
            "NUCLEUS_TEST_DRM_RENDER_NODE": file.path
        ])
    }
}

@Test func vulkanGeneratorInvokesItsToolWithoutACommandPlugin() throws {
    let root = FilePath("/workspace")
    let environment = ["PATH": "/usr/bin"]
    let swiftPM = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: fixtureSwiftPackageRoot,
            configuration: .debug,
            target: .host(identity: "x86_64-linux"),
            toolchainIdentity: "swiftc@fixture"),
        scratchPath: root.appending(".nucleus/swiftpm/fixture"))

    let vulkan = try VulkanColliderRecipe.generate(
        root: root.appending("swift-vulkan"),
        generatedRoot: root.appending("cache/generated/vulkan"),
        environment: environment,
        swiftPM: swiftPM)
    guard let vulkanAction = vulkan.task.action else {
        Issue.record("Vulkan generation must be a recipe-owned action")
        return
    }
    #expect(
        vulkan.tasks.flatMap(\.swiftProducts).map(\.qualifiedProduct) == [
            "swift-vulkan:VulkanGen"
        ])
    #expect(vulkan.task.assessmentPolicy == .incremental)
    #expect(
        vulkanAction.kind == ActionKind(rawValue: "vulkan.generate-bindings"))
    let vulkanTools = vulkanAction.requirements.tools
    #expect(vulkanTools.map(\.name).sorted() == ["swift-format", "vulkan-generator"])
    let vulkanTool = try #require(vulkanTools.first { $0.name == "vulkan-generator" })
    #expect(vulkanTool.role == .semantic)
    guard case .artifact = vulkanTool.executable else {
        Issue.record("Vulkan generator must be a typed artifact executable")
        return
    }

}

@Test func waylandGenerationIsOneColliderOwnedAction() async throws {
    let workspace = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let root = FilePath(workspace.appendingPathComponent("swift-wayland").path)
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/native/ccache"),
        environment: ["PATH": "/usr/bin"])
    let nativeSDK = try WaylandColliderRecipe.buildNativeSDK(
        root: root,
        sdkRoot: FilePath("/cache/native-sdk/linux-x86_64"),
        environment: ["PATH": "/usr/bin"],
        target: NativeLinuxTarget(architecture: .x86_64),
        builder: builder)
    let scanner = nativeSDK.scanner
    let generation = try WaylandColliderRecipe.generate(
        root: root,
        generationRoot: FilePath("/cache/generation/wayland"),
        environment: ["PATH": "/usr/bin"],
        swiftPM: SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: fixtureSwiftPackageRoot,
                configuration: .debug,
                target: .host(identity: "x86_64-unknown-linux-gnu"),
                toolchainIdentity: "swiftc@fixture",
                execution: SwiftPMExecution(
                    platform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64,
                    inputArtifacts: [builder.environmentRecord],
                    dependencyCache: FilePath("/cache/swiftpm"))),
            scratchPath: FilePath(
                workspace.appendingPathComponent(
                    ".nucleus/swiftpm/fixture"
                ).path)),
        builder: builder,
        scanner: scanner)
    let task = generation.task
    guard let action = task.action else {
        Issue.record("Wayland generation must be one recipe-owned action")
        return
    }
    let generationCommands = try await actionCommands(
        in: task.action,
        files: nonEmptyDirectoryActionFileSystem())
    #expect(
        generation.tasks.flatMap(\.swiftProducts).map(\.qualifiedProduct) == [
            "swift-wayland:SwiftWaylandGen"
        ])
    #expect(task.swiftProducts.isEmpty)
    #expect(task.assessmentPolicy == .incremental)
    #expect(
        action.kind == ActionKind(rawValue: "wayland.generate-swift-sources"))
    #expect(generationCommands.count == 3)
    #expect(generationCommands.allSatisfy { $0.workingDirectory == root })
    // What generation writes is storage, never the checkout it reads.
    #expect(
        action.requirements.effects.filter { $0.access == .readWrite }
            .allSatisfy { !$0.scope.root.overlaps(root) })
    #expect(
        action.requirements.tools.map(\.role) == [.semantic, .semantic])
    #expect(
        action.requirements.tools.allSatisfy {
            if case .artifact = $0.executable { true } else { false }
        })
}

@Test func waylandGenerationWritesStorageAndNotTheCheckout() async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-wayland-generation-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let root = FilePath(workspace.appendingPathComponent("swift-wayland").path)
    let protocolDirectory = root.appending("Protocols/protocols")
    try FileManager.default.createDirectory(
        atPath: protocolDirectory.string,
        withIntermediateDirectories: true)
    try Data("<protocol name=\"fixture\"/>".utf8).write(
        to: URL(fileURLWithPath: protocolDirectory.appending("fixture.xml").string))

    let generationRoot = FilePath(
        workspace.appendingPathComponent("generation", isDirectory: true).path)
    let generatedDirectories = [
        root.appending("Sources/WaylandServerC"),
        root.appending("Sources/WaylandClientC"),
        root.appending("protocol-runtime/Sources/WaylandProtocolsC"),
        root.appending("protocol-runtime/Sources/WaylandProtocolTypes/Generated"),
        root.appending("Sources/WaylandServerDispatch/Generated"),
        root.appending("Sources/WaylandClientDispatch/Generated"),
    ]
    for directory in generatedDirectories {
        try FileManager.default.createDirectory(
            atPath: directory.string,
            withIntermediateDirectories: true)
        try Data("committed".utf8).write(
            to: URL(fileURLWithPath: directory.appending("committed.source").string))
    }

    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/native/ccache"),
        environment: ["PATH": "/usr/bin"])
    let nativeSDK = try WaylandColliderRecipe.buildNativeSDK(
        root: root,
        sdkRoot: FilePath("/cache/native-sdk/linux-x86_64"),
        environment: ["PATH": "/usr/bin"],
        target: NativeLinuxTarget(architecture: .x86_64),
        builder: builder)
    let generation = try WaylandColliderRecipe.generate(
        root: root,
        generationRoot: generationRoot,
        environment: ["PATH": "/usr/bin"],
        swiftPM: SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: fixtureSwiftPackageRoot,
                configuration: .debug,
                target: .host(identity: "x86_64-unknown-linux-gnu"),
                toolchainIdentity: "swiftc@fixture",
                execution: SwiftPMExecution(
                    platform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64,
                    inputArtifacts: [builder.environmentRecord],
                    dependencyCache: FilePath("/cache/swiftpm"))),
            scratchPath: FilePath("/cache/swiftpm/fixture")),
        builder: builder,
        scanner: nativeSDK.scanner)
    let action = try #require(generation.task.action)
    let context = ActionContext(
        files: ColliderRuntime().actionFileSystem(),
        cancellation: ActionCancellation {},
        logger: ActionLogger { _ in },
        commands: ActionCommandExecutor { _ in CommandResult(status: 1) },
        downloads: ActionDownloader { _, _ in })

    // A failed generation leaves the committed sources exactly as it found
    // them, because it never had any business writing them.
    await #expect(throws: (any Error).self) {
        try await action.execute(in: context)
    }
    for directory in generatedDirectories {
        #expect(
            FileManager.default.fileExists(
                atPath: directory.appending("committed.source").string))
    }

    let successfulContext = ActionContext(
        files: ColliderRuntime().actionFileSystem(),
        cancellation: ActionCancellation {},
        logger: ActionLogger { _ in },
        commands: ActionCommandExecutor { _ in
            for mapping in generation.mappings {
                try Data("generated".utf8).write(
                    to: URL(
                        fileURLWithPath: mapping.generated.appending("generated.marker")
                            .string))
            }
            return CommandResult(status: 0)
        },
        downloads: ActionDownloader { _, _ in })
    // Nor does a successful one: what it produced is storage, and adoption is
    // the separate act that moves it into the checkout.
    try await action.execute(in: successfulContext)
    for directory in generatedDirectories {
        #expect(
            FileManager.default.fileExists(
                atPath: directory.appending("committed.source").string))
        #expect(
            !FileManager.default.fileExists(
                atPath: directory.appending("generated.marker").string))
    }
    for mapping in generation.mappings {
        #expect(generatedDirectories.contains(mapping.committed))
        #expect(
            FileManager.default.fileExists(
                atPath: mapping.generated.appending("generated.marker").string))
    }
}

@Test func skiaRecipesBuildNativelyFromAColliderOwnedSourceView() async throws {
    let root = fixtureRepositoryRoot.appending("core")
    let environment = [
        "PATH": "/usr/bin",
        "NUCLEUS_ANDROID_NDK_HOME": "/opt/android-ndk",
    ]
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/ccache/native"),
        environment: environment)
    let linuxX86_64 = NativeLinuxTarget(architecture: .x86_64)
    let sources = try CoreColliderRecipe.prepareSkiaDependencies(
        root: root,
        downloadRoot: FilePath("/cache/inputs/skia"),
        materializationRoot: CoreColliderRecipe.skiaMaterializationRoot(
            cacheRoot: FilePath("/cache")),
        environment: environment,
        builder: builder.base)
    let sourceTask = try #require(
        sources.tasks.first { $0.id == CoreTaskIDs.sources })
    guard let sourceAction = sourceTask.action else {
        Issue.record("Skia source preparation must be a recipe-owned action")
        return
    }
    #expect(sourceAction.kind == "core.materialize-skia-dependencies")
    // Materializing DEPS used to write the Skia submodule, which made every
    // graph run modify a checkout the executing identity does not own, and
    // fails outright once it is not the owner. What it reads from the checkout
    // is unchanged; what it writes is a root Collider owns.
    let materializationRoot = CoreColliderRecipe.skiaMaterializationRoot(
        cacheRoot: FilePath("/cache"))
    let writesInsideTheCheckout = sourceAction.requirements.effects.contains {
        $0.access != .read && $0.scope.root.starts(with: root)
    }
    #expect(!writesInsideTheCheckout, "materializing DEPS still writes the checkout")
    let writesTheMaterializationRoot = sourceAction.requirements.effects.contains {
        $0.access == .readWrite && $0.scope.root == materializationRoot
    }
    #expect(writesTheMaterializationRoot)
    let gnInstall = try #require(
        sources.tasks.first { $0.id == CoreTaskIDs.gnInstall })
    guard let gnAction = gnInstall.action else {
        Issue.record("GN installation must be a recipe-owned action")
        return
    }
    #expect(gnAction.kind == "core.install-skia-gn")
    #expect(
        Set(gnInstall.dependencies) == [
            CoreTaskIDs.gnDownload,
            SandboxTaskIDs.dependencies,
        ])
    #expect(gnInstall.assessmentPolicy == .incremental)
    let gnCommands = try await actionCommands(in: gnInstall.action)
    #expect(gnCommands.count == 1)
    #expect(gnInstall.action?.requirements.executionPlatform == .linuxX86_64Native)
    #expect(gnInstall.action?.requirements.artifactTarget == .linuxX86_64)
    let linuxTask = try CoreColliderRecipe.buildSkiaLinux(
        root: root,
        exportDirectory: FilePath("/cache/native-deps/skia-linux-x86_64/exports"),
        environment: environment,
        target: linuxX86_64,
        sources: sources,
        builder: builder
    ).task
    // The build reads a Collider-owned view as its source root, beside the
    // checkout and the DEPS checkouts the view links to.
    #expect(linuxTask.dependencies.contains(CoreTaskIDs.skiaSourceView))
    let linuxEffects = try #require(linuxTask.action).requirements.effects
    #expect(linuxEffects.contains(ActionEffect(.read, scope: .input(sources.sourceViewPath))))
    #expect(
        linuxEffects.contains(
            ActionEffect(.read, scope: .input(root.appending("third-party/skia")))))
    #expect(linuxEffects.contains(ActionEffect(.read, scope: .input(materializationRoot))))
    let linuxCommands = try await actionCommands(in: linuxTask.action)
    #expect(linuxCommands[0].arguments.contains { $0.contains(#"cc="/usr/bin/clang""#) })
    #expect(linuxCommands[0].arguments.contains { $0.contains(#"cxx="/usr/bin/clang++""#) })
    let androidTask = try CoreColliderRecipe.buildSkiaAndroid(
        root: root,
        exportDirectory: FilePath("/cache/native-deps/skia-android-arm64/exports"),
        minimumAndroidAPI: 24,
        environment: environment,
        sources: sources,
        builder: builder
    ).task
    let androidCommands = try await actionCommands(in: androidTask.action)
    #expect(
        androidCommands[0].arguments.contains { $0.contains(#"target_ar="/usr/bin/llvm-ar""#) })
    #expect(
        androidCommands[0].arguments.contains {
            $0.contains(
                #"target_cc="/usr/bin/clang --target=aarch64-linux-android24 --sysroot=/opt/android-ndk-r30/toolchains/llvm/prebuilt/linux-x86_64/sysroot -fno-addrsig""#
            )
        })
    #expect(
        androidCommands[0].arguments.contains {
            $0.contains(
                #"target_cxx="/usr/bin/clang++ --target=aarch64-linux-android24 --sysroot=/opt/android-ndk-r30/toolchains/llvm/prebuilt/linux-x86_64/sysroot -fno-addrsig""#
            )
        })
    for task in [linuxTask, androidTask] {
        let action = try #require(task.action, "Skia provisioning must be a recipe-owned action")
        #expect(action.kind == "core.build-skia")
        let commands = try await actionCommands(in: task.action)
        #expect(commands.count == 3)
        #expect(commands[0].executable.spelledPath.hasSuffix("/gn"))
        #expect(commands[1].executable.spelledPath.hasSuffix("ninja"))
        #expect(
            action.requirements.effects.contains(
                ActionEffect(.read, scope: .input(builder.environmentRecordPath))))
        let workspaceKeys = Set(
            action.requirements.persistentWorkspaceEffects.map(\.workspace.identity.key))
        #expect(workspaceKeys == ["core-skia-intermediates", "core-skia-ccache"])
    }
}

@Test func skiaExportReplacesAFormerBuildDirectorySymlink() async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-skia-export-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }

    let legacyBuild = workspace.appendingPathComponent("legacy-build", isDirectory: true)
    try FileManager.default.createDirectory(
        at: legacyBuild,
        withIntermediateDirectories: true)
    let marker = legacyBuild.appendingPathComponent("preserved")
    try Data().write(to: marker)

    let sdkRoot = FilePath(workspace.appendingPathComponent("sdk").path)
    let exportDirectory = sdkRoot.appending("render/lib/skia-graphite")
    try FileManager.default.createDirectory(
        atPath: exportDirectory.removingLastComponent().string,
        withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: exportDirectory.string,
        withDestinationPath: legacyBuild.path)

    let root = fixtureRepositoryRoot.appending("core")
    let environment = [
        "PATH": "/usr/bin",
        "NUCLEUS_ANDROID_NDK_HOME": "/opt/android-ndk",
    ]
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath(
            workspace.appendingPathComponent("native/image-id").path),
        ccache: FilePath(workspace.appendingPathComponent("ccache").path),
        environment: environment)
    let sources = try CoreColliderRecipe.prepareSkiaDependencies(
        root: root,
        downloadRoot: FilePath("/cache/inputs/skia"),
        materializationRoot: CoreColliderRecipe.skiaMaterializationRoot(
            cacheRoot: FilePath("/cache")),
        environment: environment,
        builder: builder.base)
    let task = try CoreColliderRecipe.buildSkiaLinux(
        root: root,
        exportDirectory: exportDirectory,
        environment: environment,
        target: NativeLinuxTarget(architecture: .x86_64),
        sources: sources,
        builder: builder
    ).task
    let action = try #require(task.action)
    let context = ActionContext(
        files: ColliderRuntime().actionFileSystem(),
        cancellation: ActionCancellation {},
        logger: ActionLogger { _ in },
        commands: ActionCommandExecutor { _ in CommandResult(status: 0) },
        downloads: ActionDownloader { _, _ in })

    try await action.execute(in: context)

    #expect(
        try context.files.metadataWithoutFollowingSymlinks(for: exportDirectory)?.type
            == .directory)
    #expect(FileManager.default.fileExists(atPath: marker.path))
}

@Test func reactNativeSupportRecipesBuildNatively() async throws {
    let root = FilePath("/workspace/react-native")
    let environment = ["PATH": "/usr/bin"]
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/ccache/native"),
        environment: environment)
    let target = NativeLinuxTarget(architecture: .x86_64)
    let boost = try ReactNativeColliderRecipe.provisionBoost(
        root: root,
        cacheRoot: FilePath("/cache"),
        environment: environment
    ).active
    let dependencies = try fixtureReactNativeNodeModules(root: root)
    let codegen = try ReactNativeColliderRecipe.generateReactNativeCode(
        root: root,
        cacheRoot: FilePath("/cache"),
        dependencies: dependencies,
        environment: environment)
    let hermes = try ReactNativeColliderRecipe.buildHermes(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        sdkRoot: FilePath("/cache/native-sdk/linux-x86_64"),
        environment: environment,
        target: target,
        flavor: .release,
        dependencies: dependencies,
        skia: fixtureSkiaPrebuilt(target),
        builder: builder)
    let support = try ReactNativeColliderRecipe.buildSupportLibraries(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        sdkRoot: FilePath("/cache/native-sdk/linux-x86_64"),
        environment: environment,
        target: target,
        dependencies: dependencies,
        builder: builder)
    let runtime = try ReactNativeColliderRecipe.buildCxxRuntime(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        sdkRoot: FilePath("/cache/native-sdk/linux-x86_64"),
        environment: environment,
        target: target,
        flavor: .release,
        dependencies: dependencies,
        codegen: codegen.output,
        boost: boost,
        hermes: hermes,
        support: support,
        builder: builder)
    for (task, component) in [(support.task, "support"), (runtime.task, "runtime-release")] {
        guard let action = task.action else {
            Issue.record("RN native provisioning must be a recipe-owned action")
            continue
        }
        #expect(action.kind == "rn.run-native-build")
        let nativeOperations = try await actionCommands(in: task.action)
        #expect(!nativeOperations.isEmpty)
        let workspaces = action.requirements.persistentWorkspaceEffects
        #expect(
            Set(workspaces.map(\.workspace.identity.key))
                == ["rn-\(component)-intermediates", "rn-\(component)-ccache"])
        let compilerCache = try #require(
            workspaces.first { $0.workspace.identity.key == "rn-\(component)-ccache" })
        #expect(
            action.requirements.effects.contains(
                ActionEffect(.read, scope: .input(root.appending("third-party")))))
        #expect(action.requirements.effects.contains { $0.access == .readWrite })
        let configuresToolchain = nativeOperations.allSatisfy { operation in
            let invokesCMake = operation.executable.spelledPath.hasSuffix("cmake")
            return operation.environment["CCACHE_DIR"] == compilerCache.directory.string
                && operation.environment["LD_LIBRARY_PATH"] == nil
                && operation.arguments.contains("-DCMAKE_C_COMPILER=/usr/bin/clang")
                    == invokesCMake
                && operation.arguments.contains("-DCMAKE_CXX_COMPILER=/usr/bin/clang++")
                    == invokesCMake
        }
        #expect(configuresToolchain)
    }
    #expect(
        Set(runtime.task.dependencies) == [
            SandboxTaskIDs.dependencies,
            TaskID(rawValue: "rn.support.linux-x86_64"),
            TaskID(rawValue: "rn.codegen"),
            TaskID(rawValue: "rn.boost"),
            TaskID(rawValue: "rn.hermes.release.linux-x86_64"),
            TaskID(rawValue: "rn.javascript-dependencies"),
        ])
}

@Test func hermesRecipeBuildsAndMergesOnTheLinuxRole() async throws {
    let root = FilePath("/workspace/react-native")
    let environment = ["PATH": "/usr/bin"]
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/ccache/native"),
        environment: environment)
    let task = try ReactNativeColliderRecipe.buildHermes(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        sdkRoot: FilePath("/cache/native-sdk/linux-x86_64"),
        environment: environment,
        target: NativeLinuxTarget(architecture: .x86_64),
        flavor: .release,
        dependencies: fixtureReactNativeNodeModules(root: root),
        skia: fixtureSkiaPrebuilt(NativeLinuxTarget(architecture: .x86_64)),
        builder: builder
    ).task
    guard let action = task.action else {
        Issue.record("Hermes provisioning must be a recipe-owned action")
        return
    }
    #expect(action.kind == "rn.run-native-build")
    let commands = try await actionCommands(in: task.action)
    try #require(commands.count == 4)
    let configure = commands[0]
    let build = commands[1]
    let merge = commands[2]
    let export = commands[3]
    #expect(configure.executable.spelledPath.hasSuffix("cmake"))
    #expect(
        configure.arguments.contains {
            $0.hasPrefix("-DJSI_DIR=/") && $0.hasSuffix("/ReactCommon/jsi")
        })
    // The Linux role builds Hermes natively, so it compiles its own host
    // tools rather than importing another build's.
    #expect(!configure.arguments.contains { $0.hasPrefix("-DIMPORT_HOST_COMPILERS=") })
    #expect(
        task.dependencies.contains(
            TaskID(rawValue: "rn.javascript-dependencies")))
    #expect(build.executable.spelledPath.hasSuffix("ninja"))
    #expect(
        ([merge.executable.spelledPath] + merge.arguments).contains {
            $0.hasSuffix("/tools/merge-static-archives.sh")
        })
    #expect(
        ([export.executable.spelledPath] + export.arguments).contains {
            $0.contains("libhermes_lean_combined.a")
        })
    #expect(
        Set(action.requirements.persistentWorkspaceEffects.map(\.workspace.identity.key))
            == ["rn-hermes-release-intermediates", "rn-hermes-release-ccache"])
    #expect(action.requirements.executionPlatform == .linuxX86_64Native)
    #expect(action.requirements.artifactTarget == .linuxX86_64)
    #expect(
        task.dependencies.contains(
            TaskID(rawValue: "native-deps.skia.linux-x86_64")))
}

@Test func waylandBuildsNativelyAndProducesItsOwnScanner() async throws {
    let root = FilePath("/workspace/swift-wayland")
    let sdkRoot = FilePath("/cache/native-sdk/linux-x86_64")
    let environment = ["PATH": "/usr/bin"]
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/ccache/native"),
        environment: environment)
    let artifacts = try WaylandColliderRecipe.buildNativeSDK(
        root: root,
        sdkRoot: sdkRoot,
        environment: environment,
        target: NativeLinuxTarget(architecture: .x86_64),
        builder: builder)
    let task = artifacts.task

    #expect(Set(task.dependencies) == [SandboxTaskIDs.dependencies])
    #expect(
        artifacts.scanner.path
            == FilePath("/cache/native-sdk/linux-x86_64/wayland/bin/wayland-scanner"))
    #expect(task.action?.kind == "wayland.build-native-sdk")
    let commands = try await actionCommands(in: task.action)
    let setup = try #require(
        commands.map { ([$0.executable.spelledPath] + $0.arguments).joined(separator: " ") }
            .first { $0.contains("-Dscanner=true") })
    #expect(task.action?.requirements.executionPlatform == .linuxX86_64Native)
    #expect(task.action?.requirements.artifactTarget == .linuxX86_64)
    #expect(setup.contains(sdkRoot.appending("wayland").string))
    #expect(!setup.contains("--cross-file"))
}

@Test func mesonBuildDirectoryConfiguresNativelyWithTheHostToolchain() {
    let build = MesonBuildDirectory(
        path: "/build",
        source: "/src",
        target: NativeLinuxTarget(architecture: .x86_64),
        options: ["-Dbuildtype=release"])

    #expect(
        build.configureArguments == ["meson", "setup", "/build", "/src", "-Dbuildtype=release"])
    // The document records the whole configure command, so a build directory
    // set up from different options is discarded rather than reconfigured.
    #expect(build.documentContent.contains("-Dbuildtype=release"))
}

@Test func mesonSetupScriptDiscardsADirectoryConfiguredFromSomethingElse() {
    let build = MesonBuildDirectory(
        path: "/build/wayland",
        source: "/src",
        target: NativeLinuxTarget(architecture: .x86_64),
        options: ["--prefix=/sdk"])
    let script = build.setupScript

    // The document lives inside the directory it configured, so the two are
    // discarded together and can never disagree.
    #expect(script.contains("'/build/wayland/nucleus-configuration.ini'"))
    // Discarding a configuration removes the directory the build owns.
    #expect(script.contains("rm -rf '/build/wayland'"))
    // An already-configured directory is left for meson's own incremental
    // machinery rather than reconfigured.
    #expect(script.contains("if [ ! -f '/build/wayland/meson-private/coredata.dat' ]; then"))
    #expect(!script.contains("--reconfigure"))
    // Meson pins dependency libraries to absolute paths at setup, so the
    // recorded configuration also fingerprints the host's installed packages,
    // and a changed host discards the directory.
    #expect(script.contains("# nucleus-environment: "))
    #expect(script.contains("dpkg-query -W"))
    // The heredoc terminator must start its own line for the shell to see it.
    #expect(script.contains("\nNUCLEUS_MESON_CONFIGURATION\n"))
}

@Test func reactNativeSDKPublishesArchitectureMatchedArtifacts() throws {
    let root = FilePath("/workspace/react-native")
    let sdkRoot = FilePath("/cache/native-sdk/linux-x86_64")
    let target = NativeLinuxTarget(architecture: .x86_64)
    let environment = ["PATH": "/usr/bin"]
    let builder = try fixtureSandbox(
        environmentRecordPath: FilePath("/cache/native/image-id"),
        ccache: FilePath("/cache/ccache/native"),
        environment: environment)
    let boost = try ReactNativeColliderRecipe.provisionBoost(
        root: root,
        cacheRoot: FilePath("/cache"),
        environment: environment
    ).active
    let dependencies = try fixtureReactNativeNodeModules(root: root)
    let codegen = try ReactNativeColliderRecipe.generateReactNativeCode(
        root: root,
        cacheRoot: FilePath("/cache"),
        dependencies: dependencies,
        environment: environment)
    let hermes = try ReactNativeColliderRecipe.buildHermes(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        sdkRoot: sdkRoot,
        environment: environment,
        target: target,
        flavor: .release,
        dependencies: dependencies,
        skia: fixtureSkiaPrebuilt(target),
        builder: builder)
    let support = try ReactNativeColliderRecipe.buildSupportLibraries(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        sdkRoot: sdkRoot,
        environment: environment,
        target: target,
        dependencies: dependencies,
        builder: builder)
    let runtime = try ReactNativeColliderRecipe.buildCxxRuntime(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        sdkRoot: sdkRoot,
        environment: environment,
        target: target,
        flavor: .release,
        dependencies: dependencies,
        codegen: codegen.output,
        boost: boost,
        hermes: hermes,
        support: support,
        builder: builder)
    let nativeArtifacts = try ReactNativeColliderRecipe.publishNativeSDK(
        root: root,
        nodeModules: fixtureJavaScriptWorkspace,
        codegen: fixtureCodegenRoot,
        sdkRoot: sdkRoot,
        target: target,
        dependencies: dependencies,
        boost: boost,
        hermes: [.release: hermes, .development: hermes],
        support: support,
        runtime: [.release: runtime, .development: runtime])
    let native = nativeArtifacts.task

    #expect(
        Set(native.dependencies) == [
            TaskID(rawValue: "rn.boost"),
            TaskID(rawValue: "rn.cxx.release.linux-x86_64"),
            TaskID(rawValue: "rn.hermes.release.linux-x86_64"),
            TaskID(rawValue: "rn.javascript-dependencies"),
            TaskID(rawValue: "rn.support.linux-x86_64"),
        ])
    #expect(
        native.outputs.allSatisfy {
            $0.path.string.hasPrefix("/cache/native-sdk/linux-x86_64/rn/")
        })
}

@Test func prefixMappingResolvesTheMostSpecificRootForEachCompiler() {
    func context(workspace: String, cache: String, build: String?) -> WorkspaceContext {
        WorkspaceContext(
            root: FilePath(workspace),
            environment: [:],
            runtime: ColliderRuntime(),
            cacheRoot: FilePath(cache),
            hostBuildRoot: build.map { FilePath($0) })
    }
    func names(_ values: [String]) -> [String] {
        values.compactMap { value in
            guard let range = value.range(of: "=/nucleus-") else { return nil }
            return String(value[range.upperBound...])
        }
    }
    // Swift stops at the first mapping that matches; Clang keeps going and
    // takes the last. Applying a list the way its compiler does is the only
    // way this asserts what reaches the recorded path.
    func applying(_ mapping: String, to path: String) -> String? {
        let parts = mapping.split(separator: "=", maxSplits: 1).map(String.init)
        guard path.hasPrefix(parts[0]) else { return nil }
        return parts[1] + path.dropFirst(parts[0].count)
    }
    func swiftMapped(_ path: String, _ flags: [String]) -> String {
        let mappings = flags.filter { $0 != "-file-prefix-map" }
        return mappings.lazy.compactMap { applying($0, to: path) }.first ?? path
    }
    func clangMapped(_ path: String, _ flags: [String]) -> String {
        let mappings = flags.map { String($0.dropFirst("-ffile-prefix-map=".count)) }
        return mappings.compactMap { applying($0, to: path) }.last ?? path
    }

    // The store layout, where the build root sits beside the cache root and
    // the per-checkout scratch sits under the build root.
    let stored = context(
        workspace: "/Users/builder/Library/Developer/Nucleus/Collider/work/nucleus/nucleus",
        cache: "/Library/Nucleus/Collider/cache",
        build: "/Library/Nucleus/Collider/state/build")
    let flags = stored.filePrefixMapFlags
    let scratch = WorkspaceContext.hostSwiftPMScratchRoot(
        root: stored.root,
        hostBuildRoot: stored.hostBuildRoot)
    let file = scratch.appending("unsanitized/out/module.pcm").string

    // The scratch path contains a digest of the checkout path, so a mapping
    // that resolves through the build root instead carries the checkout into
    // the recorded path.
    #expect(swiftMapped(file, flags.swift) == "/nucleus-swiftpm-scratch/unsanitized/out/module.pcm")
    #expect(clangMapped(file, flags.clang) == "/nucleus-swiftpm-scratch/unsanitized/out/module.pcm")

    // The same requirement in the layout with no machine store, where the
    // build, artifact, and identity roots are all inside the cache root.
    let unstored = context(
        workspace: "/Library/Nucleus/checkout",
        cache: "/Library/Nucleus/Collider/cache",
        build: nil)
    let plain = unstored.filePrefixMapFlags
    let identityFile = unstored.identityRoot.appending("record").string
    #expect(swiftMapped(identityFile, plain.swift) == "/nucleus-identity/record")
    #expect(clangMapped(identityFile, plain.clang) == "/nucleus-identity/record")

    // And the sequence itself stays out of identity: two placements of one
    // revision emit the same roots in the same order.
    let elsewhere = context(
        workspace: "/opt/n", cache: "/var/tmp/collider-store", build: nil
    ).filePrefixMapFlags
    #expect(names(plain.swift) == names(elsewhere.swift))
    #expect(names(plain.clang) == names(elsewhere.clang))
    #expect(names(plain.clang) == names(plain.swift).reversed())
    #expect(Set(names(plain.swift)).isSuperset(of: ["cache", "workspace", "swiftpm-scratch"]))
}

/// Placement independence is an equality between two placements, not the
/// absence of a declared root in one.
///
/// The declared-identity test above asserts the absence: encoding rejects a
/// declared root it finds. A shared build store disagreed with it anyway,
/// because the identity that divided contained no root at all. The
/// placement-mapping flags canonicalized correctly in both checkouts and were
/// emitted in two orders, so two encodings that each passed the absence check
/// were still not equal. An absence cannot see that; only comparing two
/// placements can.
/// Every string in every identity resolves to a placement-independent value.
///
/// The declared-identity test rejects a *declared* root, which is the leak that
/// divides two checkouts on one machine. This is the wider property: an
/// absolute host path that no declared root covers divides two machines, and
/// nothing rejects it. Reporting them together is what turns a count in a plan
/// into a list that can be worked through.
@Test func everyTaskIdentityIsPlacementIndependent() async throws {
    let workspace = try await SharedFixtureCatalog.shared.workspace()
    let context = workspace.context
    let catalog = workspace.catalog
    let digest = ArtifactDigest(bytes: Array(repeating: 7, count: 32))
    let map = context.identityPathMap
    // Every root this workspace resolves through is declared, so a path this
    // host owns surviving canonicalization is a path no other machine can
    // reproduce. The assertion is that there are none, rather than that the
    // remaining ones share a directory: sharing one only hid them behind warm
    // state this host happened to keep.
    // Prefixes only this host owns. `/usr/local` is deliberately absent: it
    // exists inside the Linux images too, where it is the container's own and
    // carries no placement, and this host's package prefix is `/opt/homebrew`.
    let hostOwnedRoots = [
        "/Library/", "/Users/", "/private/", "/var/", "/Applications/",
        "/opt/homebrew/",
    ]
    let fixtureToolRoot = "/fixture/"
    let leaked = Mutex<[String: Set<String>]>([:])
    let observed = Mutex<Set<TaskID>>([])
    func scan(_ task: TaskID, _ nodes: [IdentityTrace.Node]) {
        for node in nodes {
            switch node {
            case .string(let value), .path(let value), .enumeration(let value):
                // A container-internal path is placement-independent by
                // construction, so the question is only whether a path this
                // host owns survived. A search-path value is a list, so its
                // elements are judged one at a time rather than as one string.
                for element in map.canonicalize(value).split(separator: ":") {
                    let candidate = String(element)
                    guard hostOwnedRoots.contains(where: candidate.hasPrefix),
                        !candidate.hasPrefix(fixtureToolRoot)
                    else { continue }
                    leaked.withLock {
                        _ = $0[task.rawValue, default: []].insert(candidate)
                    }
                }
            case .nested(let children), .record(let children):
                scan(task, children)
            case .optional(let children):
                if let children { scan(task, children) }
            case .sequence(let groups):
                for group in groups { scan(task, group) }
            case .bytes, .integer, .boolean:
                continue
            }
        }
    }
    func services(
        _ role: BuildRole, otherRoleIdentities: [TaskID: ArtifactDigest]?
    ) -> TaskPlanningServices {
        TaskPlanningServices(
            executorContext: BuildExecutorContext(role: role),
            identityPathMap: map,
            digestBytes: { ArtifactDigest.sha256(Data($0)) },
            digestFile: { _ in digest },
            digestTree: { _ in digest },
            digestSourceCheckout: { _ in digest },
            semanticToolIdentity: { _, _ in
                ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
            },
            taskState: { _ in .missing },
            otherRoleIdentities: otherRoleIdentities,
            validateOutputs: { _ in },
            observeIdentity: { task, _, bytes in
                _ = observed.withLock { $0.insert(task) }
                guard let nodes = IdentityTrace.decode(bytes) else { return }
                scan(task, nodes)
            })
    }

    // Each role computes the identities of the tasks it executes, and the
    // cross-role stage those of the tasks that consume the other role's work,
    // so every task is hashed by one of the four plans and only by them.
    // One plan per pass covers every entrypoint at once: `observeIdentity`
    // fires per identity computed, and planning entrypoints separately would
    // rescan every task they share.
    var reachable: Set<TaskID> = []
    for role in BuildRole.allCases {
        for indexed in [false, true] {
            var session = try ColliderPlanningSession(
                catalog: catalog,
                services: services(role, otherRoleIdentities: nil))
            let selected = Set(
                try session.preparedCatalog.selectedTasks(for: catalog.publicEntrypoints))
            reachable.formUnion(selected)
            if indexed {
                session = try ColliderPlanningSession(
                    catalog: catalog,
                    services: services(
                        role,
                        otherRoleIdentities: Dictionary(
                            catalog.tasks.map { ($0.id, digest) }, uniquingKeysWith: { $1 })))
            }
            _ = try await session.plan(
                requests: catalog.publicEntrypoints,
                rebuildSelected: false,
                lowerings: [SwiftPMLowering()])
        }
    }

    // Coverage is the point: an identity nobody computed is an identity nobody
    // checked.
    let inspected = observed.withLock { $0 }
    #expect(reachable.subtracting(inspected).isEmpty)
    #expect(!reachable.isEmpty)

    let found = leaked.withLock { $0 }
    let report = found.keys.sorted().flatMap { task in
        ["\(task)"] + (found[task] ?? []).sorted().map { "    \($0)" }
    }
    #expect(found.isEmpty, Comment(rawValue: report.joined(separator: "\n")))
}

/// Each role's own plan builds and tests its own Swift packages.
///
/// A lane of package tests has no action of its own: it belongs to the role
/// its Swift requirements build on. Placed nowhere, it counted as every
/// role's, and the role that owns it dropped it for consuming the other
/// role's work, so neither role tested its packages.
@Test func eachRolePlansItsOwnSwiftPackageTests() async throws {
    let workspace = try await SharedFixtureCatalog.shared.workspace()
    let catalog = workspace.catalog
    let digest = ArtifactDigest(bytes: Array(repeating: 7, count: 32))
    for role in BuildRole.allCases {
        var session = try ColliderPlanningSession(
            catalog: catalog,
            services: TaskPlanningServices(
                executorContext: BuildExecutorContext(role: role),
                identityPathMap: workspace.context.identityPathMap,
                digestBytes: { ArtifactDigest.sha256(Data($0)) },
                digestFile: { _ in digest },
                digestTree: { _ in digest },
                digestSourceCheckout: { _ in digest },
                semanticToolIdentity: { _, _ in
                    ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
                },
                taskState: { _ in .missing },
                validateOutputs: { _ in }))
        let plan = try await session.plan(
            requests: catalog.publicEntrypoints,
            rebuildSelected: false,
            lowerings: [SwiftPMLowering()])
        let tests = plan.loweredTasks.filter {
            $0.task.id.rawValue.hasPrefix("swift.package.test.")
        }
        #expect(!tests.isEmpty, "the \(role.rawValue) role plans no package tests")
        for test in tests {
            #expect(
                test.task.action?.requirements.executionPlatform?.operatingSystem
                    == role.runner.operatingSystem,
                "\(test.task.id) runs off the \(role.rawValue) role")
        }
    }
}

/// CI spreads a role across parallel jobs: one runs the dependencies part,
/// and each shard runs its share of the role's leaves. Together they must run
/// exactly what the whole role runs, every leaf in exactly one shard, and no
/// shard may execute a dependency the dependencies part already produced.
@Test func aRolesPartitionsTogetherRunTheWholeRole() async throws {
    let workspace = try await SharedFixtureCatalog.shared.workspace()
    let catalog = workspace.catalog
    let digest = ArtifactDigest(bytes: Array(repeating: 7, count: 32))
    for role in BuildRole.allCases {
        func declared(_ partition: RolePartition?) async throws -> Set<TaskID> {
            var session = try ColliderPlanningSession(
                catalog: catalog,
                services: TaskPlanningServices(
                    executorContext: BuildExecutorContext(role: role),
                    identityPathMap: workspace.context.identityPathMap,
                    digestBytes: { ArtifactDigest.sha256(Data($0)) },
                    digestFile: { _ in digest },
                    digestTree: { _ in digest },
                    digestSourceCheckout: { _ in digest },
                    semanticToolIdentity: { _, _ in
                        ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
                    },
                    taskState: { _ in .missing },
                    partition: partition,
                    validateOutputs: { _ in }))
            let plan = try await session.plan(
                requests: catalog.publicEntrypoints,
                rebuildSelected: false,
                lowerings: [SwiftPMLowering()])
            return Set(plan.declaredEntries.filter { $0.foreignRole == nil }.map(\.task))
        }
        let whole = try await declared(nil)
        let dependencies = try await declared(.dependencies)
        let count = 3
        var shards: [Set<TaskID>] = []
        for index in 1...count {
            shards.append(try await declared(.shard(index: index, count: count)))
        }
        let leaves = shards.map { $0.subtracting(dependencies) }
        #expect(
            dependencies.union(shards.reduce(into: Set()) { $0.formUnion($1) }) == whole,
            "the \(role.rawValue) role's parts do not add up to the role")
        #expect(
            leaves.map(\.count).reduce(0, +)
                == whole.subtracting(dependencies).count,
            "a \(role.rawValue) leaf runs in more than one shard")
        #expect(leaves.allSatisfy { !$0.isEmpty }, "a \(role.rawValue) shard runs nothing")
    }
}

@Test func oneBuildContextHasOneIdentityFromTwoPlacements() {
    func identity(workspace: String, cache: String) -> [UInt8] {
        let context = WorkspaceContext(
            root: FilePath(workspace),
            environment: [:],
            runtime: ColliderRuntime(),
            cacheRoot: FilePath(cache))
        let flags = context.filePrefixMapFlags
        return SwiftBuildContext(
            packageRoot: FilePath(workspace).appending("collider"),
            configuration: .debug,
            target: .host(identity: "aarch64-macos"),
            toolchainIdentity: "fixture-toolchain",
            swiftFlags: flags.swift,
            cFlags: flags.clang,
            cxxFlags: flags.clang,
            identityPathMap: context.identityPathMap
        ).identityBytes
    }

    // The authoritative checkout, whose cache path is the longer of the two,
    // so the map's sort reaches the cache first.
    let authoritative = identity(
        workspace: "/Library/Nucleus/checkout",
        cache: "/Library/Nucleus/Collider/cache")
    // A runner work tree, whose workspace path is longer than either, so the
    // sort reaches the workspace first instead.
    let runner = identity(
        workspace: "/Users/builder/Library/Developer/Nucleus/Collider/work/nucleus/nucleus",
        cache: "/Library/Nucleus/Collider/cache")
    // And a placement that shares neither property with either.
    let elsewhere = identity(
        workspace: "/opt/n",
        cache: "/var/tmp/collider-store")

    #expect(authoritative == runner)
    #expect(authoritative == elsewhere)
}

@Test func packagingCompilesRuntimeProductsWithoutProductProvenance() async throws {
    let root = try #require(
        discoverWorkspaceRoot(from: FileManager.default.currentDirectoryPath))
    let provenance = [
        "NUCLEUS_PRODUCT_SOURCE_AUTHORITY": "protected-main",
        "NUCLEUS_PRODUCT_SOURCE_COMMIT": String(repeating: "a", count: 40),
        "NUCLEUS_PRODUCT_SOURCE_REF": "refs/heads/main",
        "NUCLEUS_PRODUCT_PRODUCER_TRUST_DOMAIN": "protected-main-ci",
    ]
    let catalog = try await ComponentRegistry(
        context: WorkspaceContext(
            root: root,
            environment: [:],
            runtime: ColliderRuntime())
    ).componentCatalog(
        environment: provenance,
        hostAugmentation: HostCatalogAugmentation.none)

    let requirements = catalog.tasks.flatMap(\.swiftProducts)
        .filter { $0.package == "nucleus" }
    #expect(!requirements.isEmpty)
    for name in provenance.keys {
        #expect(
            requirements.allSatisfy { $0.environment[name] == nil },
            "\(name) reached a Swift product requirement")
    }

    // The supervisor is one of the products both lanes name, so it is where the
    // two environments are actually compared rather than merely filtered.
    let supervisor = requirements.filter { $0.product == "NucleusSessionSupervisor" }
    #expect(supervisor.count > 1)
    #expect(Set(supervisor.map(\.environment)).count == 1)
}

@Test
func askingToRebuildThePackagesSelectsThePackages() async throws {
    let catalog = try await sharedFixtureCatalog()
    let selected = Set(
        try ColliderPlanner().selectedTasks(
            in: catalog,
            requests: [
                ComponentEntrypointRequest(
                    spelling: "linux-runtime",
                    entrypoint: LinuxEntrypoints.packageRuntime)
            ]))

    // Rebuilding forces the tasks a selection names rather than everything
    // beneath them. An entrypoint that named only its terminal storage tasks
    // answered a request to rebuild the packages by rebuilding none of them,
    // and the cohort upstream of them was reused however often it was asked
    // for. Naming the cohort is also what lets the delivery phase ask whether
    // one reproduces: it re-assembles at the identity it already has, and
    // publication meets the manifest the store retained.
    for architecture in [PlatformArchitecture.x86_64] {
        #expect(
            selected.contains(
                TaskID(rawValue: "linux.\(architecture.rawValue).package-cohort")))
        #expect(
            selected.contains(
                TaskID(
                    rawValue: "linux.\(architecture.rawValue).package-product-publication")))
    }
}

/// Protected main's sweep reads every prebuilt native dependency and builds
/// none: no consumer entrypoint reaches a third-party native build or the
/// packaging that publishes it. Only `native-deps` does.
@Test func theVerificationSweepNeverBuildsThirdPartyNativeCode() async throws {
    let catalog = try await sharedFixtureCatalog()
    let planner = ColliderPlanner()
    let tasks = Dictionary(uniqueKeysWithValues: catalog.tasks.map { ($0.id, $0) })
    func closure(_ requests: [ComponentEntrypointRequest]) throws -> Set<TaskID> {
        var reached: Set<TaskID> = []
        var pending = try planner.selectedTasks(in: catalog, requests: requests)
        while let next = pending.popLast() {
            guard reached.insert(next).inserted else { continue }
            pending += tasks[next]?.dependencies ?? []
        }
        return reached
    }
    let producers: Set<TaskID> = Set(
        catalog.tasks.map(\.id).filter {
            $0.rawValue.hasPrefix("native-deps.package.") || $0.rawValue.hasPrefix("core.skia.")
        })
    #expect(producers.count == 6)
    // Skia's sources and build tools serve only its build.
    let sourceTasks: Set<TaskID> = [
        CoreTaskIDs.sources, CoreTaskIDs.skiaSourceView, CoreTaskIDs.gnDownload,
        CoreTaskIDs.macOSGNDownload, CoreTaskIDs.macOSNinjaDownload,
    ]

    let sweep = try closure(ComponentRegistry.verificationRequests(selection: "all"))
    #expect(sweep.contains(TaskID(rawValue: "native-deps.skia.linux-x86_64")))
    #expect(
        sweep.isDisjoint(with: producers.union(sourceTasks)),
        "\(sweep.intersection(producers.union(sourceTasks)).map(\.rawValue).sorted())")

    let nativeDependencies = try closure([
        ComponentEntrypointRequest(entrypoint: .build, selection: "native-deps")
    ])
    #expect(producers.isSubset(of: nativeDependencies))
}

@Test func theVerificationSweepBuildsEverythingSDKPackagingCopiesOut() async throws {
    let catalog = try await sharedFixtureCatalog()
    let planner = ColliderPlanner()
    let packaging = Set(
        try planner.selectedTasks(
            in: catalog,
            requests: [ComponentRegistry.sdkReleaseRequest]))
    let sweep = Set(
        try planner.selectedTasks(
            in: catalog,
            requests: ComponentRegistry.verificationRequests(selection: "all")))

    // Selection names the requested tasks; the release consumes the
    // documentation and the bundles, so they are planned with it.
    #expect(packaging.contains(CoreTaskIDs.sdkRelease))
    #expect(
        packaging.subtracting(sweep).isEmpty,
        "\(packaging.subtracting(sweep).map(\.rawValue).sorted())")
}
