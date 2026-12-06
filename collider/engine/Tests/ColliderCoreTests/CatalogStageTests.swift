import ColliderCore
import ColliderEngine
import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderPersistence
@testable import ColliderRuntime

private struct DiscoveringIdentity: ColliderActionIdentity {
    let name: String

    func encode(into encoder: inout IdentityEncoder) {
        encoder.append(name)
    }
}

/// Reads whichever of its candidate files exist and reports them as
/// discovered, the way a package manager reports the manifests a resolution
/// led it to. The candidates are not part of its identity.
private struct DiscoveringAction: ColliderAction {
    static let kind: ActionKind = "fixture.discover"

    let name: String
    let candidates: [FilePath]
    let executions: Executions

    var identity: DiscoveringIdentity { DiscoveringIdentity(name: name) }

    var requirements: ActionRequirements {
        ActionRequirements(executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        executions.increment()
        // Long enough that a concurrent request for the same identity arrives
        // while this one still holds the store's lock.
        try await Task.sleep(for: .milliseconds(50))
        context.observations.record(
            discoveredInputs: candidates.filter {
                FileManager.default.fileExists(atPath: $0.string)
            })
    }
}

private final class Executions: Sendable {
    private let count = Mutex(0)

    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

private struct CatalogStageFixture {
    let root: FilePath
    let manifest: FilePath
    let lockfile: FilePath
    let executions = Executions()

    init() throws {
        root = FilePath(
            FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString).path)
        try FileManager.default.createDirectory(
            atPath: root.string, withIntermediateDirectories: true)
        manifest = root.appending("Package.swift")
        lockfile = root.appending("Package.resolved")
        try write("manifest", to: manifest)
        try write("pins", to: lockfile)
    }

    var stateRoot: FilePath { root.appending("state/tasks") }
    var task: TaskID { TaskID(rawValue: "catalog.fixture-graph") }

    func action() -> DiscoveringAction {
        DiscoveringAction(
            name: "graph", candidates: [manifest, lockfile], executions: executions)
    }

    func write(_ contents: String, to path: FilePath) throws {
        try Data(contents.utf8).write(to: URL(fileURLWithPath: path.string))
    }

    func materialize(
        _ runtime: ColliderRuntime,
        run: RunHandle? = nil,
        registry: RunRegistry? = nil
    ) async throws -> CatalogStageOutcome {
        try await runtime.materializeCatalogStage(
            action(), task: task, stateRoot: stateRoot, run: run, registry: registry)
    }

    func remove() { try? FileManager.default.removeItem(atPath: root.string) }
}

@Test func catalogStageReusesWhileEveryDiscoveredInputIsUnchanged() async throws {
    let fixture = try CatalogStageFixture()
    defer { fixture.remove() }
    let runtime = ColliderRuntime()

    #expect(try await fixture.materialize(runtime) == .executed)
    #expect(try await fixture.materialize(runtime) == .reused)
    #expect(fixture.executions.value == 1)
}

@Test func catalogStageReexecutesWhenADiscoveredInputChanges() async throws {
    let fixture = try CatalogStageFixture()
    defer { fixture.remove() }
    let runtime = ColliderRuntime()

    #expect(try await fixture.materialize(runtime) == .executed)
    try fixture.write("pins moved", to: fixture.lockfile)
    #expect(try await fixture.materialize(runtime) == .executed)
    #expect(try await fixture.materialize(runtime) == .reused)
    #expect(fixture.executions.value == 2)
}

@Test func catalogStageReexecutesWhenADiscoveredInputDisappears() async throws {
    let fixture = try CatalogStageFixture()
    defer { fixture.remove() }
    let runtime = ColliderRuntime()

    #expect(try await fixture.materialize(runtime) == .executed)
    try FileManager.default.removeItem(atPath: fixture.lockfile.string)
    #expect(try await fixture.materialize(runtime) == .executed)
    // The second execution no longer read the removed file, so its absence is
    // now the recorded state rather than a change.
    #expect(try await fixture.materialize(runtime) == .reused)
    #expect(fixture.executions.value == 2)
}

@Test func catalogStageRecordsExecutionAndReuseAsTaskEvents() async throws {
    let fixture = try CatalogStageFixture()
    defer { fixture.remove() }
    let runtime = ColliderRuntime()
    let registry = RunRegistry(root: fixture.root.appending("runs"))

    let first = try await registry.begin(command: ["collider", "verify", "fixture"])
    _ = try await fixture.materialize(runtime, run: first, registry: registry)
    try await registry.finish(first, status: .succeeded)
    let executed = try await registry.reducedEvents(in: registry.recordedRun(first.id))
    #expect(executed.tasks[fixture.task] == .succeeded)

    let second = try await registry.begin(command: ["collider", "verify", "fixture"])
    _ = try await fixture.materialize(runtime, run: second, registry: registry)
    try await registry.finish(second, status: .succeeded)
    let reused = try await registry.reducedEvents(in: registry.recordedRun(second.id))
    guard case .skipped = try #require(reused.tasks[fixture.task]) else {
        Issue.record("reuse was not recorded as a skipped task")
        return
    }
}

@Test func concurrentCatalogStageRequestsExecuteOnce() async throws {
    let fixture = try CatalogStageFixture()
    defer { fixture.remove() }
    let runtime = ColliderRuntime()

    async let first = fixture.materialize(runtime)
    async let second = fixture.materialize(runtime)
    let outcomes = try await [first, second]

    #expect(outcomes.sorted { "\($0)" < "\($1)" } == [.executed, .reused])
    #expect(fixture.executions.value == 1)
}

@Test func graphTaskWithDiscoveredInputsRunsAgainWhenOneChanges() async throws {
    let fixture = try CatalogStageFixture()
    defer { fixture.remove() }
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.discovering"),
        component: ComponentID(rawValue: "fixture"),
        action: try AnyColliderAction(fixture.action()))
    let engine = ColliderEngine(runtime: ColliderRuntime())
    func execute() async throws {
        _ = try await engine.execute(
            graph: TaskGraph([task]), selected: [task.id], stateRoot: fixture.stateRoot)
    }

    try await execute()
    try await execute()
    #expect(fixture.executions.value == 1)
    try fixture.write("manifest edited", to: fixture.manifest)
    try await execute()
    #expect(fixture.executions.value == 2)
}
