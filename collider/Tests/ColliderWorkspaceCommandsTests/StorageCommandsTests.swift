import ArgumentParser
import ColliderCore
import ColliderEngine
import ColliderRuntime
import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderWorkspaceCommands

private final class StorageConsoleCapture: Sendable {
    private let storage = Mutex("")

    var text: String {
        storage.withLock { $0 }
    }

    func write(_ value: Data) {
        storage.withLock { $0 += String(decoding: value, as: UTF8.self) }
    }
}

private struct WorkspaceFixtureIdentity: ColliderActionIdentity {
    let value: String

    func encode(into encoder: inout IdentityEncoder) {
        encoder.append(value)
    }
}

private struct WorkspaceFixtureAction: ColliderAction {
    static let kind: ActionKind = "fixture.workspace"

    let workspace: PersistentWorkspaceDeclaration
    var identity: WorkspaceFixtureIdentity {
        WorkspaceFixtureIdentity(value: workspace.identity.key)
    }
    var requirements: ActionRequirements {
        ActionRequirements(
            persistentWorkspaceEffects: [
                ActionPersistentWorkspaceEffect(
                    workspace: workspace,
                    directory: workspace.directory(in: "/store/workspaces"))
            ],
            executionPlatform: .linuxX86_64Native,
            artifactTarget: workspace.identity.artifactTarget)
    }

    func execute(in _: ActionContext) async throws {}
}

private struct ReconstructFixtureIdentity: ColliderActionIdentity {
    let input: FilePath
    let output: FilePath

    func encode(into encoder: inout IdentityEncoder) {
        encoder.append(path: input)
        encoder.append(path: output)
    }
}

private struct ReconstructFixtureAction: ColliderAction {
    static let kind: ActionKind = "fixture.reconstruct"

    let input: FilePath
    let output: FilePath
    var identity: ReconstructFixtureIdentity {
        ReconstructFixtureIdentity(input: input, output: output)
    }
    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .input(input)),
                ActionEffect(.write, scope: .output(output.removingLastComponent())),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        let bytes = try context.files.read(input)
        try context.files.createDirectory(output.removingLastComponent())
        try context.files.write(bytes, to: output)
    }
}

private func fixtureWorkspace(
    key: String = "fixture-build",
    retentionPolicy: StorageRetentionPolicy = .explicitClean
) -> PersistentWorkspaceDeclaration {
    PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: key,
            artifactTarget: .linuxX86_64,
            role: "build"),
        capacityBytes: 128 * 1_024 * 1_024,
        retentionPolicy: retentionPolicy)
}

/// Creates `workspace`'s directory in the store under `root`, holding
/// `bytes` of content, as the Linux sandbox would have.
@discardableResult
private func materialize(
    _ workspace: PersistentWorkspaceDeclaration,
    root: URL,
    bytes: Int = 4_096
) throws -> URL {
    try materializeWorkspaceDirectory(
        named: workspace.identity.directoryName, root: root, bytes: bytes)
}

@discardableResult
private func materializeWorkspaceDirectory(
    named name: String,
    root: URL,
    bytes: Int = 4_096
) throws -> URL {
    let directory = root.appendingPathComponent("cache/workspaces/\(name)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(repeating: 1, count: bytes).write(to: directory.appendingPathComponent("state"))
    return directory
}

private func repositoryContext(
    root: URL,
    runtime: ColliderRuntime,
    cacheRoot: URL? = nil,
    console: CommandConsole = .processDefault
) -> WorkspaceContext {
    let cache = cacheRoot ?? root.appendingPathComponent("cache", isDirectory: true)
    return WorkspaceContext(
        root: FilePath(root.path),
        environment: ["HOME": root.path],
        runtime: runtime,
        console: console,
        cacheRoot: FilePath(cache.path),
        hostBuildRoot: FilePath(root.appendingPathComponent("host-build").path),
        artifactRoot: FilePath(root.appendingPathComponent("host-artifacts").path),
        logRoot: FilePath(root.appendingPathComponent("host-logs").path))
}

@Test func cacheStatusTotalsWhatCollidesStateWeighs() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-status-totals-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try materialize(fixtureWorkspace(key: "first-build"), root: root)
    try materialize(fixtureWorkspace(key: "second-build"), root: root)
    let output = StorageConsoleCapture()
    let console = CommandConsole(
        format: .text,
        progress: .never,
        standardOutputIsTerminal: false,
        standardErrorIsTerminal: false,
        standardOutput: output.write,
        standardError: output.write)
    try await StorageCommands(
        context: repositoryContext(root: root, runtime: ColliderRuntime(), console: console),
        catalog: ComponentCatalog(components: [], publicEntrypoints: [])
    ).status()

    #expect(output.text.contains("storage-total:"))
    #expect(output.text.contains("2 workspaces"))
    #expect(output.text.contains("persistent-workspace:first-build-"))
    // Declared host roots need a recursive walk, so an unmeasured total must
    // say what it left out rather than under-report the host as smaller.
    #expect(output.text.contains("declared roots not measured"))
    #expect(!output.text.contains("declared roots 0 B"))
}

@Test func cacheStatusReportsUnknownOwnedPathsAndPruneKeepsThem() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-status-unknown-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = root.appendingPathComponent("cache", isDirectory: true)
    let unknown = cache.appendingPathComponent("undeclared", isDirectory: true)
    try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: true)
    let output = StorageConsoleCapture()
    let console = CommandConsole(
        format: .text,
        progress: .never,
        standardOutputIsTerminal: false,
        standardErrorIsTerminal: false,
        standardOutput: output.write,
        standardError: output.write)

    try await StorageCommands(
        context: repositoryContext(
            root: root, runtime: ColliderRuntime(), cacheRoot: cache, console: console),
        catalog: ComponentCatalog(components: [], publicEntrypoints: [])
    ).status()
    #expect(output.text.contains("/cache/undeclared"))

    try await StorageCommands(
        context: repositoryContext(root: root, runtime: ColliderRuntime(), cacheRoot: cache),
        catalog: ComponentCatalog(components: [], publicEntrypoints: [])
    ).prune(dryRun: false)
    #expect(FileManager.default.fileExists(atPath: unknown.path))
}

@Test func repositoryPruneEnforcesBoundedDiagnosticHistory() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-diagnostic-retention-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let context = repositoryContext(root: root, runtime: ColliderRuntime())
    let history = URL(
        fileURLWithPath: context.logRoot.appending("diagnostics").string,
        isDirectory: true)
    try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
    let oldest = history.appendingPathComponent("oldest.log")
    let middle = history.appendingPathComponent("middle.log")
    let newest = history.appendingPathComponent("newest.log")
    for entry in [oldest, middle, newest] {
        try Data(entry.lastPathComponent.utf8).write(to: entry)
    }
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1)],
        ofItemAtPath: oldest.path)
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 2)],
        ofItemAtPath: middle.path)
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 3)],
        ofItemAtPath: newest.path)

    let owner = ComponentID(rawValue: "fixture")
    let catalog = ComponentCatalog(
        components: [
            try ComponentDefinition(
                descriptor: ComponentDescriptor(
                    id: owner,
                    canonicalName: "fixture",
                    directoryName: "fixture"),
                tasks: [],
                entrypoints: [],
                storage: [
                    StorageDeclaration(
                        id: "fixture-diagnostics",
                        owner: owner,
                        producers: [.runtime("fixture")],
                        storageClass: .diagnostic,
                        root: FilePath(history.path),
                        safetyRoot: context.logRoot,
                        retentionPolicy: .boundedHistory(maximumEntries: 2))
                ])
        ],
        publicEntrypoints: [])

    try await StorageCommands(context: context, catalog: catalog).prune(dryRun: false)

    #expect(!FileManager.default.fileExists(atPath: oldest.path))
    #expect(FileManager.default.fileExists(atPath: middle.path))
    #expect(FileManager.default.fileExists(atPath: newest.path))
}

@Test func repositoryCleanRemovesOnlyTheSelectedComponentsDeclaredWorkspaces() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-workspace-clean-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let selectedWorkspace = fixtureWorkspace()
    let otherWorkspace = fixtureWorkspace(key: "other-build")
    let sharedWorkspace = fixtureWorkspace(key: "shared-build")
    let selectedDirectory = try materialize(selectedWorkspace, root: root)
    let otherDirectory = try materialize(otherWorkspace, root: root)
    let sharedDirectory = try materialize(sharedWorkspace, root: root)
    let runtime = ColliderRuntime()
    let selectedID = ComponentID(rawValue: "selected")
    let otherID = ComponentID(rawValue: "other")
    func component(
        id: ComponentID,
        workspace: PersistentWorkspaceDeclaration,
        sharedWorkspace: PersistentWorkspaceDeclaration
    ) throws -> ComponentDefinition {
        try ComponentDefinition(
            descriptor: ComponentDescriptor(
                id: id,
                canonicalName: id.rawValue,
                directoryName: id.rawValue),
            tasks: [
                TaskDeclaration(
                    id: TaskID(rawValue: "\(id.rawValue).build"),
                    component: id,
                    action: try AnyColliderAction(
                        WorkspaceFixtureAction(workspace: workspace))),
                TaskDeclaration(
                    id: TaskID(rawValue: "\(id.rawValue).shared"),
                    component: id,
                    action: try AnyColliderAction(
                        WorkspaceFixtureAction(workspace: sharedWorkspace))),
            ],
            entrypoints: [])
    }
    let repository = StorageCommands(
        context: repositoryContext(root: root, runtime: runtime),
        catalog: ComponentCatalog(
            components: [
                try component(
                    id: selectedID,
                    workspace: selectedWorkspace,
                    sharedWorkspace: sharedWorkspace),
                try component(
                    id: otherID,
                    workspace: otherWorkspace,
                    sharedWorkspace: sharedWorkspace),
            ],
            publicEntrypoints: []))

    try await repository.clean(component: "selected", dryRun: true)
    #expect(FileManager.default.fileExists(atPath: selectedDirectory.path))

    try await repository.clean(component: "selected", dryRun: false)
    #expect(!FileManager.default.fileExists(atPath: selectedDirectory.path))
    #expect(FileManager.default.fileExists(atPath: otherDirectory.path))
    #expect(FileManager.default.fileExists(atPath: sharedDirectory.path))
}

@Test func repositoryPruneRemovesOnlyUndeclaredWorkspaces() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-workspace-prune-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let declared = fixtureWorkspace(key: "declared")
    let declaredDirectory = try materialize(declared, root: root)
    let orphanedDirectory = try materialize(fixtureWorkspace(key: "orphaned"), root: root)
    let componentID = ComponentID(rawValue: "owner")
    let component = try ComponentDefinition(
        descriptor: ComponentDescriptor(
            id: componentID,
            canonicalName: componentID.rawValue,
            directoryName: componentID.rawValue),
        tasks: [
            TaskDeclaration(
                id: TaskID(rawValue: "owner.build"),
                component: componentID,
                action: try AnyColliderAction(
                    WorkspaceFixtureAction(workspace: declared)))
        ],
        entrypoints: [])
    let repository = StorageCommands(
        context: repositoryContext(root: root, runtime: ColliderRuntime()),
        catalog: ComponentCatalog(components: [component], publicEntrypoints: []))

    try await repository.prune(dryRun: true)
    #expect(FileManager.default.fileExists(atPath: orphanedDirectory.path))

    try await repository.prune(dryRun: false)
    #expect(!FileManager.default.fileExists(atPath: orphanedDirectory.path))
    #expect(FileManager.default.fileExists(atPath: declaredDirectory.path))
}

@Test func repositoryCleanProtectsDeclaredSourceWorkspace() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-protected-workspace-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let workspace = fixtureWorkspace(
        key: "fixture-source",
        retentionPolicy: .protected)
    let directory = try materialize(workspace, root: root)
    let componentID = ComponentID(rawValue: "selected")
    let component = try ComponentDefinition(
        descriptor: ComponentDescriptor(
            id: componentID,
            canonicalName: componentID.rawValue,
            directoryName: componentID.rawValue),
        tasks: [
            TaskDeclaration(
                id: TaskID(rawValue: "selected.source"),
                component: componentID,
                action: try AnyColliderAction(
                    WorkspaceFixtureAction(workspace: workspace)))
        ],
        entrypoints: [])
    let repository = StorageCommands(
        context: repositoryContext(root: root, runtime: ColliderRuntime()),
        catalog: ComponentCatalog(
            components: [component],
            publicEntrypoints: []))

    await #expect(throws: WorkspaceFailure.self) {
        try await repository.clean(component: "selected", dryRun: false)
    }
    #expect(FileManager.default.fileExists(atPath: directory.path))
}

@Test func repositoryCachePrunesAbandonedCandidatesAndInactiveSwiftSDKGenerations() async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-storage-workspace-\(UUID().uuidString)", isDirectory: true)
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-storage-cache-\(UUID().uuidString)", isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: workspace)
        try? FileManager.default.removeItem(at: cache)
    }
    try FileManager.default.createDirectory(
        at: workspace, withIntermediateDirectories: true)
    let generations = cache.appendingPathComponent(
        "swift-target-sdks/generations", isDirectory: true)
    try FileManager.default.createDirectory(
        at: generations, withIntermediateDirectories: true)
    let candidate = generations.appendingPathComponent(
        ".candidate-1234567890abcdef12345678-2026-08-02T01-42-29Z-38631")
    let active = generations.appendingPathComponent("1234567890abcdef12345678")
    let inactive = generations.appendingPathComponent("abcdef1234567890abcdef12")
    let unrelated = generations.appendingPathComponent(".candidate-user-directory")
    for directory in [candidate, active, inactive, unrelated] {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        try Data("payload".utf8).write(
            to: directory.appendingPathComponent("payload"))
    }
    try FileManager.default.createSymbolicLink(
        atPath: cache.appendingPathComponent(
            "swift-target-sdks/current"
        ).path,
        withDestinationPath: "generations/\(active.lastPathComponent)")
    let context = repositoryContext(
        root: workspace,
        runtime: ColliderRuntime(),
        cacheRoot: cache)

    let storage = [
        StorageDeclaration(
            id: "swift-target-sdk-generations",
            owner: ComponentID(rawValue: "fixture"),
            producers: [.runtime("fixture")],
            storageClass: .generation,
            root: FilePath(generations.path),
            safetyRoot: FilePath(generations.deletingLastPathComponent().path),
            retentionPolicy: .keepActiveAndRollback(count: 0),
            activeGenerationLink: FilePath(
                cache.appendingPathComponent("swift-target-sdks/current").path),
            generationNaming: .contentIdentity,
            interruptedCandidateNaming: DirectoryNamePattern(
                rawValue: #"^\.candidate-[0-9a-f]{24}-[0-9TZ-]+-[0-9]+$"#))
    ]
    let catalog = ComponentCatalog(
        components: [
            try ComponentDefinition(
                descriptor: ComponentDescriptor(
                    id: ComponentID(rawValue: "fixture"),
                    canonicalName: "fixture",
                    directoryName: "fixture"),
                tasks: [],
                entrypoints: [],
                storage: storage)
        ],
        publicEntrypoints: [])
    try await StorageCommands(
        context: context,
        catalog: catalog
    ).prune(dryRun: false)

    #expect(!FileManager.default.fileExists(atPath: candidate.path))
    #expect(FileManager.default.fileExists(atPath: active.path))
    #expect(!FileManager.default.fileExists(atPath: inactive.path))
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
}

@Test func repositoryCleanRemovesOnlySelectedExplicitlyCleanableRoots() async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-clean-workspace-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let cleanable = workspace.appendingPathComponent("build", isDirectory: true)
    let protected = workspace.appendingPathComponent("source", isDirectory: true)
    let unrelated = workspace.appendingPathComponent("other-build", isDirectory: true)
    for directory in [cleanable, protected, unrelated] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("payload".utf8).write(to: directory.appendingPathComponent("payload"))
    }
    let owner = ComponentID(rawValue: "fixture")
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.build"),
        component: owner,
        locks: [.shared(FilePath(workspace.appendingPathComponent("fixture.lock").path))])
    let storage = [
        StorageDeclaration(
            id: "fixture-build",
            owner: owner,
            producers: [.task(task.id)],
            storageClass: .incremental,
            root: FilePath(cleanable.path),
            safetyRoot: FilePath(workspace.path),
            retentionPolicy: .singleWorkingSet),
        StorageDeclaration(
            id: "fixture-source",
            owner: owner,
            producers: [.task(task.id)],
            storageClass: .source,
            root: FilePath(protected.path),
            safetyRoot: FilePath(workspace.path),
            retentionPolicy: .protected,
            residency: .resident(reason: "the fixture's authoritative tree")),
    ]
    let fixture = try ComponentDefinition(
        descriptor: ComponentDescriptor(
            id: owner,
            canonicalName: "fixture",
            directoryName: "fixture",
            aliases: ["alias"]),
        tasks: [task],
        entrypoints: [],
        storage: storage)
    let otherOwner = ComponentID(rawValue: "other")
    let otherTask = TaskDeclaration(
        id: TaskID(rawValue: "other.build"),
        component: otherOwner,
        locks: [.shared(FilePath(workspace.appendingPathComponent("other.lock").path))])
    let other = try ComponentDefinition(
        descriptor: ComponentDescriptor(
            id: otherOwner,
            canonicalName: "other",
            directoryName: "other"),
        tasks: [otherTask],
        entrypoints: [],
        storage: [
            StorageDeclaration(
                id: "other-build",
                owner: otherOwner,
                producers: [.task(otherTask.id)],
                storageClass: .incremental,
                root: FilePath(unrelated.path),
                safetyRoot: FilePath(workspace.path),
                retentionPolicy: .singleWorkingSet)
        ])
    let context = WorkspaceContext(
        root: FilePath(workspace.path),
        environment: ["HOME": workspace.path],
        runtime: ColliderRuntime(),
        cacheRoot: FilePath(workspace.appendingPathComponent("cache").path),
        hostBuildRoot: FilePath(workspace.appendingPathComponent("host-build").path),
        artifactRoot: FilePath(workspace.appendingPathComponent("artifacts").path),
        logRoot: FilePath(workspace.appendingPathComponent("logs").path))
    let cache = StorageCommands(
        context: context,
        catalog: ComponentCatalog(
            components: [fixture, other],
            publicEntrypoints: []))

    try await cache.clean(component: "alias", dryRun: true)
    #expect(FileManager.default.fileExists(atPath: cleanable.path))

    try await cache.clean(component: "fixture", dryRun: false)
    #expect(!FileManager.default.fileExists(atPath: cleanable.path))
    #expect(FileManager.default.fileExists(atPath: protected.path))
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
}

@Test func cleanedWorkingSetReconstructsFromDeclaredInput() async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-cold-reconstruction-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

    let input = FilePath(workspace.appendingPathComponent("source/input.txt").path)
    let outputRoot = FilePath(workspace.appendingPathComponent("build").path)
    let output = outputRoot.appending("output.txt")
    try FileManager.default.createDirectory(
        atPath: input.removingLastComponent().string,
        withIntermediateDirectories: true)
    try Data("authoritative input\n".utf8).write(to: URL(fileURLWithPath: input.string))

    let owner = ComponentID(rawValue: "fixture")
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.reconstruct"),
        component: owner,
        inputs: [.file(input)],
        outputs: [OutputDeclaration(path: output, validation: .regularFile)],
        locks: [.shared(FilePath(workspace.appendingPathComponent("fixture.lock").path))],
        action: try AnyColliderAction(
            ReconstructFixtureAction(input: input, output: output)))
    let declaration = StorageDeclaration(
        id: "fixture-working-set",
        owner: owner,
        producers: [.task(task.id)],
        storageClass: .incremental,
        root: outputRoot,
        safetyRoot: FilePath(workspace.path),
        retentionPolicy: .singleWorkingSet)
    let component = try ComponentDefinition(
        descriptor: ComponentDescriptor(
            id: owner,
            canonicalName: "fixture",
            directoryName: "fixture"),
        tasks: [task],
        entrypoints: [],
        storage: [declaration])
    let catalog = ComponentCatalog(components: [component], publicEntrypoints: [])
    try StorageCatalog.validateWritableEffects(catalog.storage, tasks: catalog.tasks)

    let context = repositoryContext(root: workspace, runtime: ColliderRuntime())
    let engine = ColliderEngine(runtime: context.runtime)
    let first = try await engine.execute(
        graph: TaskGraph([task]),
        selected: [task.id],
        stateRoot: context.taskStateRoot)
    #expect(first.executed == [task.id])
    #expect(try String(contentsOfFile: output.string, encoding: .utf8) == "authoritative input\n")

    try await StorageCommands(context: context, catalog: catalog).clean(
        component: "fixture",
        dryRun: false)
    #expect(!FileManager.default.fileExists(atPath: outputRoot.string))

    let second = try await engine.execute(
        graph: TaskGraph([task]),
        selected: [task.id],
        stateRoot: context.taskStateRoot)
    #expect(second.executed == [task.id])
    #expect(try String(contentsOfFile: output.string, encoding: .utf8) == "authoritative input\n")
}

@Test func repositoryPruneRetainsOnlyCurrentSwiftPMTaskIdentityContexts() async throws {
    let workspace = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(
            "collider-swiftpm-retention-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let context = repositoryContext(root: workspace, runtime: ColliderRuntime())
    let swiftPMRoot = context.hostBuildRoot.appending("swiftpm")
    let group = swiftPMRoot.appending("unsanitized")
    let active = group.appending("sha256-" + String(repeating: "a", count: 64))
    let obsolete = group.appending("sha256-" + String(repeating: "b", count: 64))
    let unrelated = group.appending("manually-managed")
    for path in [active, obsolete, unrelated] {
        try FileManager.default.createDirectory(
            atPath: path.string,
            withIntermediateDirectories: true)
        try Data("payload".utf8).write(
            to: URL(fileURLWithPath: path.appending("payload").string))
    }

    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: FilePath(workspace.path),
            configuration: .debug,
            target: .host(identity: "fixture"),
            toolchainIdentity: "fixture"),
        scratchPath: active)
    let owner = ComponentID(rawValue: "fixture")
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.build"),
        component: owner,
        swiftProducts: [
            SwiftProductRequirement(
                package: "fixture",
                product: "fixture",
                packageRoot: FilePath(workspace.path),
                invocation: invocation,
                inputs: [],
                environment: [:])
        ])
    let catalog = ComponentCatalog(
        components: [
            try ComponentDefinition(
                descriptor: ComponentDescriptor(
                    id: owner,
                    canonicalName: "fixture",
                    directoryName: "fixture"),
                tasks: [task],
                entrypoints: [],
                storage: [
                    StorageDeclaration(
                        id: "fixture-swiftpm-contexts",
                        owner: owner,
                        producers: [.runtime("swiftpm")],
                        storageClass: .incremental,
                        root: swiftPMRoot,
                        safetyRoot: context.hostBuildRoot,
                        retentionPolicy: .taskIdentityContexts(
                            .init(intermediateLevels: 1, naming: .artifactDigestDirectory),
                            retaining: 0))
                ])
        ],
        publicEntrypoints: [])

    try await StorageCommands(context: context, catalog: catalog).prune(dryRun: false)

    #expect(FileManager.default.fileExists(atPath: active.string))
    #expect(!FileManager.default.fileExists(atPath: obsolete.string))
    #expect(FileManager.default.fileExists(atPath: unrelated.string))
}

@Test func repositoryPruneRejectsContextsNestedDeeperThanDeclared() async throws {
    let workspace = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(
            "collider-swiftpm-nesting-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let context = repositoryContext(root: workspace, runtime: ColliderRuntime())
    let swiftPMRoot = context.hostBuildRoot.appending("swiftpm")
    // Contexts written as `<target>/<sanitizer>/sha256-…` sit two levels below
    // the root while the declaration below names one.
    let stranded = swiftPMRoot.appending("linux-arm64").appending("unsanitized")
        .appending("sha256-" + String(repeating: "c", count: 64))
    try FileManager.default.createDirectory(
        atPath: stranded.string,
        withIntermediateDirectories: true)
    try Data("payload".utf8).write(
        to: URL(fileURLWithPath: stranded.appending("payload").string))

    let owner = ComponentID(rawValue: "fixture")
    let catalog = ComponentCatalog(
        components: [
            try ComponentDefinition(
                descriptor: ComponentDescriptor(
                    id: owner,
                    canonicalName: "fixture",
                    directoryName: "fixture"),
                tasks: [],
                entrypoints: [],
                storage: [
                    StorageDeclaration(
                        id: "fixture-swiftpm-contexts",
                        owner: owner,
                        producers: [.runtime("swiftpm")],
                        storageClass: .incremental,
                        root: swiftPMRoot,
                        safetyRoot: context.hostBuildRoot,
                        retentionPolicy: .taskIdentityContexts(
                            .init(intermediateLevels: 1, naming: .artifactDigestDirectory),
                            retaining: 0))
                ])
        ],
        publicEntrypoints: [])

    await #expect(throws: StorageCatalogFailure.self) {
        try await StorageCommands(context: context, catalog: catalog).prune(dryRun: true)
    }
    #expect(FileManager.default.fileExists(atPath: stranded.string))
}

/// Builds a context root holding one reachable context and several stale ones
/// with decreasing modification dates, so "newest first" is deterministic.
private func identityContextFixture(
    workspace: URL,
    retaining: UInt32,
    staleCount: Int
) throws -> (
    context: WorkspaceContext, catalog: ComponentCatalog, active: FilePath,
    stale: [FilePath]
) {
    let context = repositoryContext(root: workspace, runtime: ColliderRuntime())
    let group = context.hostBuildRoot.appending("swiftpm").appending("unsanitized")
    let active = group.appending("sha256-" + String(repeating: "a", count: 64))
    var stale: [FilePath] = []
    for index in 0..<staleCount {
        let suffix = String(index, radix: 16)
        stale.append(
            group.appending(
                "sha256-" + String(repeating: "b", count: 64 - suffix.count) + suffix))
    }
    for (offset, path) in ([active] + stale).enumerated() {
        try FileManager.default.createDirectory(
            atPath: path.string, withIntermediateDirectories: true)
        try Data("payload".utf8).write(
            to: URL(fileURLWithPath: path.appending("payload").string))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 2_000_000 - Double(offset * 60))],
            ofItemAtPath: path.string)
    }
    let owner = ComponentID(rawValue: "fixture")
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.build"),
        component: owner,
        swiftProducts: [
            SwiftProductRequirement(
                package: "fixture",
                product: "fixture",
                packageRoot: FilePath(workspace.path),
                invocation: SwiftPMInvocation(
                    context: SwiftBuildContext(
                        packageRoot: FilePath(workspace.path),
                        configuration: .debug,
                        target: .host(identity: "fixture"),
                        toolchainIdentity: "fixture"),
                    scratchPath: active),
                inputs: [],
                environment: [:])
        ])
    let catalog = ComponentCatalog(
        components: [
            try ComponentDefinition(
                descriptor: ComponentDescriptor(
                    id: owner, canonicalName: "fixture", directoryName: "fixture"),
                tasks: [task],
                entrypoints: [],
                storage: [
                    StorageDeclaration(
                        id: "fixture-swiftpm-contexts",
                        owner: owner,
                        producers: [.runtime("swiftpm")],
                        storageClass: .incremental,
                        root: context.hostBuildRoot.appending("swiftpm"),
                        safetyRoot: context.hostBuildRoot,
                        retentionPolicy: .taskIdentityContexts(
                            .init(intermediateLevels: 1, naming: .artifactDigestDirectory),
                            retaining: retaining))
                ])
        ],
        publicEntrypoints: [])
    return (context, catalog, active, stale)
}

@Test func boundingKeepsTheRetainedCountOfUnreachableContexts() async throws {
    let workspace = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("collider-context-bound-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let fixture = try identityContextFixture(
        workspace: workspace, retaining: 2, staleCount: 5)

    try await StorageCommands(context: fixture.context, catalog: fixture.catalog)
        .collectAfterSuccessfulRun()

    // The reachable context survives regardless of age.
    #expect(FileManager.default.fileExists(atPath: fixture.active.string))
    // Two newest stale contexts survive; the older three do not.
    let surviving = fixture.stale.filter {
        FileManager.default.fileExists(atPath: $0.string)
    }
    #expect(surviving == Array(fixture.stale.prefix(2)))
}

@Test func boundingNeverEvictsAContextATaskStillReaches() async throws {
    let workspace = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("collider-context-reach-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    // A count of zero would evict everything the bound applies to; the
    // reachable context is not something it applies to.
    let fixture = try identityContextFixture(
        workspace: workspace, retaining: 0, staleCount: 2)

    try await StorageCommands(context: fixture.context, catalog: fixture.catalog)
        .collectAfterSuccessfulRun()

    #expect(FileManager.default.fileExists(atPath: fixture.active.string))
    for stale in fixture.stale {
        #expect(!FileManager.default.fileExists(atPath: stale.string))
    }
}

@Test func repositoryStatusToleratesConcurrentGenerationPruning() async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-concurrent-status-workspace-\(UUID().uuidString)", isDirectory: true)
    let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-concurrent-status-cache-\(UUID().uuidString)", isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: workspace)
        try? FileManager.default.removeItem(at: cacheRoot)
    }
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let artifactRoot = cacheRoot.appendingPathComponent("artifacts", isDirectory: true)
    let generations = artifactRoot.appendingPathComponent("generations", isDirectory: true)
    try FileManager.default.createDirectory(at: generations, withIntermediateDirectories: true)
    let active = generations.appendingPathComponent(
        "sha256-" + String(repeating: "a", count: 64))
    try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
    try Data("active".utf8).write(to: active.appendingPathComponent("payload"))
    for index in 0..<64 {
        let suffix = String(index + 1, radix: 16)
        let name =
            "sha256-" + String(repeating: "0", count: 64 - suffix.count) + suffix
        let generation = generations.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: generation, withIntermediateDirectories: true)
        try Data(repeating: UInt8(index), count: 4_096).write(
            to: generation.appendingPathComponent("payload"))
    }
    let current = artifactRoot.appendingPathComponent("current")
    try FileManager.default.createSymbolicLink(
        atPath: current.path,
        withDestinationPath: "generations/\(active.lastPathComponent)")
    let owner = ComponentID(rawValue: "fixture")
    let declaration = StorageDeclaration(
        id: "fixture-generations",
        owner: owner,
        producers: [.runtime("fixture")],
        storageClass: .generation,
        root: FilePath(generations.path),
        safetyRoot: FilePath(artifactRoot.path),
        retentionPolicy: .keepActiveAndRollback(count: 0),
        activeGenerationLink: FilePath(current.path),
        generationNaming: .artifactDigestDirectory,
        interruptedCandidateNaming: nil)
    let catalog = ComponentCatalog(
        components: [
            try ComponentDefinition(
                descriptor: ComponentDescriptor(
                    id: owner,
                    canonicalName: "fixture",
                    directoryName: "fixture"),
                tasks: [],
                entrypoints: [],
                storage: [declaration])
        ],
        publicEntrypoints: [])
    let context = repositoryContext(
        root: workspace,
        runtime: ColliderRuntime(),
        cacheRoot: cacheRoot)
    let repository = StorageCommands(context: context, catalog: catalog)

    async let status: Void = repository.status(measureAllocations: true)
    async let prune: Void = repository.prune(dryRun: false)
    _ = try await (status, prune)

    #expect(FileManager.default.fileExists(atPath: active.path))
    let remaining = try FileManager.default.contentsOfDirectory(atPath: generations.path)
    #expect(remaining == [active.lastPathComponent])
}

/// Source is the one class whose cost is worth a decision, and without one a
/// large tree accumulates copies nobody chose.
///
/// The rule this replaces was that source storage must be protected, which made
/// "this is source" and "this can never be collected" the same statement. They
/// are not: a tree materialized from a pinned input is source and is
/// reconstructible.
@Test func materializedSourceMustSayWhetherItStays() throws {
    func declaration(
        retention: StorageRetentionPolicy,
        residency: StorageResidency?,
        producers: Set<StorageProducer> = [.task(TaskID(rawValue: "example.rebuild"))]
    ) -> StorageDeclaration {
        StorageDeclaration(
            id: "example-source",
            owner: ComponentID(rawValue: "example"),
            producers: producers,
            storageClass: .source,
            root: FilePath("/store/example/source"),
            safetyRoot: FilePath("/store/example"),
            retentionPolicy: retention,
            residency: residency)
    }
    func catalog(_ declarations: [StorageDeclaration]) throws {
        try StorageCatalog.validate(declarations, forbiddenRemovalRoots: [])
    }

    // Undeclared residency is the state this rule exists to reject.
    #expect(throws: (any Error).self) {
        try catalog([declaration(retention: .protected, residency: nil)])
    }
    // A tree that stays is authoritative for as long as it stays.
    #expect(throws: Never.self) {
        try catalog([
            declaration(retention: .protected, residency: .resident(reason: "the checkout"))
        ])
    }
    #expect(throws: (any Error).self) {
        try catalog([
            declaration(
                retention: .singleWorkingSet,
                residency: .resident(reason: "the checkout"))
        ])
    }
    // A tree that does not stay must be collectable, or the promise to rebuild
    // it is never called on.
    #expect(throws: (any Error).self) {
        try catalog([
            declaration(
                retention: .protected,
                residency: .onDemand(reconstructedBy: TaskID(rawValue: "example.rebuild")))
        ])
    }
    // And it must name a task that actually produces it, so "reconstructible"
    // is checkable rather than asserted.
    #expect(throws: (any Error).self) {
        try catalog([
            declaration(
                retention: .singleWorkingSet,
                residency: .onDemand(reconstructedBy: TaskID(rawValue: "nobody.rebuilds")),
                producers: [.task(TaskID(rawValue: "example.rebuild"))])
        ])
    }
    #expect(throws: Never.self) {
        try catalog([
            declaration(
                retention: .singleWorkingSet,
                residency: .onDemand(reconstructedBy: TaskID(rawValue: "example.rebuild")))
        ])
    }
}

/// An on-demand root promises that deleting it costs a rebuild rather than a
/// result. Only a declared output covering that root makes the promise
/// checkable.
///
/// A store written as scratch is invisible to cleanliness: deleting it leaves
/// its producing task clean, and whatever mounts it read-only runs against an
/// empty directory. Declaring the residency without this rule would be a
/// sentence nothing enforced.
@Test func onDemandStorageMustBeObservableAsMissing() throws {
    let owner = ComponentID(rawValue: "example")
    let reconstructor = TaskID(rawValue: "example.materialize")
    let root = FilePath("/store/example/source")
    let declaration = StorageDeclaration(
        id: "example-source",
        owner: owner,
        producers: [.task(reconstructor)],
        storageClass: .source,
        root: root,
        safetyRoot: FilePath("/store/example"),
        retentionPolicy: .singleWorkingSet,
        residency: .onDemand(reconstructedBy: reconstructor))
    // Built through the builder, which is how a task states an output slot at
    // all: the slot type's initializer is deliberately not reachable from
    // outside it.
    func task(outputPaths: [FilePath] = []) throws -> TaskDeclaration {
        var builder = TaskBuilder(id: reconstructor, component: owner)
        for (index, path) in outputPaths.enumerated() {
            let _: ArtifactReference = try builder.output(
                OutputSlotID(rawValue: "slot-\(index)"),
                path: path,
                validation: .nonEmptyDirectory)
        }
        return builder.build(locks: [.checkout("example")])
    }
    func validate(_ task: TaskDeclaration) throws {
        try StorageCatalog.validateProducers([declaration], tasks: [task])
    }

    // Scratch: nothing declared at all.
    #expect(throws: (any Error).self) { try validate(try task()) }

    // An output beside the root does not vouch for it: two small files under a
    // source-input root would leave the object store next to them unwatched.
    #expect(throws: (any Error).self) {
        try validate(try task(outputPaths: [root.appending("locks/manifest.xml")]))
    }

    // The root itself, stated as a slot, which is how a task states most of
    // its outputs -- checking only the other spelling made this rule vacuous
    // for every task that uses this one.
    #expect(throws: Never.self) {
        try validate(try task(outputPaths: [root]))
    }

    // Or an output containing the root, which observes it just as well.
    #expect(throws: Never.self) {
        try validate(
            TaskDeclaration(
                id: reconstructor,
                component: owner,
                outputs: [
                    OutputDeclaration(
                        path: FilePath("/store/example"),
                        validation: .nonEmptyDirectory)
                ],
                locks: [.checkout("example")]))
    }
}
