import ColliderCore
import ColliderPersistence
import ColliderPlanning
import Foundation
import Synchronization
import SystemPackage
import Testing

@Test func aRerunOnConsumedContentSaysWhichContent() async throws {
    var producer = TaskBuilder(
        id: TaskID(rawValue: "fixture.producer"),
        component: ComponentID(rawValue: "fixture"))
    let artifact = try producer.output(
        "value", path: FilePath("/produced"), validation: .regularFile)
    var consumer = TaskBuilder(
        id: TaskID(rawValue: "fixture.consumer"),
        component: ComponentID(rawValue: "fixture"))
    consumer.consume(artifact)
    let producerTask = producer.build()
    let consumerTask = consumer.build()
    let recipe = ArtifactDigest(bytes: Array(repeating: 3, count: 32))

    func plan(
        artifactContent: [UInt8],
        producerRecord: ArtifactDigest?
    ) async throws -> ExecutionPlan {
        let services = TaskPlanningServices(
            executorContext: BuildExecutorContext(role: .macOSARM64),
            digestBytes: { ArtifactDigest.sha256($0) },
            digestFile: { _ in recipe },
            digestTree: { _ in recipe },
            digestSourceCheckout: { _ in recipe },
            semanticToolIdentity: { _, _ in
                ToolIdentitySnapshot(path: FilePath("/tool"), digest: recipe)
            },
            taskState: { id in
                guard let producerRecord, id == producerTask.id else { return .missing }
                return .record(
                    TaskStateRecord(
                        task: id,
                        identity: producerRecord,
                        outputs: [],
                        completedAt: "2026-01-01T00:00:00Z"))
            },
            validateOutputs: { _ in },
            digestArtifact: { _ in ArtifactDigest.sha256(artifactContent) })
        return try await ColliderPlanner().plan(
            graph: TaskGraph([producerTask, consumerTask]),
            selected: [consumerTask.id],
            rebuildSelected: false,
            lowerings: [],
            services: services)
    }

    // A clean producer is what lets the consumer resolve rather than defer,
    // which is the only state in which consumed content reaches an identity.
    let cold = try await plan(artifactContent: [1], producerRecord: nil)
    let producerIdentity = try #require(
        cold.declaredEntries.first { $0.task == producerTask.id }
    ).identity
    let first = try await plan(artifactContent: [1], producerRecord: producerIdentity)
    let second = try await plan(artifactContent: [2], producerRecord: producerIdentity)

    let a = try #require(first.identityComponents[consumerTask.id])
    let b = try #require(second.identityComponents[consumerTask.id])
    #expect(a != b)

    // The recorded components must describe the identity that decided the
    // rerun. Keeping the recipe encoding instead leaves them equal while the
    // digests differ, and a divergence that cannot say why is the reason the
    // components are kept at all.
    let difference = IdentityTrace.difference(
        recorded: try #require(IdentityTrace.decode(a)),
        planned: try #require(IdentityTrace.decode(b)))
    #expect(!difference.isEmpty)
}

@Test func assertingMoreAboutAResultDoesNotMakeItADifferentResult() async throws {
    func identity(alsoExpecting extra: [PathPostcondition]) async throws -> ArtifactDigest {
        var builder = TaskBuilder(
            id: TaskID(rawValue: "fixture.build"),
            component: ComponentID(rawValue: "fixture"))
        let _: ArtifactReference = try builder.output(
            "products",
            path: FilePath("/products"),
            validation: .nonEmptyDirectory)
        let task = builder.build(
            inputs: [.file(FilePath("/source"))],
            postconditions: [
                PathPostcondition(path: FilePath("/products"), validation: .nonEmptyDirectory)
            ] + extra)
        let digest = ArtifactDigest(bytes: Array(repeating: 9, count: 32))
        let services = TaskPlanningServices(
            executorContext: BuildExecutorContext(role: .macOSARM64),
            digestBytes: { ArtifactDigest.sha256($0) },
            digestFile: { _ in digest },
            digestTree: { _ in digest },
            digestSourceCheckout: { _ in digest },
            semanticToolIdentity: { _, _ in
                ToolIdentitySnapshot(path: FilePath("/tool"), digest: digest)
            },
            taskState: { _ in .missing },
            validateOutputs: { _ in })
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([task]),
            selected: [task.id],
            rebuildSelected: false,
            lowerings: [],
            services: services)
        return try #require(plan.declaredEntries.first).identity
    }

    // A lowering merges its consumers' expectations into the task it produces,
    // so keying on them made one compilation carry as many identities as there
    // were selections that reached it. Every input, argument and operation
    // agreed; only what someone intended to check about the result differed.
    let plain = try await identity(alsoExpecting: [])
    let stricter = try await identity(alsoExpecting: [
        PathPostcondition(
            path: FilePath("/products/tool"),
            validation: .executableFile)
    ])
    #expect(plain == stricter)
}

@Test func coldConsumersDeferWithoutReadingUnproducedArtifacts() async throws {
    var producer = TaskBuilder(
        id: TaskID(rawValue: "fixture.producer"),
        component: ComponentID(rawValue: "fixture"))
    let artifact = try producer.output(
        "value", path: FilePath("/not-produced"), validation: .regularFile)
    var consumer = TaskBuilder(
        id: TaskID(rawValue: "fixture.consumer"),
        component: ComponentID(rawValue: "fixture"))
    consumer.consume(artifact)
    let digest = ArtifactDigest.sha256([UInt8]())
    let services = TaskPlanningServices(
        executorContext: BuildExecutorContext(role: .macOSARM64),
        digestBytes: { ArtifactDigest.sha256($0) },
        digestFile: { _ in
            Issue.record("unproduced artifact was read")
            return digest
        },
        digestTree: { _ in
            Issue.record("unproduced artifact was read")
            return digest
        },
        digestSourceCheckout: { _ in digest },
        semanticToolIdentity: { _, _ in
            ToolIdentitySnapshot(path: FilePath("/tool"), digest: digest)
        },
        taskState: { _ in .missing }, validateOutputs: { _ in })
    let plan = try await ColliderPlanner().plan(
        graph: TaskGraph([producer.build(), consumer.build()]), selected: [consumer.id],
        rebuildSelected: false, lowerings: [], services: services)
    let entry = try #require(plan.declaredEntries.first { $0.task == consumer.id })
    #expect(entry.isDeferred)
    #expect(!entry.isClean)
}

@Test func identicalDeclarationsAndSnapshotsProduceIdenticalPlanBytes() async throws {
    let input = FilePath("/fixture/selected-input")
    let selected = TaskDeclaration(
        id: TaskID(rawValue: "fixture.selected"),
        component: ComponentID(rawValue: "fixture"),
        inputs: [.file(input)])
    let graph = try TaskGraph([selected])
    let digest = ArtifactDigest(bytes: Array(repeating: 11, count: 32))
    let services = deterministicServices(digest: digest)

    let first = try await ColliderPlanner().plan(
        graph: graph,
        selected: [selected.id],
        rebuildSelected: false,
        lowerings: [],
        services: services)
    let second = try await ColliderPlanner().plan(
        graph: graph,
        selected: [selected.id],
        rebuildSelected: false,
        lowerings: [],
        services: services)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    #expect(try encoder.encode(first.reportedEntries) == encoder.encode(second.reportedEntries))
}

@Test func plannerFreezesStableDurationWorkloadAndSelectedEstimate() async throws {
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.release"),
        component: ComponentID(rawValue: "fixture"),
        durationEstimationMode: "release")
    let digest = ArtifactDigest(bytes: Array(repeating: 12, count: 32))
    let services = TaskPlanningServices(
        executorContext: BuildExecutorContext(role: .macOSARM64),
        digestBytes: { _ in digest },
        digestFile: { _ in digest },
        digestTree: { _ in digest },
        digestSourceCheckout: { _ in digest },
        semanticToolIdentity: { _, _ in
            ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
        },
        taskState: { _ in .missing },
        durationEstimate: { workload in
            #expect(workload.task == task.id)
            #expect(workload.lane == .lightweight)
            #expect(workload.coordinates == nil)
            #expect(workload.mode == "release")
            return 42_000
        },
        validateOutputs: { _ in })

    let plan = try await ColliderPlanner().plan(
        graph: TaskGraph([task]),
        selected: [task.id],
        rebuildSelected: false,
        lowerings: [],
        services: services)
    let entry = try #require(plan.declaredEntries.first)

    #expect(entry.durationWorkload?.task == task.id)
    #expect(entry.durationEstimate?.workload == entry.durationWorkload)
    #expect(entry.durationEstimate?.durationNanoseconds == 42_000)
}

@Test func anOutputThisAccountMayNotReadIsNotReportedAsAFailedResult() async throws {
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.signing-identity"),
        component: ComponentID(rawValue: "fixture"))
    let digest = ArtifactDigest(bytes: Array(repeating: 5, count: 32))

    func assess(
        validateOutputs: @escaping @Sendable (TaskDeclaration) throws -> Void,
        recordedIdentity: ArtifactDigest?
    ) async throws -> TaskPlanEntry {
        let services = TaskPlanningServices(
            executorContext: BuildExecutorContext(role: .macOSARM64),
            digestBytes: { _ in digest },
            digestFile: { _ in digest },
            digestTree: { _ in digest },
            digestSourceCheckout: { _ in digest },
            semanticToolIdentity: { _, _ in
                ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
            },
            taskState: { id in
                guard let recordedIdentity else { return .missing }
                return .record(
                    TaskStateRecord(
                        task: id,
                        identity: recordedIdentity,
                        outputs: [],
                        completedAt: "2026-01-01T00:00:00Z"))
            },
            validateOutputs: validateOutputs)
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([task]),
            selected: [task.id],
            rebuildSelected: false,
            lowerings: [],
            services: services)
        return try #require(plan.declaredEntries.first)
    }

    let planned = try await assess(validateOutputs: { _ in }, recordedIdentity: nil)
    let denied = try await assess(
        validateOutputs: { _ in throw Errno.permissionDenied },
        recordedIdentity: planned.identity)

    // Inputs agreed; the outputs were unreadable. Some of what a build
    // produces is legible only to the identity that executes, so an account
    // that inspects reaches this on outputs it was never meant to open --
    // which is not the same claim as a result that went bad.
    #expect(!denied.isClean)
    #expect(!denied.explanation.contains("output validation failed"))
    #expect(denied.explanation.contains("not readable by this account"))
}

@Test func planningDoesNotReadUnselectedInputsOrValidateUnselectedOutputs() async throws {
    let selected = TaskDeclaration(
        id: TaskID(rawValue: "fixture.selected"),
        component: ComponentID(rawValue: "fixture"),
        inputs: [.file(FilePath("/fixture/selected"))])
    let unselected = TaskDeclaration(
        id: TaskID(rawValue: "fixture.unselected"),
        component: ComponentID(rawValue: "fixture"),
        inputs: [.tree(FilePath("/fixture/unselected"))])
    let fileReads = Mutex(0)
    let treeReads = Mutex(0)
    let validations = Mutex(0)
    let digest = ArtifactDigest(bytes: Array(repeating: 13, count: 32))
    let services = TaskPlanningServices(
        executorContext: BuildExecutorContext(role: .macOSARM64),
        digestBytes: { _ in digest },
        digestFile: { _ in
            fileReads.withLock { $0 += 1 }
            return digest
        },
        digestTree: { _ in
            treeReads.withLock { $0 += 1 }
            return digest
        },
        digestSourceCheckout: { _ in digest },
        semanticToolIdentity: { _, _ in
            ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
        },
        taskState: { _ in .missing },
        validateOutputs: { _ in validations.withLock { $0 += 1 } })

    _ = try await ColliderPlanner().plan(
        graph: TaskGraph([selected, unselected]),
        selected: [selected.id],
        rebuildSelected: false,
        lowerings: [],
        services: services)

    #expect(fileReads.withLock { $0 } == 1)
    #expect(treeReads.withLock { $0 } == 0)
    #expect(validations.withLock { $0 } == 0)
}

@Test func executionAndArtifactCoordinatesAffectTaskIdentity() async throws {
    func identity(
        role: BuildRole = .macOSARM64,
        execution: ExecutionPlatform,
        artifact: ArtifactTarget
    ) async throws -> ArtifactDigest {
        let action = try AnyColliderAction(
            PlacementIdentityAction(
                executionPlatform: execution,
                artifactTarget: artifact))
        let task = TaskDeclaration(
            id: TaskID(rawValue: "fixture.placement"),
            component: ComponentID(rawValue: "fixture"),
            action: action)
        let consumer = TaskDeclaration(
            id: TaskID(rawValue: "fixture.consumer"),
            component: ComponentID(rawValue: "fixture"),
            dependencies: [task.id])
        let services = deterministicHashingServices(role: role)
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([task, consumer]),
            selected: [consumer.id],
            rebuildSelected: false,
            lowerings: [],
            services: services)
        return try #require(plan.declaredEntries.first { $0.task == task.id }).identity
    }

    // Each role computes only its own tasks' identities; what a task executes
    // on and produces is part of what it is.
    let onLinux = try await identity(
        role: .linuxX86_64,
        execution: .linuxX86_64Native,
        artifact: .linuxX86_64)
    let macOSArtifact = try await identity(
        execution: .macOSARM64Native,
        artifact: ArtifactTarget(operatingSystem: .macOS, architecture: .arm64, abi: "darwin"))

    #expect(onLinux != macOSArtifact)
}

@Test func planningPlacesTasksByBuildRole() async throws {
    let indexed = ArtifactDigest(bytes: Array(repeating: 42, count: 32))
    func plan(
        role: BuildRole,
        execution: ExecutionPlatform,
        artifact: ArtifactTarget,
        crossRoleStage: Bool = false
    ) async throws -> TaskPlanEntry? {
        let action = try AnyColliderAction(
            PlacementIdentityAction(
                executionPlatform: execution,
                artifactTarget: artifact))
        let task = TaskDeclaration(
            id: TaskID(rawValue: "fixture.placement"),
            component: ComponentID(rawValue: "fixture"),
            action: action)
        let consumer = TaskDeclaration(
            id: TaskID(rawValue: "fixture.consumer"),
            component: ComponentID(rawValue: "fixture"),
            dependencies: [task.id])
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([task, consumer]),
            selected: [consumer.id],
            rebuildSelected: false,
            lowerings: [],
            services: deterministicHashingServices(
                role: role,
                otherRoleIdentities: crossRoleStage ? [task.id: indexed] : nil))
        return plan.declaredEntries.first { $0.task == task.id }
    }

    let linux = try #require(
        try await plan(
            role: .linuxX86_64, execution: .linuxX86_64Native, artifact: .linuxX86_64))
    #expect(linux.coordinates?.backend == .bubblewrap)
    #expect(linux.coordinates?.runner == BuildRole.linuxX86_64.runner)
    #expect(linux.foreignRole == nil)

    // A role job leaves a consumer of the other role's work to the
    // cross-role stage, so it never hashes that work.
    #expect(
        try await plan(
            role: .macOSARM64, execution: .linuxX86_64Native, artifact: .linuxX86_64) == nil)

    // The cross-role stage fetches it by the identity the other role's index
    // names.
    let fetched = try #require(
        try await plan(
            role: .macOSARM64, execution: .linuxX86_64Native, artifact: .linuxX86_64,
            crossRoleStage: true))
    #expect(fetched.coordinates == nil)
    #expect(fetched.foreignRole == .linuxX86_64)
    #expect(fetched.identity == indexed)

    let macOS = try #require(
        try await plan(
            role: .linuxX86_64, execution: .macOSARM64Native,
            artifact: ArtifactTarget(operatingSystem: .macOS, architecture: .arm64, abi: "darwin"),
            crossRoleStage: true))
    #expect(macOS.foreignRole == .macOSARM64)
}

@Test func otherRoleTasksNothingHereConsumesLeaveThePlan() async throws {
    let action = try AnyColliderAction(
        PlacementIdentityAction(
            executionPlatform: .linuxX86_64Native,
            artifactTarget: .linuxX86_64))
    let linuxOnly = TaskDeclaration(
        id: TaskID(rawValue: "fixture.linux-test"),
        component: ComponentID(rawValue: "fixture"),
        action: action)
    let plan = try await ColliderPlanner().plan(
        graph: TaskGraph([linuxOnly]),
        selected: [linuxOnly.id],
        rebuildSelected: false,
        lowerings: [],
        services: deterministicHashingServices(role: .macOSARM64))
    #expect(plan.declaredEntries.isEmpty)
}

/// A task that names no platform follows its consumers: a download only the
/// other role's tasks read runs on that role, and one a task here reads runs
/// here.
@Test func platformFreeTasksRunWhereTheirConsumersDo() async throws {
    let download = TaskDeclaration(
        id: TaskID(rawValue: "fixture.download"),
        component: ComponentID(rawValue: "fixture"),
        action: try AnyColliderAction(AnyPlatformAction()))
    let linuxConsumer = TaskDeclaration(
        id: TaskID(rawValue: "fixture.linux-build"),
        component: ComponentID(rawValue: "fixture"),
        dependencies: [download.id],
        action: try AnyColliderAction(
            PlacementIdentityAction(
                executionPlatform: .linuxX86_64Native, artifactTarget: .linuxX86_64)))
    func planned(on role: BuildRole, consumers: [TaskDeclaration]) async throws -> [TaskID] {
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([download] + consumers),
            selected: ([download] + consumers).map(\.id),
            rebuildSelected: false,
            lowerings: [],
            services: deterministicHashingServices(role: role))
        return plan.declaredEntries.map(\.task)
    }
    #expect(try await planned(on: .macOSARM64, consumers: [linuxConsumer]).isEmpty)
    #expect(
        try await planned(on: .linuxX86_64, consumers: [linuxConsumer])
            == [download.id, linuxConsumer.id])
    let macOSConsumer = TaskDeclaration(
        id: TaskID(rawValue: "fixture.macos-build"),
        component: ComponentID(rawValue: "fixture"),
        dependencies: [download.id],
        action: try AnyColliderAction(
            PlacementIdentityAction(
                executionPlatform: .macOSARM64Native,
                artifactTarget: ArtifactTarget(operatingSystem: .macOS, architecture: .arm64))))
    #expect(
        try await planned(on: .macOSARM64, consumers: [linuxConsumer, macOSConsumer])
            == [download.id, macOSConsumer.id])
}

private struct AnyPlatformAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        func encode(into encoder: inout IdentityEncoder) { encoder.append("any-platform") }
    }

    static let kind: ActionKind = "fixture.any-platform"

    var identity: Identity { Identity() }
    var requirements: ActionRequirements { ActionRequirements(executionPlatform: nil) }

    func execute(in _: ActionContext) async throws {}
}

@Test func taskIdentityIsStableAcrossWorkspaceAndCacheRelocation() async throws {
    func plannedIdentity(
        workspace: FilePath,
        cache: FilePath
    ) async throws -> ArtifactDigest {
        let input = workspace.appending("Sources/input.txt")
        let output = cache.appending("generated/result.json")
        var builder = TaskBuilder(
            id: TaskID(rawValue: "fixture.relocatable"),
            component: ComponentID(rawValue: "fixture"))
        let _: ArtifactReference = try builder.output(
            "result",
            path: output,
            validation: .json)
        let task = builder.build(
            inputs: [
                .file(input),
                .string(
                    name: "FIXTURE_LINK_TARGET",
                    value: workspace.appending("Sources/include").string),
                .environment(
                    name: "FIXTURE_PATH",
                    value: workspace.appending("toolchain/bin").string),
            ],
            action: try AnyColliderAction(
                RelocatableIdentityAction(
                    input: input,
                    output: output,
                    environment: [
                        "CCACHE_BASEDIR": workspace.string,
                        "FIXTURE_MODE": "release",
                    ])))
        let services = deterministicHashingServices(
            identityPathMap: IdentityPathMap(roots: [
                IdentityPathRoot(name: "workspace", path: workspace),
                IdentityPathRoot(name: "cache", path: cache),
            ]))
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([task]),
            selected: [task.id],
            rebuildSelected: false,
            lowerings: [],
            services: services)
        return try #require(plan.declaredEntries.first).identity
    }

    let first = try await plannedIdentity(
        workspace: FilePath("/first/checkout"),
        cache: FilePath("/first/cache"))
    let second = try await plannedIdentity(
        workspace: FilePath("/second/nucleus"),
        cache: FilePath("/second/cache"))

    #expect(first == second)
}

@Test func taskIdentityIgnoresTheAccountThatPlansTheBuild() async throws {
    let workspace = FilePath("/nucleus/checkout")
    let cache = FilePath("/nucleus/cache")

    func plannedIdentity(account: String) async throws -> ArtifactDigest {
        let input = workspace.appending("Sources/input.txt")
        let output = cache.appending("generated/result.json")
        var builder = TaskBuilder(
            id: TaskID(rawValue: "fixture.account-independent"),
            component: ComponentID(rawValue: "fixture"))
        let _: ArtifactReference = try builder.output(
            "result",
            path: output,
            validation: .json)
        let task = builder.build(
            inputs: [.file(input)],
            action: try AnyColliderAction(
                RelocatableIdentityAction(
                    input: input,
                    output: output,
                    environment: [
                        "FIXTURE_MODE": "release",
                        "HOME": "/Users/\(account)",
                        "LOGNAME": account,
                        "USER": account,
                    ])))
        let services = deterministicHashingServices(
            identityPathMap: IdentityPathMap(roots: [
                IdentityPathRoot(name: "workspace", path: workspace),
                IdentityPathRoot(name: "cache", path: cache),
            ]))
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([task]),
            selected: [task.id],
            rebuildSelected: false,
            lowerings: [],
            services: services)
        return try #require(plan.declaredEntries.first).identity
    }

    let developer = try await plannedIdentity(account: "maddy")
    let builder = try await plannedIdentity(account: "protected-main-ci")

    #expect(developer == builder)
}

@Test func taskIdentityMatchesBeforeAndAfterCommittingTheEffectiveSourceTree() async throws {
    let repository = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-task-source-commit-independent-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: repository) }
    try initializeGitRepository(repository)
    let sources = repository.appendingPathComponent("Sources")
    try FileManager.default.createDirectory(
        at: sources,
        withIntermediateDirectories: true)
    let tracked = sources.appendingPathComponent("Value.swift")
    try Data("let value = 1\n".utf8).write(to: tracked)
    try commitAll(repository)

    let sourcePath = FilePath(sources.path)
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.source-checkout"),
        component: ComponentID(rawValue: "fixture"),
        inputs: [.sourceCheckout(sourcePath)])
    func plannedIdentity() async throws -> ArtifactDigest {
        let digests = PlanningArtifactDigestCache()
        let services = TaskPlanningServices(
            executorContext: BuildExecutorContext(role: .macOSARM64),
            digestBytes: { ArtifactHasher.digest(bytes: Data($0)) },
            digestFile: { try digests.digest(file: $0) },
            digestTree: { try digests.digest(tree: $0) },
            digestSourceCheckout: { try await digests.digest(sourceCheckout: $0) },
            semanticToolIdentity: { _, _ in
                ToolIdentitySnapshot(
                    path: FilePath("/fixture/tool"),
                    digest: ArtifactDigest(bytes: Array(repeating: 7, count: 32)))
            },
            taskState: { _ in .missing },
            validateOutputs: { _ in })
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([task]),
            selected: [task.id],
            rebuildSelected: false,
            lowerings: [],
            services: services)
        return try #require(plan.declaredEntries.first).identity
    }

    try Data("let value = 2\n".utf8).write(to: tracked)
    try Data("let added = true\n".utf8).write(
        to: sources.appendingPathComponent("Added.swift"))
    let dirty = try await plannedIdentity()
    try commitAll(repository)

    #expect(try await plannedIdentity() == dirty)
}

@Test func semanticDependencyOrderDoesNotAffectTaskIdentity() async throws {
    let first = TaskDeclaration(
        id: TaskID(rawValue: "fixture.first"),
        component: ComponentID(rawValue: "fixture"),
        inputs: [.string(name: "value", value: "first")])
    let second = TaskDeclaration(
        id: TaskID(rawValue: "fixture.second"),
        component: ComponentID(rawValue: "fixture"),
        inputs: [.string(name: "value", value: "second")])
    let consumerID = TaskID(rawValue: "fixture.consumer")

    func identity(dependencies: [TaskID]) async throws -> ArtifactDigest {
        let consumer = TaskDeclaration(
            id: consumerID,
            component: ComponentID(rawValue: "fixture"),
            dependencies: dependencies)
        let plan = try await ColliderPlanner().plan(
            graph: TaskGraph([first, second, consumer]),
            selected: [consumerID],
            rebuildSelected: false,
            lowerings: [],
            services: deterministicHashingServices())
        return try #require(
            plan.declaredEntries.first { $0.task == consumerID }
        ).identity
    }

    #expect(
        try await identity(dependencies: [first.id, second.id])
            == identity(dependencies: [second.id, first.id]))
}

private struct PlacementIdentityAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        func encode(into encoder: inout IdentityEncoder) {
            encoder.append("stable-action")
        }
    }

    static let kind: ActionKind = "fixture.placement"

    let executionPlatform: ExecutionPlatform
    let artifactTarget: ArtifactTarget

    var identity: Identity { Identity() }

    var requirements: ActionRequirements {
        ActionRequirements(
            executionPlatform: executionPlatform,
            artifactTarget: artifactTarget)
    }

    func execute(in _: ActionContext) async throws {}
}

private struct RelocatableIdentityAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let input: FilePath
        let output: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: input)
            encoder.append(path: output)
        }
    }

    static let kind: ActionKind = "fixture.relocatable"

    let input: FilePath
    let output: FilePath
    let environment: [String: String]

    var identity: Identity { Identity(input: input, output: output) }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .input(input)),
                ActionEffect(.write, scope: .output(output)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in _: ActionContext) async throws {}
}

private func deterministicServices(digest: ArtifactDigest) -> TaskPlanningServices {
    TaskPlanningServices(
        executorContext: BuildExecutorContext(role: .macOSARM64),
        digestBytes: { _ in digest },
        digestFile: { _ in digest },
        digestTree: { _ in digest },
        digestSourceCheckout: { _ in digest },
        semanticToolIdentity: { _, _ in
            ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
        },
        taskState: { _ in .missing },
        validateOutputs: { _ in })
}

private func deterministicHashingServices(
    role: BuildRole = .macOSARM64,
    identityPathMap: IdentityPathMap = .empty,
    otherRoleIdentities: [TaskID: ArtifactDigest]? = nil
) -> TaskPlanningServices {
    let digest = ArtifactDigest(bytes: Array(repeating: 17, count: 32))
    return TaskPlanningServices(
        executorContext: BuildExecutorContext(role: role),
        identityPathMap: identityPathMap,
        digestBytes: { ArtifactDigest.sha256(Data($0)) },
        digestFile: { _ in digest },
        digestTree: { _ in digest },
        digestSourceCheckout: { _ in digest },
        semanticToolIdentity: { _, _ in
            ToolIdentitySnapshot(path: FilePath("/fixture/tool"), digest: digest)
        },
        taskState: { _ in .missing },
        otherRoleIdentities: otherRoleIdentities,
        validateOutputs: { _ in })
}

private func initializeGitRepository(_ repository: URL) throws {
    try FileManager.default.createDirectory(
        at: repository,
        withIntermediateDirectories: true)
    try runGit(at: repository, arguments: ["init", "--quiet"])
    try runGit(
        at: repository,
        arguments: ["config", "user.name", "Collider Tests"])
    try runGit(
        at: repository,
        arguments: ["config", "user.email", "collider@example.invalid"])
}

private func commitAll(_ repository: URL) throws {
    try runGit(at: repository, arguments: ["add", "--all"])
    try runGit(
        at: repository,
        arguments: ["commit", "--quiet", "--message", "fixture"])
}

private func runGit(at repository: URL, arguments: [String]) throws {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = repository
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = output
    try process.run()
    _ = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw CocoaError(.fileWriteUnknown)
    }
}
