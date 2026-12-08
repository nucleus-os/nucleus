import ColliderCore
import ColliderPersistence
import Foundation
import SystemPackage

public struct TaskExecutionOptions: Sendable {
    public var dryRun: Bool
    public var rebuildSelected: Bool
    public var verbose: Bool
    public var quiet: Bool
    public var machineReadable: Bool
    public var laneLimits: TaskLaneLimits
    /// Receives each task's encoded identity components as planning computes
    /// them, for an inspection that needs to read an identity rather than
    /// compare two digests. It observes only.
    public var identityObserver: (@Sendable (TaskID, PlannedIdentityKind, [UInt8]) -> Void)?
    /// Receives both encodings behind a rejected record, the one a prior
    /// execution kept and the one this plan computed. It observes only.
    public var identityDivergenceObserver: (@Sendable (TaskID, [UInt8], [UInt8]) -> Void)?
    /// Receives the source closures a frozen plan read, and the identity each
    /// had when planning read it, before anything that plan describes runs. A
    /// run revalidates against these rather than against the checkout at
    /// large. It observes only.
    public var sourceClosureObserver: (@Sendable ([PlannedSourceClosure]) -> Void)?
    /// The build role this run plans and executes as. Nil means the role this
    /// host plays.
    public var role: BuildRole?
    /// Where task products are fetched before executing and published after.
    public var productStore: (any TaskProductStore)?
    /// The placement roots product paths are named under on this machine.
    public var productPlacement: IdentityPathMap

    public init(
        role: BuildRole? = nil,
        dryRun: Bool = false,
        rebuildSelected: Bool = false,
        verbose: Bool = false,
        quiet: Bool = false,
        machineReadable: Bool = false,
        laneLimits: TaskLaneLimits = TaskLaneLimits(),
        identityObserver:
            (@Sendable (TaskID, PlannedIdentityKind, [UInt8]) -> Void)? = nil,
        identityDivergenceObserver:
            (@Sendable (TaskID, [UInt8], [UInt8]) -> Void)? = nil,
        sourceClosureObserver: (@Sendable ([PlannedSourceClosure]) -> Void)? = nil,
        productStore: (any TaskProductStore)? = nil,
        productPlacement: IdentityPathMap = .empty
    ) {
        self.dryRun = dryRun
        self.rebuildSelected = rebuildSelected
        self.verbose = verbose
        self.quiet = quiet
        self.machineReadable = machineReadable
        self.laneLimits = laneLimits
        self.identityObserver = identityObserver
        self.identityDivergenceObserver = identityDivergenceObserver
        self.sourceClosureObserver = sourceClosureObserver
        self.productStore = productStore
        self.productPlacement = productPlacement
        self.role = role
    }
}

/// How many tasks of a lane may run at once.
///
/// One container at a time. Two ran concurrently, each sized for half the
/// machine, and the two settings were kept consistent with each other so that
/// two halves made a whole. Halving both sides conserves aggregate throughput
/// -- twelve cores twice is twenty-four cores once -- while doubling the ways
/// a machine can be oversubscribed, so what the division bought was a memory
/// ceiling rather than speed. A container build now takes the machine, and the
/// lightweight lane still overlaps it, so host work is not blocked behind a
/// four-hour build.
///
/// What this costs is the short container tasks that used to pair up and now
/// queue, and it was measured rather than guessed at. The sweep that first ran
/// this way executed for 3,672 s against a critical path of 446 s, so roughly
/// seven eighths of it was work waiting for the lane rather than for its
/// inputs; `browser.arm64.test` waited 3,557 s to run 12.4 s. That cost is
/// accepted deliberately. Admitting concurrent tasks while their declared
/// allocations fit the machine would recover most of it, and is deliberately
/// not done: it is a scheduler that reasons about capacity, which is more
/// machinery than the wall clock it saves is worth.
public struct TaskLaneLimits: Hashable, Sendable {
    public let lightweight: Int
    public let oci: Int

    public init(lightweight: Int = 4, oci: Int = 1) {
        precondition(lightweight > 0)
        precondition(oci > 0)
        self.lightweight = lightweight
        self.oci = oci
    }

    fileprivate func limit(for lane: TaskExecutionLane) -> Int {
        switch lane {
        case .lightweight: lightweight
        case .oci: oci
        case .hostExclusive: 1
        }
    }
}

public struct TaskExecutionReport: Codable, Sendable {
    public let plan: [TaskPlanEntry]
    public let executed: [TaskID]
    public let taskTimings: [TaskExecutionTiming]
    public let containerExecutionTimings: [TaskContainerExecutionTiming]
    public let planningDurationNanoseconds: UInt64
    public let selectedInputHashingDurationNanoseconds: UInt64
    public let swiftPMInvocationCount: Int
    public let executionDurationNanoseconds: UInt64
    public let criticalPathDurationNanoseconds: UInt64
    public let schedulingWaitDurationNanoseconds: UInt64

    public init(
        plan: [TaskPlanEntry],
        executed: [TaskID],
        taskTimings: [TaskExecutionTiming],
        containerExecutionTimings: [TaskContainerExecutionTiming],
        planningDurationNanoseconds: UInt64,
        selectedInputHashingDurationNanoseconds: UInt64,
        swiftPMInvocationCount: Int,
        executionDurationNanoseconds: UInt64,
        criticalPathDurationNanoseconds: UInt64,
        schedulingWaitDurationNanoseconds: UInt64
    ) {
        self.plan = plan
        self.executed = executed
        self.taskTimings = taskTimings
        self.containerExecutionTimings = containerExecutionTimings
        self.planningDurationNanoseconds = planningDurationNanoseconds
        self.selectedInputHashingDurationNanoseconds =
            selectedInputHashingDurationNanoseconds
        self.swiftPMInvocationCount = swiftPMInvocationCount
        self.executionDurationNanoseconds = executionDurationNanoseconds
        self.criticalPathDurationNanoseconds = criticalPathDurationNanoseconds
        self.schedulingWaitDurationNanoseconds = schedulingWaitDurationNanoseconds
    }
}

public struct TaskExecutionTiming: Codable, Sendable {
    public let task: TaskID
    public let durationNanoseconds: UInt64
    /// How long the task was ready before the scheduler started it.
    public let schedulingWaitNanoseconds: UInt64

    public init(
        task: TaskID,
        durationNanoseconds: UInt64,
        schedulingWaitNanoseconds: UInt64 = 0
    ) {
        self.task = task
        self.durationNanoseconds = durationNanoseconds
        self.schedulingWaitNanoseconds = schedulingWaitNanoseconds
    }
}

public struct TaskContainerExecutionTiming: Codable, Sendable {
    public let task: TaskID
    public let executionIndex: Int
    public let timings: OCIExecutionTimings

    public init(
        task: TaskID,
        executionIndex: Int,
        timings: OCIExecutionTimings
    ) {
        self.task = task
        self.executionIndex = executionIndex
        self.timings = timings
    }
}

private enum ScheduledTask: Hashable, Sendable {
    case swiftBuild(Int)
    case declared(Int)
}

private struct ScheduledTaskExecution: Sendable {
    let scheduledTask: ScheduledTask
    let task: TaskDeclaration
    let plan: TaskPlanEntry
    let swiftBuildAttribution: String?
    let recordsActiveArtifact: Bool
}

private struct ScheduledTaskResult: Sendable {
    let scheduledTask: ScheduledTask
    let task: TaskID
    let durationNanoseconds: UInt64
    let observations: TaskExecutionObservations
}

/// How a scheduled task ended. A failure is a result, so the run keeps
/// scheduling what does not depend on it; only an interruption throws.
private enum ScheduledTaskOutcome: Sendable {
    case succeeded(ScheduledTaskResult)
    case failed(ScheduledTask, ExecutionFailure)
}

private func canSchedule(
    _ candidate: ScheduledTask,
    swiftBuildPlans: [TaskPlanEntry],
    declaredPlans: [TaskPlanEntry],
    running: [ScheduledTask: TaskExecutionLane],
    runningClaims: [ScheduledTask: [PlannedTaskClaim]],
    limits: TaskLaneLimits
) -> Bool {
    let lane: TaskExecutionLane
    let claims: [PlannedTaskClaim]
    switch candidate {
    case .swiftBuild(let index):
        lane = swiftBuildPlans[index].lane
        claims = swiftBuildPlans[index].claims
    case .declared(let index):
        lane = declaredPlans[index].lane
        claims = declaredPlans[index].claims
    }

    guard runningClaims.values.allSatisfy({ !claimsConflict($0, claims) })
    else { return false }
    if lane == .hostExclusive {
        return running.isEmpty
    }
    if running.values.contains(.hostExclusive) {
        return false
    }
    return running.values.count(where: { $0 == lane }) < limits.limit(for: lane)
}

private func claimsConflict(
    _ lhs: [PlannedTaskClaim],
    _ rhs: [PlannedTaskClaim]
) -> Bool {
    for left in lhs {
        for right in rhs where left.access == .exclusive || right.access == .exclusive {
            switch (left.subject, right.subject) {
            case (.named(let leftName), .named(let rightName)):
                if leftName == rightName { return true }
            case (.path(let leftPath), .path(let rightPath)):
                if FilePath(leftPath).overlaps(FilePath(rightPath)) { return true }
            case (.named, .path), (.path, .named):
                break
            }
        }
    }
    return false
}

private func scheduledTaskID(
    _ scheduled: ScheduledTask,
    swiftBuilds: [LoweredExecutionTask],
    declaredTasks: [TaskDeclaration]
) -> TaskID {
    switch scheduled {
    case .swiftBuild(let index): swiftBuilds[index].task.id
    case .declared(let index): declaredTasks[index].id
    }
}

private func scheduledTaskLane(
    _ scheduled: ScheduledTask,
    swiftBuildPlans: [TaskPlanEntry],
    declaredPlans: [TaskPlanEntry]
) -> TaskExecutionLane {
    switch scheduled {
    case .swiftBuild(let index): swiftBuildPlans[index].lane
    case .declared(let index): declaredPlans[index].lane
    }
}

private func estimatedCriticalPathPriorities(
    swiftBuilds: [LoweredExecutionTask],
    swiftBuildPlans: [TaskPlanEntry],
    declaredTasks: [TaskDeclaration],
    declaredPlans: [TaskPlanEntry],
    buildPrerequisites: [TaskID: Set<TaskID>],
    buildsByOwner: [TaskID: Set<TaskID>]
) throws -> [TaskID: UInt64] {
    func estimatedDuration(_ plan: TaskPlanEntry) -> UInt64 {
        guard !plan.isClean else { return 0 }
        if let estimate = plan.durationEstimate?.durationNanoseconds {
            return estimate
        }
        return switch plan.lane {
        case .lightweight: 1_000_000_000
        case .hostExclusive: 10_000_000_000
        case .oci: 60_000_000_000
        }
    }

    var durations: [TaskID: UInt64] = [:]
    for (task, plan) in zip(swiftBuilds.map(\.task), swiftBuildPlans) {
        durations[task.id] = estimatedDuration(plan)
    }
    for (task, plan) in zip(declaredTasks, declaredPlans) {
        durations[task.id] = estimatedDuration(plan)
    }

    var successors: [TaskID: Set<TaskID>] = [:]
    for build in swiftBuilds {
        for prerequisite in buildPrerequisites[build.task.id, default: []]
        where durations[prerequisite] != nil {
            successors[prerequisite, default: []].insert(build.task.id)
        }
    }
    for task in declaredTasks {
        let prerequisites = Set(task.executionDependencies).union(
            buildsByOwner[task.id, default: []])
        for prerequisite in prerequisites where durations[prerequisite] != nil {
            successors[prerequisite, default: []].insert(task.id)
        }
    }

    // Lowering adds owner-completion edges that the declaration graph does
    // not contain. Validate the graph the scheduler actually executes before
    // computing priorities, rather than recursively following unchecked edges.
    let schedulingDeclarations =
        swiftBuilds.map { build in
            TaskDeclaration(
                id: build.task.id, component: build.task.component,
                dependencies: Array(buildPrerequisites[build.task.id, default: []]).sorted {
                    $0.rawValue < $1.rawValue
                })
        }
        + declaredTasks.map { task in
            TaskDeclaration(
                id: task.id, component: task.component,
                dependencies: Array(
                    Set(task.executionDependencies).union(buildsByOwner[task.id, default: []])
                )
                .sorted { $0.rawValue < $1.rawValue })
        }
    let schedule = try TaskGraph(schedulingDeclarations).orderedTasks(
        selecting: durations.keys.sorted { $0.rawValue < $1.rawValue })
    var priorities: [TaskID: UInt64] = [:]
    for task in schedule.reversed() {
        let downstream = successors[task.id, default: []].compactMap { priorities[$0] }.max() ?? 0
        priorities[task.id] = durations[task.id, default: 0] &+ downstream
    }
    return priorities
}

extension ColliderRuntime {
    public func withTaskLocks<Result: Sendable>(
        _ locks: Set<TaskLock>,
        stateRoot: FilePath,
        purpose: String,
        operation: @Sendable () async throws -> Result
    ) async throws -> Result {
        let heldLocks = try await acquireTaskLocks(
            Array(locks),
            stateRoot: stateRoot,
            run: nil,
            registry: nil,
            purpose: purpose,
            cancellation: cancellation)
        defer { withExtendedLifetime(heldLocks) {} }
        return try await operation()
    }

    public func execute(
        plan frozenPlan: ExecutionPlan,
        stateRoot: FilePath,
        workflowLocks: [TaskLock] = [],
        run: RunHandle? = nil,
        registry: RunRegistry? = nil,
        options: TaskExecutionOptions = TaskExecutionOptions(),
        planningDurationNanoseconds: UInt64,
        selectedInputHashingDurationNanoseconds: UInt64,
        recordingCompletedTimings: (
            @Sendable ([TaskExecutionTiming], [TaskPlanEntry]) -> Void
        )? = nil
    ) async throws -> TaskExecutionReport {
        let previousOutputPresentation = taskOutputPresentation
        taskOutputPresentation =
            if options.quiet || options.machineReadable {
                .quiet
            } else if options.verbose {
                .verbose
            } else {
                .default
            }
        defer { taskOutputPresentation = previousOutputPresentation }

        try FileManager.default.createDirectory(
            atPath: stateRoot.string, withIntermediateDirectories: true)
        let taskStateStore = TaskStateStore(root: stateRoot)
        // Captured once: a completing task records what its identity was
        // computed from, so a later plan that disagrees can say where.
        let plannedIdentityComponents = frozenPlan.identityComponents
        let eventRegistry = registry ?? logging?.registry
        let eventRun = run ?? logging?.run
        let workflowHeldLocks: [ColliderFileLock]
        if options.dryRun {
            workflowHeldLocks = []
        } else {
            workflowHeldLocks = try await acquireTaskLocks(
                workflowLocks,
                stateRoot: stateRoot,
                run: eventRun,
                registry: eventRegistry,
                purpose: "workflow",
                cancellation: cancellation)
        }
        defer { withExtendedLifetime(workflowHeldLocks) {} }

        let ordered = frozenPlan.declaredTasks
        var plan = frozenPlan.declaredEntries
        let swiftBuilds = frozenPlan.loweredTasks
        var swiftBuildPlans = frozenPlan.loweredEntries
        let reportedPlan = swiftBuildPlans + plan
        let swiftPMInvocationCount = swiftBuildPlans.count
        if let eventRun, let eventRegistry {
            try await eventRegistry.recordPlan(reportedPlan, in: eventRun)
            // A clean task establishes nothing during this run, but what it
            // established is still what is active. Recording it here is what
            // lets the run record name the same artifact whether or not the run
            // had work to do; the execution path below records this same
            // identity for the same task when it does run.
            for (task, entry) in zip(ordered, plan)
            where entry.isClean && task.recordsActiveArtifact {
                try await eventRegistry.recordActiveArtifact(
                    entry.identity,
                    name: task.component.rawValue,
                    in: eventRun)
            }
            try await eventRegistry.recordPlanningDuration(
                planningDurationNanoseconds,
                in: eventRun)
            try await eventRegistry.recordPlanningMetrics(
                selectedInputHashingDurationNanoseconds:
                    selectedInputHashingDurationNanoseconds,
                swiftPMInvocationCount: swiftPMInvocationCount,
                in: eventRun)
        }
        if options.dryRun {
            return TaskExecutionReport(
                plan: reportedPlan,
                executed: [],
                taskTimings: [],
                containerExecutionTimings: [],
                planningDurationNanoseconds: planningDurationNanoseconds,
                selectedInputHashingDurationNanoseconds:
                    selectedInputHashingDurationNanoseconds,
                swiftPMInvocationCount: swiftPMInvocationCount,
                executionDurationNanoseconds: 0,
                criticalPathDurationNanoseconds: 0,
                schedulingWaitDurationNanoseconds: 0)
        }
        let executionStart = ContinuousClock().now
        let startupPhases = HostPhaseRecorder(registry: eventRegistry, run: eventRun)
        let priorState = try await startupPhases.withPhase("loading execution task state") {
            try taskStateStore.snapshot()
        }
        // This provider starts after planning, and sees artifact content only
        // after its producer completes. No planning-local tree digest can be
        // reused across a producer's write.
        let artifactInputs = try await startupPhases.withPhase(
            "loading execution artifact digest index"
        ) {
            PlanningInputProvider(digestIndex: stateRoot.appending("artifact-digests.json"))
        }
        var artifactDigests: [ArtifactReference: ArtifactDigest] = [:]
        if let eventRun, let eventRegistry {
            for entry in swiftBuildPlans where entry.isClean {
                try await eventRegistry.record(
                    .task(
                        .skipped(
                            task: entry.task,
                            explanation: entry.explanation)),
                    in: eventRun)
            }
            for entry in plan where entry.isClean {
                try await eventRegistry.record(
                    .task(
                        .skipped(
                            task: entry.task,
                            explanation: entry.explanation)),
                    in: eventRun)
            }
        }

        let buildsByOwner = swiftBuilds.reduce(
            into: [TaskID: Set<TaskID>]()
        ) { result, build in
            for owner in build.logicalOwners {
                result[owner, default: []].insert(build.task.id)
            }
        }
        let buildPrerequisites = Dictionary(
            uniqueKeysWithValues: swiftBuilds.map {
                ($0.task.id, $0.prerequisites.union($0.task.executionDependencies))
            })
        let schedulingPriorities = try await startupPhases.withPhase(
            "validating and prioritizing execution graph"
        ) {
            try estimatedCriticalPathPriorities(
                swiftBuilds: swiftBuilds,
                swiftBuildPlans: swiftBuildPlans,
                declaredTasks: ordered,
                declaredPlans: plan,
                buildPrerequisites: buildPrerequisites,
                buildsByOwner: buildsByOwner)
        }
        var completed = Set(plan.filter(\.isClean).map(\.task))
        var resolvedIdentities = Dictionary(
            uniqueKeysWithValues: (plan + swiftBuildPlans).map { ($0.task, $0.identity) })
        // What each identity was resolved over at execution time. Planning
        // recorded the same for the plan it froze, but a run resolves again
        // against the artifacts its own upstream tasks just produced, and the
        // record has to describe the identity it stores rather than an earlier
        // one that agreed by luck.
        var resolvedIdentityComponents: [TaskID: [UInt8]] = [:]
        completed.formUnion(swiftBuildPlans.filter(\.isClean).map(\.task))
        var pendingBuilds = swiftBuilds.indices.filter {
            !swiftBuildPlans[$0].isClean
        }
        var pendingTasks = ordered.indices.filter { !plan[$0].isClean }
        var executed: [TaskID] = []
        var taskTimings: [TaskExecutionTiming] = []
        // A task that completed produced a measurement, and a different task
        // failing afterwards does not unmake it. Reporting on the way out
        // rather than after the return is what lets a failing run contribute
        // what it observed: estimates that only ever refresh on green runs go
        // stale across exactly the streaks that change the graph most.
        // `taskTimings` holds only tasks the group returned, so failed and
        // cancelled work never reaches it.
        defer { recordingCompletedTimings?(taskTimings, swiftBuildPlans + plan) }
        var containerExecutionTimings: [TaskContainerExecutionTiming] = []
        var running: [ScheduledTask: TaskExecutionLane] = [:]
        var runningClaims: [ScheduledTask: [PlannedTaskClaim]] = [:]
        var readySince: [ScheduledTask: ContinuousClock.Instant] = [:]
        var schedulingWaitDuration: UInt64 = 0
        var schedulingWaitByTask: [TaskID: UInt64] = [:]
        var criticalPathByTask: [TaskID: UInt64] = [:]
        // A failed task stops only what depends on it. Each failed task is its
        // own cause; a blocked task's causes are its dependencies' causes.
        var failures: [ExecutionFailure] = []
        var causes: [TaskID: Set<TaskID>] = [:]
        var blocked: [TaskID: [TaskID]] = [:]
        var blockedDependencies: [TaskID: Set<TaskID>] = [:]

        try await withThrowingTaskGroup(of: ScheduledTaskOutcome.self) { group in
            while !pendingBuilds.isEmpty || !pendingTasks.isEmpty || !running.isEmpty {
                while true {
                    let readyBuilds = pendingBuilds.compactMap {
                        index -> ScheduledTask? in
                        buildPrerequisites[swiftBuilds[index].task.id, default: []]
                            .isSubset(of: completed)
                            ? .swiftBuild(index) : nil
                    }
                    let readyDeclared = pendingTasks.compactMap {
                        index -> ScheduledTask? in
                        let task = ordered[index]
                        let dependenciesReady = task.executionDependencies.allSatisfy {
                            completed.contains($0)
                        }
                        let swiftBuildsReady = buildsByOwner[
                            task.id, default: []
                        ].isSubset(of: completed)
                        return dependenciesReady && swiftBuildsReady
                            ? .declared(index) : nil
                    }
                    for ready in readyBuilds + readyDeclared where readySince[ready] == nil {
                        readySince[ready] = ContinuousClock().now
                    }
                    let ready = (readyBuilds + readyDeclared).sorted { left, right in
                        let leftID = scheduledTaskID(
                            left,
                            swiftBuilds: swiftBuilds,
                            declaredTasks: ordered)
                        let rightID = scheduledTaskID(
                            right,
                            swiftBuilds: swiftBuilds,
                            declaredTasks: ordered)
                        let leftPriority = schedulingPriorities[leftID, default: 0]
                        let rightPriority = schedulingPriorities[rightID, default: 0]
                        if leftPriority != rightPriority {
                            return leftPriority > rightPriority
                        }
                        return leftID.rawValue < rightID.rawValue
                    }
                    let highestPriorityExclusive = ready.first { candidate in
                        scheduledTaskLane(
                            candidate,
                            swiftBuildPlans: swiftBuildPlans,
                            declaredPlans: plan) == .hostExclusive
                    }.flatMap { exclusive -> ScheduledTask? in
                        guard let first = ready.first else { return nil }
                        // Exclusive work runs alone, so what it costs is its
                        // own duration -- paid wherever it runs -- plus
                        // whatever had to drain to give it the machine. The
                        // drain is zero exactly when nothing is running, which
                        // makes an idle machine the cheapest moment a run will
                        // ever offer for a barrier. The comparison below can
                        // never find that moment: a barrier cheap enough to be
                        // worth taking it is by construction outranked by the
                        // work it would run beside, so it waits for a full
                        // machine to drain instead. Every host-exclusive task
                        // in run 34066753916 was ready at the first scheduling
                        // boundary and none started before 655 s.
                        if running.isEmpty { return exclusive }
                        let exclusiveID = scheduledTaskID(
                            exclusive,
                            swiftBuilds: swiftBuilds,
                            declaredTasks: ordered)
                        let firstID = scheduledTaskID(
                            first,
                            swiftBuilds: swiftBuilds,
                            declaredTasks: ordered)
                        let runningPriority =
                            running.keys.map {
                                schedulingPriorities[
                                    scheduledTaskID(
                                        $0,
                                        swiftBuilds: swiftBuilds,
                                        declaredTasks: ordered),
                                    default: 0]
                            }.max() ?? 0
                        return schedulingPriorities[exclusiveID, default: 0]
                            >= max(
                                schedulingPriorities[firstID, default: 0],
                                runningPriority)
                            ? exclusive : nil
                    }
                    // Once an exclusive task is at least as important as all
                    // ready and running work, stop filling other lanes. Existing
                    // work drains and it starts at the next scheduling boundary.
                    let candidates = highestPriorityExclusive.map { [$0] } ?? ready
                    let candidate = candidates.first(where: { candidate in
                        canSchedule(
                            candidate,
                            swiftBuildPlans: swiftBuildPlans,
                            declaredPlans: plan,
                            running: running,
                            runningClaims: runningClaims,
                            limits: options.laneLimits)
                    })

                    guard let candidate else { break }
                    let task: TaskDeclaration
                    let lane: TaskExecutionLane
                    let execution: ScheduledTaskExecution
                    switch candidate {
                    case .swiftBuild(let index):
                        pendingBuilds.removeAll { $0 == index }
                        task = swiftBuilds[index].task
                        lane = swiftBuildPlans[index].lane
                        execution = ScheduledTaskExecution(
                            scheduledTask: candidate,
                            task: task,
                            plan: swiftBuildPlans[index],
                            swiftBuildAttribution: swiftBuilds[index].attribution,
                            recordsActiveArtifact: false)
                    case .declared(let index):
                        pendingTasks.removeAll { $0 == index }
                        task = ordered[index]
                        lane = plan[index].lane
                        execution = ScheduledTaskExecution(
                            scheduledTask: candidate,
                            task: task,
                            plan: plan[index],
                            swiftBuildAttribution: nil,
                            recordsActiveArtifact: true)
                    }
                    let resolution = try TaskArtifactIdentity.resolve(
                        recipe: execution.plan.recipeIdentity, task: task,
                        dependencyIdentity: { resolvedIdentities[$0]! }
                    ) { reference in
                        if let digest = artifactDigests[reference] { return digest }
                        let digest = try artifactInputs.digest(artifact: reference)
                        artifactDigests[reference] = digest
                        return digest
                    }
                    let resolvedIdentity = resolution.digest
                    resolvedIdentities[task.id] = resolvedIdentity
                    if let components = resolution.components {
                        resolvedIdentityComponents[task.id] = components
                    }
                    var reusable = false
                    if !execution.plan.isForced, task.assessmentPolicy != .always,
                        case .record(let prior) = priorState.lookup(task.id),
                        prior.identity == resolvedIdentity,
                        prior.discoveredInputsAreCurrent(digest: ArtifactHasher.digest(file:))
                    {
                        do {
                            try TaskOutputValidator(fileSystem: actionFileSystem()).validate(task)
                            if hasOCIRuntimeBackend, let action = task.action,
                                !action.imagePreparations.isEmpty
                            {
                                try OCIImageOutputValidator(images: await ociImages()).validate(
                                    task)
                            }
                            reusable = true
                        } catch {
                            // A matching key never excuses missing or invalid
                            // outputs, including an evicted OCI image.
                            reusable = false
                        }
                    }
                    let assessed = execution.plan.assessed(
                        identity: resolvedIdentity,
                        isClean: reusable,
                        explanation: reusable
                            ? "consumed artifact content and outputs are current"
                            : execution.plan.isDeferred
                                ? "execution required after artifact assessment"
                                : execution.plan.explanation)
                    switch candidate {
                    case .swiftBuild(let index): swiftBuildPlans[index] = assessed
                    case .declared(let index): plan[index] = assessed
                    }
                    if let eventRun, let eventRegistry {
                        try await eventRegistry.recordAssessment(assessed, in: eventRun)
                    }
                    if reusable {
                        completed.insert(task.id)
                        readySince.removeValue(forKey: candidate)
                        if let eventRun, let eventRegistry {
                            try await eventRegistry.record(
                                .task(.skipped(task: task.id, explanation: assessed.explanation)),
                                in: eventRun)
                            if execution.recordsActiveArtifact, task.recordsActiveArtifact {
                                try await eventRegistry.recordActiveArtifact(
                                    resolvedIdentity,
                                    name: task.component.rawValue, in: eventRun)
                            }
                        }
                        continue
                    }
                    let assessedExecution = ScheduledTaskExecution(
                        scheduledTask: execution.scheduledTask, task: task, plan: assessed,
                        swiftBuildAttribution: execution.swiftBuildAttribution,
                        recordsActiveArtifact: execution.recordsActiveArtifact)
                    running[candidate] = lane
                    runningClaims[candidate] = execution.plan.claims
                    // The per-task wait is what says whether the graph or the
                    // scheduler held this task back, and summing it away leaves
                    // a total that cannot answer that for any single task.
                    let taskSchedulingWait =
                        readySince.removeValue(forKey: candidate)
                        .map { elapsedNanoseconds(since: $0) } ?? 0
                    schedulingWaitDuration &+= taskSchedulingWait
                    schedulingWaitByTask[task.id] = taskSchedulingWait
                    if let eventRun, let eventRegistry {
                        try? await eventRegistry.recordTaskSchedulingWait(
                            taskSchedulingWait, task: task.id, in: eventRun)
                    }
                    executed.append(task.id)
                    // Read out of the run's mutable resolution before the
                    // concurrent task captures it.
                    let recordedComponents =
                        resolvedIdentityComponents[task.id]
                        ?? plannedIdentityComponents[task.id]

                    group.addTask { [execution = assessedExecution, recordedComponents] in
                        let taskStart = ContinuousClock().now
                        do {
                            if let attribution = execution.swiftBuildAttribution {
                                do {
                                    let observations = try await self.executePlannedTask(
                                        execution.task,
                                        plan: execution.plan,
                                        identityComponents: recordedComponents,
                                        stateRoot: stateRoot,
                                        stateStore: taskStateStore,
                                        eventRun: eventRun,
                                        eventRegistry: eventRegistry,
                                        options: options,
                                        recordsActiveArtifact: false)
                                    return .succeeded(
                                        ScheduledTaskResult(
                                            scheduledTask: execution.scheduledTask,
                                            task: execution.task.id,
                                            durationNanoseconds: elapsedNanoseconds(
                                                since: taskStart),
                                            observations: observations))
                                } catch is CancellationError {
                                    // A build the run stopped is not a build
                                    // failure, and attributing it as one lets an
                                    // interrupted run report a compiler error it
                                    // never saw.
                                    throw CancellationError()
                                } catch {
                                    if let failure = error as? ExecutionFailure {
                                        throw failure
                                    }
                                    throw RuntimeFailure.swiftBuildFailed(
                                        attribution: attribution,
                                        reason: String(describing: error))
                                }
                            } else {
                                let observations = try await self.executePlannedTask(
                                    execution.task,
                                    plan: execution.plan,
                                    identityComponents: recordedComponents,
                                    stateRoot: stateRoot,
                                    stateStore: taskStateStore,
                                    eventRun: eventRun,
                                    eventRegistry: eventRegistry,
                                    options: options,
                                    recordsActiveArtifact: execution.recordsActiveArtifact)
                                return .succeeded(
                                    ScheduledTaskResult(
                                        scheduledTask: execution.scheduledTask,
                                        task: execution.task.id,
                                        durationNanoseconds: elapsedNanoseconds(
                                            since: taskStart),
                                        observations: observations))
                            }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            let failure =
                                (error as? ExecutionFailure)
                                ?? ExecutionFailure(
                                    task: execution.task.id,
                                    reason: String(describing: error))
                            return .failed(
                                execution.scheduledTask,
                                failure.addingContext(task: execution.task.id))
                        }
                    }
                }

                if pendingBuilds.isEmpty && pendingTasks.isEmpty && running.isEmpty { break }
                guard !running.isEmpty else {
                    let blocked =
                        pendingBuilds.map {
                            swiftBuilds[$0].task.id.rawValue
                        }
                        + pendingTasks.map {
                            ordered[$0].id.rawValue
                        }
                    throw RuntimeFailure.unschedulableTaskPlan(blocked.sorted())
                }
                guard let outcome = try await group.next() else {
                    preconditionFailure("task group ended with scheduled tasks still running")
                }
                let finished: ScheduledTaskResult
                switch outcome {
                case .succeeded(let result):
                    finished = result
                case .failed(let failedTask, let failure):
                    running.removeValue(forKey: failedTask)
                    runningClaims.removeValue(forKey: failedTask)
                    let failedID = scheduledTaskID(
                        failedTask, swiftBuilds: swiftBuilds, declaredTasks: ordered)
                    failures.append(failure)
                    causes[failedID] = [failedID]
                    // Whatever depends on the failure, directly or through
                    // other blocked work, leaves the pending set.
                    // A task already blocked by an earlier failure learns of
                    // this one too, so each names every failure upstream of it.
                    var changed = true
                    var updated = Set<TaskID>()
                    while changed {
                        changed = false
                        pendingBuilds.removeAll { index in
                            let id = swiftBuilds[index].task.id
                            let dependencies = buildPrerequisites[id, default: []]
                            guard dependencies.contains(where: { causes[$0] != nil })
                            else { return false }
                            blockedDependencies[id] = dependencies
                            causes[id] = []
                            return true
                        }
                        pendingTasks.removeAll { index in
                            let task = ordered[index]
                            let dependencies = Set(task.executionDependencies)
                                .union(buildsByOwner[task.id, default: []])
                            guard dependencies.contains(where: { causes[$0] != nil })
                            else { return false }
                            blockedDependencies[task.id] = dependencies
                            causes[task.id] = []
                            return true
                        }
                        for (id, dependencies) in blockedDependencies {
                            let blockers = dependencies.reduce(into: Set<TaskID>()) {
                                $0.formUnion(causes[$1] ?? [])
                            }
                            if blockers != causes[id] {
                                causes[id] = blockers
                                updated.insert(id)
                                changed = true
                            }
                        }
                    }
                    for id in updated.sorted(by: { $0.rawValue < $1.rawValue }) {
                        let named = causes[id, default: []].sorted { $0.rawValue < $1.rawValue }
                        blocked[id] = named
                        if let eventRun, let eventRegistry {
                            try await eventRegistry.record(
                                .task(.blocked(task: id, by: named)), in: eventRun)
                        }
                    }
                    continue
                }
                let finishedTask = finished.scheduledTask
                running.removeValue(forKey: finishedTask)
                runningClaims.removeValue(forKey: finishedTask)
                let taskID: TaskID
                let criticalDependencies: Set<TaskID>
                switch finishedTask {
                case .swiftBuild(let index):
                    taskID = swiftBuilds[index].task.id
                    criticalDependencies = buildPrerequisites[taskID, default: []]
                    completed.insert(taskID)
                case .declared(let index):
                    let task = ordered[index]
                    taskID = task.id
                    criticalDependencies = Set(task.executionDependencies).union(
                        buildsByOwner[task.id, default: []])
                    completed.insert(task.id)
                }
                let dependencyPath =
                    criticalDependencies.compactMap {
                        criticalPathByTask[$0]
                    }.max() ?? 0
                criticalPathByTask[taskID] = dependencyPath &+ finished.durationNanoseconds
                taskTimings.append(
                    TaskExecutionTiming(
                        task: taskID,
                        durationNanoseconds: finished.durationNanoseconds,
                        schedulingWaitNanoseconds: schedulingWaitByTask[taskID, default: 0]))
                for (index, observation) in finished.observations.containerExecutions.enumerated() {
                    guard let timings = observation.timings else { continue }
                    containerExecutionTimings.append(
                        TaskContainerExecutionTiming(
                            task: finished.task,
                            executionIndex: index,
                            timings: timings))
                }
            }
        }

        let executionDuration = elapsedNanoseconds(since: executionStart)
        try artifactInputs.persistDigestIndex()
        let actualSwiftPMInvocations = executed.filter { task in
            swiftBuildPlans.contains { $0.task == task }
        }.count
        let criticalPathDuration = criticalPathByTask.values.max() ?? 0
        if let eventRun, let eventRegistry {
            try await eventRegistry.recordExecutionDuration(
                executionDuration,
                in: eventRun)
            try await eventRegistry.recordPlanningMetrics(
                selectedInputHashingDurationNanoseconds: selectedInputHashingDurationNanoseconds,
                swiftPMInvocationCount: actualSwiftPMInvocations, in: eventRun)
            try await eventRegistry.recordExecutionMetrics(
                criticalPathDurationNanoseconds: criticalPathDuration,
                schedulingWaitDurationNanoseconds: schedulingWaitDuration,
                in: eventRun)
        }
        // The run went as far as the failures let it; it ends with all of them.
        if !failures.isEmpty {
            throw RunFailure(failures: failures, blocked: blocked)
        }
        return TaskExecutionReport(
            plan: swiftBuildPlans + plan,
            executed: executed,
            taskTimings: taskTimings,
            containerExecutionTimings: containerExecutionTimings,
            planningDurationNanoseconds: planningDurationNanoseconds,
            selectedInputHashingDurationNanoseconds:
                selectedInputHashingDurationNanoseconds,
            swiftPMInvocationCount: actualSwiftPMInvocations,
            executionDurationNanoseconds: executionDuration,
            criticalPathDurationNanoseconds: criticalPathDuration,
            schedulingWaitDurationNanoseconds: schedulingWaitDuration)
    }

    /// Imports the task's product when a trusted one exists for its identity,
    /// and otherwise executes it and publishes what it produced. A task the
    /// other build role executes is only ever fetched.
    private func executeOrFetch(
        _ task: TaskDeclaration,
        plan: TaskPlanEntry,
        options: TaskExecutionOptions
    ) async throws -> TaskExecutionObservations {
        if let store = options.productStore, !plan.isForced,
            try await store.fetch(
                task, identity: plan.identity, placement: options.productPlacement)
        {
            return TaskExecutionObservations()
        }
        if let role = plan.foreignRole {
            throw ExecutionFailure(
                task: task.id,
                logPath: nil,
                reason:
                    "the \(role.rawValue) build role executes this task, and no trusted "
                    + "product exists for identity \(plan.identity); "
                    + "protected-main CI publishes it once that role builds this revision")
        }
        let observations = try await perform(
            task,
            stage: task.id,
            options: options)
        if let store = options.productStore {
            try TaskOutputValidator(fileSystem: actionFileSystem()).validate(task)
            try await store.publish(
                task, identity: plan.identity, placement: options.productPlacement)
        }
        return observations
    }

    private func executePlannedTask(
        _ task: TaskDeclaration,
        plan: TaskPlanEntry,
        identityComponents: [UInt8]?,
        stateRoot: FilePath,
        stateStore: TaskStateStore,
        eventRun: RunHandle?,
        eventRegistry: RunRegistry?,
        options: TaskExecutionOptions,
        recordsActiveArtifact: Bool
    ) async throws -> TaskExecutionObservations {
        let taskStart = ContinuousClock().now
        let heldLocks = try await acquireTaskLocks(
            task.locks + persistentWorkspaceLocks(for: task, stateRoot: stateRoot),
            stateRoot: stateRoot,
            run: eventRun,
            registry: eventRegistry,
            task: task.id,
            purpose: "task",
            cancellation: cancellation)
        defer { withExtendedLifetime(heldLocks) {} }
        if let eventRun, let eventRegistry {
            try await eventRegistry.record(
                .task(.started(task.id)),
                in: eventRun)
        }
        do {
            let observations = try await executeOrFetch(task, plan: plan, options: options)
            try TaskOutputValidator(fileSystem: actionFileSystem()).validate(task)
            try stateStore.persist(
                TaskStateRecord(
                    task: task.id,
                    identity: plan.identity,
                    outputs: task.outputs.map { $0.path.string },
                    completedAt: ISO8601DateFormatter().string(from: Date()),
                    identityComponents: identityComponents,
                    discoveredInputs: try digestDiscoveredInputs(observations)))
            if let eventRun, let eventRegistry {
                try await eventRegistry.recordTaskDuration(
                    elapsedNanoseconds(since: taskStart),
                    task: task.id,
                    in: eventRun)
                try await eventRegistry.recordTaskOutcome(
                    .executed,
                    task: task.id,
                    in: eventRun)
                try await eventRegistry.recordTaskObservations(
                    observations,
                    task: task.id,
                    in: eventRun)
                if recordsActiveArtifact, task.recordsActiveArtifact {
                    try await eventRegistry.recordActiveArtifact(
                        plan.identity,
                        name: task.component.rawValue,
                        in: eventRun)
                }
                try await eventRegistry.record(
                    .task(.succeeded(task.id)),
                    in: eventRun)
            }
            return observations
        } catch {
            let logPath: String?
            if let eventRegistry, let eventRun {
                logPath = await eventRegistry.stageLogPath(
                    for: task.id,
                    in: eventRun
                ).string
            } else {
                logPath = nil
            }
            let failure =
                if let structured = error as? ExecutionFailure {
                    structured.addingContext(task: task.id, logPath: logPath)
                } else {
                    ExecutionFailure(
                        task: task.id,
                        logPath: logPath,
                        reason: String(describing: error))
                }
            // Work the run stopped was never judged on its merits, and the
            // error it surfaces does not say so. Shutting a task group down
            // reaches a running container as whatever tearing it down
            // produces -- a removed container reports `not found` -- so the
            // error's type distinguishes only the few paths that raise
            // `CancellationError` themselves. Deciding on it alone reports one
            // failing task as several, including tasks whose own stage log
            // records them passing before the teardown reached them. What the
            // task was asked to do decides it instead: a cancelled task, or one
            // running while the runtime is shutting down, was stopped.
            let stopped =
                if error is CancellationError || Task.isCancelled {
                    true
                } else {
                    await cancellation.wasInterrupted()
                }
            if let eventRun, let eventRegistry {
                try? await eventRegistry.recordTaskDuration(
                    elapsedNanoseconds(since: taskStart),
                    task: task.id,
                    in: eventRun)
                if stopped {
                    try? await eventRegistry.record(
                        .task(.cancelled(task.id)),
                        in: eventRun)
                } else {
                    try? await eventRegistry.record(
                        .task(.failed(task: task.id, failure: failure)),
                        in: eventRun)
                }
            }
            // What escapes has to agree with what was recorded, or the run
            // names a task as its cause that its own state says was stopped.
            if stopped { throw CancellationError() }
            throw failure
        }
    }

    private func perform(
        _ task: TaskDeclaration,
        stage: TaskID,
        options _: TaskExecutionOptions
    ) async throws -> TaskExecutionObservations {
        guard let action = task.action else { return TaskExecutionObservations() }
        return try await execute(action, stage: stage)
    }
}

private func rendered(_ command: CommandSpec) -> String {
    let executable =
        switch command.executable {
        case .named(let name): name
        case .operationalNamed(let name): name
        case .path(let path): path.string
        case .artifact(let reference): reference.path.string
        case .taskOutput(let path): path.string
        }
    return ([executable] + command.arguments).map { argument in
        if argument.isEmpty { return "''" }
        if argument.allSatisfy({ $0.isLetter || $0.isNumber || "-._/:=+".contains($0) }) {
            return argument
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }.joined(separator: " ")
}

public enum RuntimeFailure: Error, CustomStringConvertible, Sendable {
    case invalidOutput(String)
    case outputLimitExceeded(Int)
    case outputSilenceExceeded(Duration)
    case swiftBuildFailed(attribution: String, reason: String)
    case unschedulableTaskPlan([String])
    case noBuildSandbox

    public var description: String {
        switch self {
        case .invalidOutput(let path): "task produced an invalid output at \(path)"
        case .outputLimitExceeded(let limit): "captured output exceeded \(limit) bytes"
        case .outputSilenceExceeded(let bound):
            "task wrote nothing for \(bound) and was stopped; its output is in "
                + "the stage log up to the point it went quiet"
        case .swiftBuildFailed(let attribution, let reason):
            "Swift package build failed for \(attribution): \(reason)"
        case .unschedulableTaskPlan(let tasks):
            "task plan has unsatisfied synthesized-build dependencies: "
                + tasks.joined(separator: ", ")
        case .noBuildSandbox:
            "a native Linux action runs only in the Linux role's build sandbox, "
                + "and this runtime has none"
        }
    }
}

private func persistentWorkspaceLocks(
    for task: TaskDeclaration,
    stateRoot: FilePath
) -> [TaskLock] {
    return (task.action?.requirements.persistentWorkspaceEffects ?? []).map { effect in
        .persistentWorkspace(effect.workspace.identity, stateRoot: stateRoot)
    }
}

extension TaskLock {
    public static func persistentWorkspace(
        _ identity: PersistentWorkspaceIdentity,
        stateRoot: FilePath
    ) -> TaskLock {
        let digest = ArtifactHasher.digest(
            bytes: Array(identity.schedulingKey.utf8))
        return .shared(
            stateRoot.removingLastComponent().appending("locks").appending(
                "persistent-workspace-\(digest.hexadecimal.prefix(24)).lock"))
    }
}

private func safeLockName(_ value: String) -> String {
    value.map {
        $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-"
    }.reduce(into: "") { $0.append($1) }
}

/// What a catalog-stage action did to make its outputs current.
public enum CatalogStageOutcome: Hashable, Sendable {
    /// The recorded result matched the identity and every discovered input.
    case reused
    case executed
}

extension ColliderRuntime {
    /// Make one action's outputs current while the catalog is being built.
    ///
    /// The catalog cannot be planned until some of what it describes is known,
    /// and finding that out is work like any other: it has an identity, it
    /// can be reused, and it takes time a run should account for. This runs
    /// it through the same action execution, identity encoding, and persisted
    /// task state the planned graph uses, and reports it with the same task
    /// events under a host phase of the same name. It runs whether or not the
    /// command is a dry run, because a dry run plans too.
    ///
    /// It takes no execution admission. A lock in the store it records into
    /// serializes concurrent materialization of one task, and a caller that
    /// waited on it finds the record the holder wrote and reuses it.
    @discardableResult
    public func materializeCatalogStage<Action: ColliderAction>(
        _ action: Action,
        task: TaskID,
        stateRoot: FilePath,
        identityPathMap: IdentityPathMap = .empty,
        run: RunHandle?,
        registry: RunRegistry?
    ) async throws -> CatalogStageOutcome {
        let erased = try AnyColliderAction(action)
        var encoder = IdentityEncoder()
        encoder.append("catalog-stage")
        encoder.append(erased.kind.rawValue)
        encoder.append(bytes: erased.identity(using: identityPathMap))
        let identity = ArtifactHasher.digest(bytes: encoder.bytes)
        let phases = HostPhaseRecorder(registry: registry, run: run)
        let phase = try await phases.begin(task.rawValue)
        do {
            let outcome = try await materializeCatalogStage(
                erased,
                task: task,
                identity: identity,
                identityComponents: encoder.bytes,
                stateRoot: stateRoot,
                run: run,
                registry: registry)
            try await phases.finish(phase)
            return outcome
        } catch {
            try? await phases.fail(phase)
            throw error
        }
    }

    private func materializeCatalogStage(
        _ erased: AnyColliderAction,
        task: TaskID,
        identity: ArtifactDigest,
        identityComponents: [UInt8],
        stateRoot: FilePath,
        run: RunHandle?,
        registry: RunRegistry?
    ) async throws -> CatalogStageOutcome {
        try FileManager.default.createDirectory(
            atPath: stateRoot.string,
            withIntermediateDirectories: true)
        let held = try await acquireTaskLocks(
            [.checkout("catalog-stage-" + task.rawValue)],
            stateRoot: stateRoot,
            run: run,
            registry: registry,
            task: task,
            purpose: "catalog stage",
            cancellation: cancellation)
        defer { withExtendedLifetime(held) {} }
        let store = TaskStateStore(root: stateRoot)
        if case .record(let prior) = store.lookup(task),
            prior.identity == identity,
            prior.discoveredInputsAreCurrent(digest: ArtifactHasher.digest(file:)),
            (try? erased.validateOutputs(using: actionFileSystem())) != nil
        {
            if let run, let registry {
                try await registry.record(
                    .task(
                        .skipped(
                            task: task,
                            explanation:
                                "identity, discovered inputs, and outputs are current")),
                    in: run)
            }
            return .reused
        }
        if let run, let registry {
            try await registry.record(.task(.started(task)), in: run)
        }
        do {
            let observations = try await execute(erased, stage: task)
            try erased.validateOutputs(using: actionFileSystem())
            try store.persist(
                TaskStateRecord(
                    task: task,
                    identity: identity,
                    outputs: [],
                    completedAt: ISO8601DateFormatter().string(from: Date()),
                    identityComponents: identityComponents,
                    discoveredInputs: try digestDiscoveredInputs(observations)))
            if let run, let registry {
                try await registry.record(.task(.succeeded(task)), in: run)
            }
            return .executed
        } catch {
            if let run, let registry {
                let failure = ExecutionFailure(
                    task: task,
                    logPath: await registry.stageLogPath(for: task, in: run).string,
                    reason: String(describing: error))
                try? await registry.record(
                    .task(.failed(task: task, failure: failure)),
                    in: run)
                throw failure
            }
            throw error
        }
    }
}

/// The digest of every discovered input, once each, in path order.
///
/// A path the action reported and that cannot be read now fails the task:
/// the action said its result depends on that file, and a record that cannot
/// say what the file was could never be checked against it later.
private func digestDiscoveredInputs(
    _ observations: TaskExecutionObservations
) throws -> [DiscoveredInputRecord] {
    try Set(observations.discoveredInputs).sorted().map { path in
        DiscoveredInputRecord(
            path: path,
            digest: try ArtifactHasher.digest(file: FilePath(path)))
    }
}

private func acquireTaskLocks(
    _ locks: [TaskLock],
    stateRoot: FilePath,
    run: RunHandle?,
    registry: RunRegistry?,
    task: TaskID? = nil,
    purpose: String,
    cancellation: RuntimeCancellation
) async throws -> [ColliderFileLock] {
    let locksRoot = stateRoot.removingLastComponent().appending("locks")
    var held: [ColliderFileLock] = []
    for lock in locks.sorted(by: lockOrdering) {
        let path: FilePath
        let detail: String
        switch lock {
        case .checkout(let name):
            path = locksRoot.appending(safeLockName(name) + ".lock")
            detail = "checkout mutation \(name)"
        case .shared(let sharedPath):
            path = sharedPath
            detail = "shared mutation"
        }
        held.append(
            try await acquireColliderFileLock(
                path: path,
                purpose: "\(purpose) \(detail)",
                resource: detail,
                run: run,
                registry: registry,
                task: task,
                cancellation: cancellation))
    }
    return held
}

private func lockOrdering(_ lhs: TaskLock, _ rhs: TaskLock) -> Bool {
    func key(_ lock: TaskLock) -> String {
        switch lock {
        case .checkout(let value): "checkout:\(value)"
        case .shared(let path): "shared:\(path.string)"
        }
    }
    return key(lhs) < key(rhs)
}
