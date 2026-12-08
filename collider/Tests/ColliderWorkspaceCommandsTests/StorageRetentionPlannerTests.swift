import ColliderCore
import ColliderPersistence
import Foundation
import SystemPackage
import Testing

@testable import ColliderWorkspaceCommands

private let owner = ComponentID(rawValue: "fixture")

private func declaration(
    _ storageClass: StorageClass,
    _ policy: StorageRetentionPolicy,
    activeLink: FilePath? = nil,
    generationNaming: DirectoryNamePattern? = nil
) -> StorageDeclaration {
    StorageDeclaration(
        id: "fixture-\(storageClass.rawValue)",
        owner: owner,
        producers: [.runtime("fixture")],
        storageClass: storageClass,
        root: "/store/root",
        safetyRoot: "/store",
        retentionPolicy: policy,
        activeGenerationLink: activeLink,
        generationNaming: generationNaming)
}

/// An entry modified `age` seconds before a fixed instant, so order is exact.
private func entry(_ name: String, age: TimeInterval) -> StorageEntry {
    StorageEntry(
        path: FilePath("/store/root").appending(name),
        modified: Date(timeIntervalSince1970: 1_000_000 - age),
        fileID: nil)
}

private func inventory(
    _ storage: [DeclaredStorageInventory] = [],
    workspaces: [String] = [],
    declaredWorkspaces: [String] = [],
    reachable: Set<FilePath> = [],
    expiredRuns: [String] = []
) -> StorageInventory {
    StorageInventory(
        declared: storage,
        workspaceRoot: "/store/workspaces",
        workspaces: workspaces.map {
            StorageEntry(
                path: FilePath("/store/workspaces").appending($0), modified: nil, fileID: nil)
        },
        declaredWorkspaces: Dictionary(
            uniqueKeysWithValues: declaredWorkspaces.map {
                (
                    $0,
                    PersistentWorkspaceDeclaration(
                        identity: PersistentWorkspaceIdentity(
                            key: $0, artifactTarget: nil, role: "build"),
                        capacityBytes: 1)
                )
            }),
        reachableContexts: reachable,
        runRoot: "/logs/runs",
        expiredRuns: expiredRuns.map {
            RecordedRun(id: RunID(rawValue: $0), directory: FilePath("/logs/runs").appending($0))
        })
}

private func storage(
    _ declaration: StorageDeclaration,
    entries: [StorageEntry] = [],
    interrupted: [StorageEntry] = [],
    active: String? = nil,
    misplaced: MisplacedStorageContext? = nil
) -> DeclaredStorageInventory {
    DeclaredStorageInventory(
        declaration: declaration, resolvedRoot: "/store/root", exists: true,
        entries: entries, interruptedCandidates: interrupted,
        activeGenerationName: active, misplacedContext: misplaced)
}

private func reclaimed(
    _ decisions: [StorageDecision]
) -> [String] {
    decisions.filter(\.reclaimable).map { $0.object.entry.name }.sorted()
}

private struct PolicyCase: CustomTestStringConvertible, Sendable {
    let name: String
    let storage: DeclaredStorageInventory
    let scope: StorageCollectionScope
    let reachable: Set<FilePath>
    let expected: [String]
    var testDescription: String { name }
}

private let contexts = (0..<4).map { entry("sha256-\($0)", age: TimeInterval($0)) }
private let identityContexts = declaration(
    .incremental,
    .taskIdentityContexts(
        .init(intermediateLevels: 0, naming: .artifactDigestDirectory), retaining: 1))

private let policyCases: [PolicyCase] =
    [
        PolicyCase(
            name: "after a run, identity contexts keep the newest retained unreachable one",
            storage: storage(identityContexts, entries: contexts), scope: .afterSuccessfulRun,
            reachable: [], expected: ["sha256-1", "sha256-2", "sha256-3"]),
        PolicyCase(
            name: "an explicit prune collects every unreachable identity context",
            storage: storage(identityContexts, entries: contexts), scope: .explicitPrune,
            reachable: [contexts[3].path], expected: ["sha256-0", "sha256-1", "sha256-2"]),
        PolicyCase(
            name: "reachability outranks age and count",
            storage: storage(identityContexts, entries: contexts), scope: .afterSuccessfulRun,
            reachable: [contexts[3].path], expected: ["sha256-1", "sha256-2"]),
        PolicyCase(
            name: "bounded history keeps the newest entries",
            storage: storage(
                declaration(.diagnostic, .boundedHistory(maximumEntries: 2)),
                entries: (0..<4).map { entry("h\($0)", age: TimeInterval($0)) }),
            scope: .afterSuccessfulRun, reachable: [], expected: ["h2", "h3"]),
        PolicyCase(
            name: "run records are the run registry's to decide",
            storage: storage(
                declaration(.runRecord, .boundedHistory(maximumEntries: 1)),
                entries: (0..<3).map { entry("r\($0)", age: TimeInterval($0)) }),
            scope: .explicitPrune, reachable: [], expected: []),
        PolicyCase(
            name: "generations keep the active one and the newest rollbacks, never candidates",
            storage: storage(
                declaration(
                    .generation, .keepActiveAndRollback(count: 1),
                    activeLink: "/store/current", generationNaming: .artifactDigestDirectory),
                entries: (0..<4).map { entry("g\($0)", age: TimeInterval($0)) },
                interrupted: [entry(".g4.candidate", age: 9)],
                active: "g3"),
            scope: .afterSuccessfulRun, reachable: [], expected: [".g4.candidate", "g1", "g2"]),
    ]
    + [
        StorageRetentionPolicy.protected, .explicitClean, .singleWorkingSet,
        .toolManagedLimit(maximumBytes: 1),
    ].flatMap { policy in
        [StorageClass.source, .identity, .incremental, .cache, .published, .diagnostic, .download]
            .map { storageClass in
                PolicyCase(
                    name: "\(policy.name) \(storageClass.rawValue) storage reclaims nothing",
                    storage: storage(declaration(storageClass, policy), entries: contexts),
                    scope: .explicitPrune, reachable: [], expected: [])
            }
    }

@Test(arguments: policyCases)
private func plannerAppliesEachPolicy(_ testCase: PolicyCase) throws {
    let decisions = try StorageRetentionPlanner.plan(
        inventory([testCase.storage], reachable: testCase.reachable), scope: testCase.scope)
    #expect(reclaimed(decisions) == testCase.expected)
    #expect(decisions.allSatisfy { !$0.reason.isEmpty })
}

@Test func plannerRefusesContextsItCannotSee() {
    #expect(throws: StorageCatalogFailure.self) {
        try StorageRetentionPlanner.plan(
            inventory([
                storage(
                    identityContexts,
                    misplaced: MisplacedStorageContext(path: "/store/root/a/sha256-x", depth: 1))
            ]),
            scope: .afterSuccessfulRun)
    }
}

@Test func plannerRefusesGenerationsWithoutAnActiveLink() {
    #expect(throws: StorageCatalogFailure.self) {
        try StorageRetentionPlanner.plan(
            inventory([
                storage(declaration(.generation, .keepActiveAndRollback(count: 1)))
            ]),
            scope: .explicitPrune)
    }
}

@Test func onlyAnExplicitPruneCollectsUndeclaredWorkspaces() throws {
    let store = inventory(workspaces: ["kept", "orphan"], declaredWorkspaces: ["kept"])
    #expect(reclaimed(try StorageRetentionPlanner.plan(store, scope: .explicitPrune)) == ["orphan"])
    #expect(reclaimed(try StorageRetentionPlanner.plan(store, scope: .afterSuccessfulRun)).isEmpty)
}

@Test func expiredRunsAreReclaimedInEveryScope() throws {
    let store = inventory(expiredRuns: ["old"])
    for scope in [StorageCollectionScope.afterSuccessfulRun, .explicitPrune] {
        #expect(reclaimed(try StorageRetentionPlanner.plan(store, scope: scope)) == ["old"])
    }
}

// MARK: - Collector

private func scratchStore() throws -> FilePath {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("collider-collector-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return FilePath(root.path)
}

private func makeDirectory(_ path: FilePath) throws {
    try FileManager.default.createDirectory(atPath: path.string, withIntermediateDirectories: true)
}

private func object(_ path: FilePath, root: FilePath) throws -> StorageObject {
    StorageObject(
        kind: .identityContext, owner: "fixture",
        entry: try #require(StorageEntry.observe(path)), containmentRoot: root)
}

@Test func collectorRemovesAValidatedTarget() throws {
    let store = try scratchStore()
    defer { try? FileManager.default.removeItem(atPath: store.string) }
    let target = store.appending("root/sha256-a")
    try makeDirectory(target)
    try StorageCollector().remove(try object(target, root: store.appending("root")))
    #expect(!FileManager.default.fileExists(atPath: target.string))
}

@Test func collectorRejectsTraversal() throws {
    let store = try scratchStore()
    defer { try? FileManager.default.removeItem(atPath: store.string) }
    let outside = store.appending("outside")
    try makeDirectory(outside)
    try makeDirectory(store.appending("root"))
    let traversal = StorageObject(
        kind: .identityContext, owner: "fixture",
        entry: StorageEntry(path: store.appending("root/../outside"), modified: nil, fileID: nil),
        containmentRoot: store.appending("root"))
    #expect(throws: StorageCollectionRefusal.self) { try StorageCollector().remove(traversal) }
    #expect(FileManager.default.fileExists(atPath: outside.string))
}

@Test func collectorRejectsTargetsOutsideTheirRoot() throws {
    let store = try scratchStore()
    defer { try? FileManager.default.removeItem(atPath: store.string) }
    let undeclared = store.appending("undeclared/sha256-a")
    try makeDirectory(undeclared)
    try makeDirectory(store.appending("root"))
    #expect(throws: StorageCollectionRefusal.self) {
        try StorageCollector().remove(try object(undeclared, root: store.appending("root")))
    }
    // The root itself is never a target.
    #expect(throws: StorageCollectionRefusal.self) {
        try StorageCollector().remove(
            try object(store.appending("root"), root: store.appending("root")))
    }
    #expect(FileManager.default.fileExists(atPath: undeclared.string))
}

@Test func collectorRejectsSymbolicLinksAndWhatTheyReach() throws {
    let store = try scratchStore()
    defer { try? FileManager.default.removeItem(atPath: store.string) }
    let precious = store.appending("precious/sha256-a")
    try makeDirectory(precious)
    try makeDirectory(store.appending("root"))
    // A link standing where a context was planned.
    let link = store.appending("root/sha256-link")
    try FileManager.default.createSymbolicLink(
        atPath: link.string, withDestinationPath: precious.string)
    #expect(throws: StorageCollectionRefusal.self) {
        try StorageCollector().remove(try object(link, root: store.appending("root")))
    }
    // A linked intermediate directory that leads outside the root.
    let hop = store.appending("root/hop")
    try FileManager.default.createSymbolicLink(
        atPath: hop.string, withDestinationPath: store.appending("precious").string)
    #expect(throws: StorageCollectionRefusal.self) {
        try StorageCollector().remove(
            try object(hop.appending("sha256-a"), root: store.appending("root")))
    }
    #expect(FileManager.default.fileExists(atPath: precious.string))
}

@Test func collectorRejectsTargetsReplacedAfterPlanning() throws {
    let store = try scratchStore()
    defer { try? FileManager.default.removeItem(atPath: store.string) }
    let target = store.appending("root/sha256-a")
    try makeDirectory(target)
    let planned = try object(target, root: store.appending("root"))
    try FileManager.default.removeItem(atPath: target.string)
    try makeDirectory(target)
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: target.string)
    #expect(throws: StorageCollectionRefusal.self) { try StorageCollector().remove(planned) }
    #expect(FileManager.default.fileExists(atPath: target.string))
}

@Test func collectorCollectsTheRestWhenOneTargetRefuses() throws {
    let store = try scratchStore()
    defer { try? FileManager.default.removeItem(atPath: store.string) }
    let root = store.appending("root")
    let good = root.appending("sha256-good")
    try makeDirectory(good)
    let refused = StorageObject(
        kind: .identityContext, owner: "fixture",
        entry: StorageEntry(path: store.appending("elsewhere"), modified: nil, fileID: nil),
        containmentRoot: root)
    let result = StorageCollector().collect([
        StorageDecision(object: refused, reclaimable: true, reason: "test"),
        StorageDecision(object: try object(good, root: root), reclaimable: true, reason: "test"),
    ])
    #expect(result.removed.map(\.entry.path) == [good])
    #expect(result.failures.count == 1)
}
