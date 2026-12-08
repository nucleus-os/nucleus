import ColliderCore
import SystemPackage

public struct ColliderPlanner {
    public init() {}

    public func selectedTasks(
        in catalog: ComponentCatalog,
        requests: [ComponentEntrypointRequest]
    ) throws -> [TaskID] {
        try ComponentCatalogIndex(catalog).roots(for: requests)
    }

    public func plan(
        catalog: ComponentCatalog,
        requests: [ComponentEntrypointRequest],
        rebuildSelected: Bool,
        lowerings: [any TaskPlanLowering],
        services: TaskPlanningServices
    ) async throws -> ExecutionPlan {
        var session = try ColliderPlanningSession(
            catalog: catalog,
            services: services)
        return try await session.plan(
            requests: requests,
            rebuildSelected: rebuildSelected,
            lowerings: lowerings)
    }

    public func plan(
        graph: TaskGraph,
        selected: [TaskID],
        rebuildSelected: Bool,
        lowerings: [any TaskPlanLowering],
        services: TaskPlanningServices
    ) async throws -> ExecutionPlan {
        var identityCache: [TaskID: TaskIdentitySnapshot] = [:]
        return try await plan(
            graph: graph,
            selected: selected,
            rebuildSelected: rebuildSelected,
            lowerings: lowerings,
            services: services,
            identityCache: &identityCache,
            validateGraph: true)
    }

    func plan(
        graph: TaskGraph,
        selected: [TaskID],
        rebuildSelected: Bool,
        lowerings: [any TaskPlanLowering],
        services: TaskPlanningServices,
        identityCache: inout [TaskID: TaskIdentitySnapshot],
        validateGraph: Bool
    ) async throws -> ExecutionPlan {
        if validateGraph { try validateCompleteGraph(graph.declarations) }
        let (ordered, foreignTasks) = try retainedForThisRole(
            try graph.orderedTasks(selecting: selected),
            context: services.executorContext,
            otherRoleIdentities: services.otherRoleIdentities,
            partition: services.partition)
        let explicitlySelected = Set(selected)
        let identityBuilder = TaskIdentityBuilder()
        let normalization = NormalizationCache()
        var identities: [TaskID: ArtifactDigest] = [:]
        var current: [TaskID: Bool] = [:]
        var entries: [TaskPlanEntry] = []
        var identityComponents: [TaskID: [UInt8]] = [:]

        for task in ordered {
            if let role = foreignTasks[task.id] {
                guard let identity = services.otherRoleIdentities?[task.id] else {
                    throw ColliderPlanningFailure.missingOtherRoleIdentity(
                        task: task.id, role: role)
                }
                identities[task.id] = identity
                current[task.id] = false
                entries.append(
                    TaskPlanEntry(
                        task: task.id, identity: identity, isClean: false,
                        explanation: "the \(role.rawValue) build role publishes this task",
                        coordinates: nil, foreignRole: role))
                continue
            }
            var snapshot: TaskIdentitySnapshot
            if let cached = identityCache[task.id] {
                snapshot = cached
                services.observeIdentity?(task.id, .assessment, cached.bytes)
            } else {
                snapshot = try await identityBuilder.build(
                    of: task,
                    services: services)
                identityCache[task.id] = snapshot
            }
            // A lowering that changes what the task executes, such as a test
            // filter, changes what the task is: a filtered pass must never
            // stand in for an unfiltered one.
            let additions = lowerings.flatMap { $0.identityAdditions(for: task) }
            if !additions.isEmpty {
                var encoder = IdentityEncoder()
                encoder.append(bytes: snapshot.bytes)
                encoder.appendSequence(additions) { $0.append($1) }
                snapshot = TaskIdentitySnapshot(
                    digest: .sha256(encoder.bytes), bytes: encoder.bytes)
            }
            let recipeIdentity = snapshot.digest
            identityComponents[task.id] = snapshot.bytes
            let deferred = task.dependencies.contains { current[$0] != true }
            let resolution =
                try deferred
                ? nil
                : TaskArtifactIdentity.resolve(
                    recipe: recipeIdentity, task: task,
                    dependencyIdentity: { identities[$0]! }, digest: services.digestArtifact)
            let identity = resolution?.digest ?? recipeIdentity
            // Overwrites the recipe encoding recorded above wherever consumed
            // content resolved on top of it. A task that reruns because an
            // artifact it consumes changed cannot say which from the recipe,
            // which is the encoding that did not change.
            if let resolved = resolution?.components {
                identityComponents[task.id] = resolved
            }
            identities[task.id] = identity
            let forced =
                rebuildSelected && explicitlySelected.contains(task.id)
                || task.assessmentPolicy == .always
            let assessment =
                rebuildSelected && explicitlySelected.contains(task.id)
                ? TaskAssessment(
                    isClean: false,
                    explanation: "rebuild requested for selected task")
                : deferred
                    ? TaskAssessment(
                        isClean: false, explanation: "awaiting consumed artifact content")
                    : assessment(
                        of: task,
                        identity: identity,
                        components: snapshot.bytes,
                        services: services)
            current[task.id] = assessment.isClean
            let (coordinates, foreignRole) = try placement(
                for: task.action,
                context: services.executorContext)
            let lane = task.action?.requirements.lane ?? .lightweight
            let workload = TaskDurationWorkload(
                task: task.id,
                lane: lane,
                coordinates: coordinates,
                mode: task.durationEstimationMode)
            entries.append(
                TaskPlanEntry(
                    task: task.id,
                    identity: identity,
                    isClean: assessment.isClean,
                    explanation: assessment.explanation,
                    coordinates: coordinates,
                    lane: lane,
                    claims: normalizedClaims(for: task, normalizing: normalization),
                    durationWorkload: workload,
                    durationEstimate: services.durationEstimate(workload).map {
                        TaskDurationEstimate(
                            workload: workload,
                            durationNanoseconds: $0)
                    }, recipeIdentity: recipeIdentity, isDeferred: deferred, isForced: forced,
                    foreignRole: foreignRole))
        }

        let assessed = zip(ordered, entries).filter { foreignTasks[$0.0.id] == nil }.map {
            AssessedTaskDeclaration(
                task: $0.0,
                isClean: $0.1.isClean)
        }
        let lowered = try lowerings.flatMap { try $0.lower(assessed) }
        // A lowered task is created after every logical identity has been
        // encoded, so planning never observed one. Reporting them here is what
        // lets a name that only lowering produces be explained at all, and the
        // SwiftPM context directories are named for exactly these digests.
        for entry in lowered where !entry.identityBytes.isEmpty {
            services.observeIdentity?(entry.task.id, .name, entry.identityBytes)
            identityComponents[entry.task.id] = entry.identityBytes
        }
        _ = try TaskGraph(ordered + lowered.map(\.task))
        let loweredOwners = Set(lowered.flatMap(\.logicalOwners))
        let missingLowering = assessed.compactMap { assessed -> TaskID? in
            guard !assessed.isClean,
                !assessed.task.swiftProducts.isEmpty || !assessed.task.swiftTests.isEmpty,
                !loweredOwners.contains(assessed.task.id)
            else { return nil }
            return assessed.task.id
        }.sorted { $0.rawValue < $1.rawValue }
        guard missingLowering.isEmpty else {
            throw ColliderPlanningFailure.unloweredLogicalRequirements(missingLowering)
        }

        // Identity resolution suspends where a task names a source checkout,
        // so the lowered entries are built in order rather than mapped.
        var loweredEntries: [TaskPlanEntry] = []
        for lowered in lowered {
            let snapshot = try await identityBuilder.build(
                of: lowered.task,
                services: services)
            let recipeIdentity = snapshot.digest
            // Overwrites the naming bytes recorded above. A lowering's own
            // encoding is what invents the task's name; what decides whether
            // it runs again is this, and a record that kept the other would
            // compare two encodings that never had to agree.
            identityComponents[lowered.task.id] = snapshot.bytes
            let deferred = lowered.task.dependencies.contains { current[$0] != true }
            let resolution =
                try deferred
                ? nil
                : TaskArtifactIdentity.resolve(
                    recipe: recipeIdentity, task: lowered.task,
                    dependencyIdentity: { identities[$0]! }, digest: services.digestArtifact)
            let identity = resolution?.digest ?? recipeIdentity
            if let resolved = resolution?.components {
                identityComponents[lowered.task.id] = resolved
            }
            identities[lowered.task.id] = identity
            let rebuildRequested =
                rebuildSelected && !explicitlySelected.isDisjoint(with: lowered.logicalOwners)
            let forced = lowered.task.assessmentPolicy == .always || rebuildRequested
            let assessment =
                forced
                // Both causes read as one sentence otherwise, and a plan whose
                // whole purpose is to say what will run again should not make
                // a task declared to run every time look like a rebuild
                // something asked for.
                ? TaskAssessment(
                    isClean: false,
                    explanation: rebuildRequested
                        ? "rebuild requested for selected task"
                        : "task is declared to run every time")
                : deferred
                    ? TaskAssessment(
                        isClean: false, explanation: "awaiting consumed artifact content")
                    : assessment(
                        of: lowered.task,
                        identity: identity,
                        components: snapshot.bytes,
                        services: services)
            current[lowered.task.id] = assessment.isClean
            let (coordinates, foreignRole) = try placement(
                for: lowered.task.action,
                context: services.executorContext)
            let lane = lowered.task.action?.requirements.lane ?? .lightweight
            let workload = TaskDurationWorkload(
                task: lowered.task.id,
                lane: lane,
                coordinates: coordinates,
                mode: lowered.task.durationEstimationMode)
            loweredEntries.append(
                TaskPlanEntry(
                    task: lowered.task.id,
                    identity: identity,
                    isClean: assessment.isClean,
                    explanation: assessment.explanation,
                    coordinates: coordinates,
                    lane: lane,
                    claims: normalizedClaims(for: lowered.task, normalizing: normalization),
                    logicalOwners: lowered.logicalOwners.sorted {
                        $0.rawValue < $1.rawValue
                    },
                    attribution: lowered.attribution,
                    durationWorkload: workload,
                    durationEstimate: services.durationEstimate(workload).map {
                        TaskDurationEstimate(
                            workload: workload,
                            durationNanoseconds: $0)
                    },
                    identityComponents: lowered.identityBytes.isEmpty
                        ? nil : lowered.identityBytes,
                    recipeIdentity: recipeIdentity, isDeferred: deferred,
                    isForced: forced, foreignRole: foreignRole))
        }
        let retained = Self.retainedForThisRole(
            declared: zip(ordered, entries).map { ($0.0, $0.1) },
            lowered: zip(lowered, loweredEntries).map { ($0.0, $0.1) })
        return ExecutionPlan(
            declaredTasks: retained.declared.map(\.0),
            declaredEntries: retained.declared.map(\.1),
            loweredTasks: retained.lowered.map(\.0),
            loweredEntries: retained.lowered.map(\.1),
            identityComponents: identityComponents)
    }

    /// The declared tasks this role plans, decided by placement before any
    /// identity is computed.
    ///
    /// A task of the other role enters only where a task here consumes it,
    /// and its own dependencies never do: it is fetched by the identity the
    /// other role's index names, not hashed. Without an index this is a role
    /// job, and every task that reaches the other role leaves for the
    /// cross-role stage; with one, this is that stage and runs only those.
    private func retainedForThisRole(
        _ ordered: [TaskDeclaration],
        context: BuildExecutorContext,
        otherRoleIdentities: [TaskID: ArtifactDigest]?,
        partition: RolePartition?
    ) throws -> (tasks: [TaskDeclaration], foreign: [TaskID: BuildRole]) {
        var foreign: [TaskID: BuildRole] = [:]
        var dependencies: [TaskID: [TaskID]] = [:]
        for task in ordered {
            dependencies[task.id] = task.executionDependencies
            if let role = try foreignRole(of: task, context: context) {
                foreign[task.id] = role
            }
        }
        // `ordered` is topological, so a consumer follows what it consumes.
        var reachesForeign: Set<TaskID> = []
        for task in ordered where foreign[task.id] == nil {
            if task.dependencies.contains(where: {
                foreign[$0] != nil || reachesForeign.contains($0)
            }) {
                reachesForeign.insert(task.id)
            }
        }
        let roots = ordered.filter {
            foreign[$0.id] == nil
                && (otherRoleIdentities == nil
                    ? !reachesForeign.contains($0.id) : reachesForeign.contains($0.id))
        }
        func closure(of roots: some Sequence<TaskID>) -> Set<TaskID> {
            var needed = Set(roots)
            var pending = Array(needed)
            while let next = pending.popLast() {
                guard foreign[next] == nil else { continue }
                for dependency in dependencies[next] ?? []
                where needed.insert(dependency).inserted {
                    pending.append(dependency)
                }
            }
            return needed
        }
        var needed = closure(of: roots.map(\.id))
        if let partition, otherRoleIdentities == nil {
            needed = Self.partitioned(
                needed, of: ordered, foreign: foreign, partition: partition,
                closure: closure(of:))
        }
        return (
            ordered.compactMap {
                guard needed.contains($0.id) else { return nil }
                return foreign[$0.id] == nil ? $0 : $0.fetchedFromOtherRole()
            },
            foreign.filter { needed.contains($0.key) }
        )
    }

    /// A role's leaves are the tasks nothing else in it consumes, which is
    /// where its tests are. The dependencies part is everything the leaves
    /// consume; a shard is its round-robin share of the leaves, in task order,
    /// with the closure it needs, which it fetches once the dependencies part
    /// has published it.
    private static func partitioned(
        _ needed: Set<TaskID>,
        of ordered: [TaskDeclaration],
        foreign: [TaskID: BuildRole],
        partition: RolePartition,
        closure: (Set<TaskID>) -> Set<TaskID>
    ) -> Set<TaskID> {
        var consumed: Set<TaskID> = []
        for task in ordered where needed.contains(task.id) && foreign[task.id] == nil {
            consumed.formUnion(task.executionDependencies)
        }
        let leaves = ordered.map(\.id).filter {
            needed.contains($0) && foreign[$0] == nil && !consumed.contains($0)
        }.sorted { $0.rawValue < $1.rawValue }
        switch partition {
        case .dependencies:
            return closure(Set(leaves)).subtracting(leaves)
        case .shard(let index, let count):
            let share = leaves.enumerated().filter { $0.offset % count == index - 1 }
            return closure(Set(share.map(\.element)))
        }
    }

    /// What this role's run contains: every task it executes, and every task
    /// the other role executes that one of those consumes, which it fetches.
    /// A task of the other role that nothing here consumes is that role's
    /// job to verify, so it leaves this plan.
    static func retainedForThisRole(
        declared: [(TaskDeclaration, TaskPlanEntry)],
        lowered: [(LoweredExecutionTask, TaskPlanEntry)]
    ) -> (
        declared: [(TaskDeclaration, TaskPlanEntry)],
        lowered: [(LoweredExecutionTask, TaskPlanEntry)]
    ) {
        var edges: [TaskID: [TaskID]] = [:]
        var foreign: Set<TaskID> = []
        for (task, entry) in declared {
            edges[task.id] = task.dependencies
            if entry.foreignRole != nil { foreign.insert(task.id) }
        }
        for (task, entry) in lowered {
            edges[task.task.id] = task.task.dependencies + Array(task.prerequisites)
            if entry.foreignRole != nil { foreign.insert(task.task.id) }
        }
        var needed: Set<TaskID> = Set(edges.keys).subtracting(foreign)
        var pending = Array(needed)
        while let next = pending.popLast() {
            for dependency in edges[next] ?? [] where needed.insert(dependency).inserted {
                pending.append(dependency)
            }
        }
        return (
            declared.filter { needed.contains($0.0.id) },
            lowered.filter { needed.contains($0.0.task.id) }
        )
    }

    private func assessment(
        of task: TaskDeclaration,
        identity: ArtifactDigest,
        components: [UInt8],
        services: TaskPlanningServices
    ) -> TaskAssessment {
        if task.assessmentPolicy == .always {
            return TaskAssessment(
                isClean: false,
                explanation: "task is declared to run every time")
        }
        let record: TaskStateRecord
        switch services.taskState(task.id) {
        case .missing:
            return TaskAssessment(isClean: false, explanation: "no prior task state")
        case .corrupt:
            return TaskAssessment(isClean: false, explanation: "prior task state is corrupt")
        case .record(let value):
            record = value
        }
        guard record.identity == identity else {
            // Signalled even where the record kept no components, because a
            // task that diverges and cannot say why is the answer to a
            // different question than one that never diverged at all.
            services.observeIdentityDivergence?(
                task.id,
                record.identityComponents.map(Array.init) ?? [],
                components)
            return TaskAssessment(
                isClean: false,
                explanation:
                    "input identity changed (recorded \(record.identity), planned \(identity))")
        }
        guard record.discoveredInputsAreCurrent(digest: services.digestFile) else {
            return TaskAssessment(
                isClean: false,
                explanation: "a file the task read when it last ran has changed")
        }
        do {
            try services.validateOutputs(task)
            return TaskAssessment(
                isClean: true,
                explanation: "identity and outputs are valid")
        } catch Errno.permissionDenied {
            // The inputs agreed and the outputs could not be read. Part of what
            // a build produces is legible only to the identity that executes --
            // local-development signing keys among it -- so an account that
            // inspects without ever executing reaches this on outputs it was
            // never meant to open.
            //
            // Calling that a failed validation describes a result that went
            // bad, and sends whoever is comparing two accounts' plans looking
            // for an input that differs between them. Nothing about the task
            // differs; the reader does.
            return TaskAssessment(
                isClean: false,
                explanation:
                    "outputs are not readable by this account; the identity that executes owns them"
            )
        } catch {
            return TaskAssessment(
                isClean: false,
                explanation: "output validation failed: \(error)")
        }
    }

    /// The other role that executes a task, or nil when this role does. A
    /// task without an action, such as a lane of Swift package builds or
    /// tests, runs where its Swift requirements build; one with neither
    /// belongs to every role.
    private func foreignRole(
        of task: TaskDeclaration,
        context: BuildExecutorContext
    ) throws -> BuildRole? {
        let execution: ExecutionPlatform
        let artifact: ArtifactTarget?
        if let action = task.action {
            execution = action.requirements.executionPlatform ?? context.host
            artifact = action.requirements.artifactTarget
        } else if let invocation =
            (task.swiftProducts.map(\.invocation) + task.swiftTests.map(\.invocation)).first
        {
            execution = invocation.context.execution.platform
            artifact = invocation.context.execution.artifactTarget
        } else {
            return nil
        }
        if context.executor(for: execution) != nil {
            if let artifact, !context.role.produces(artifact) {
                throw ColliderPlanningFailure.unsupportedNativeArtifact(
                    artifact: artifact,
                    role: context.role)
            }
            return nil
        }
        guard
            let owner = BuildRole.allCases.first(where: {
                $0 != context.role && BuildExecutorContext(role: $0).executor(for: execution) != nil
            })
        else {
            throw ColliderPlanningFailure.unsupportedExecution(
                execution: execution, role: context.role)
        }
        return owner
    }

    /// Where an action executes: on this role, or on the other role whose
    /// product this one fetches.
    private func placement(
        for action: AnyColliderAction?,
        context: BuildExecutorContext
    ) throws -> (TaskExecutionCoordinates?, BuildRole?) {
        do {
            return (try executionCoordinates(for: action, context: context), nil)
        } catch ColliderPlanningFailure.unsupportedExecution(let execution, let role) {
            guard
                let owner = BuildRole.allCases.first(where: {
                    $0 != role && BuildExecutorContext(role: $0).executor(for: execution) != nil
                })
            else {
                throw ColliderPlanningFailure.unsupportedExecution(execution: execution, role: role)
            }
            return (nil, owner)
        }
    }

    private func executionCoordinates(
        for action: AnyColliderAction?,
        context: BuildExecutorContext
    ) throws -> TaskExecutionCoordinates? {
        guard let action else { return nil }
        let execution = action.requirements.executionPlatform ?? context.host
        guard let executor = context.executor(for: execution) else {
            throw ColliderPlanningFailure.unsupportedExecution(
                execution: execution,
                role: context.role)
        }
        if let artifact = action.requirements.artifactTarget, !context.role.produces(artifact) {
            throw ColliderPlanningFailure.unsupportedNativeArtifact(
                artifact: artifact,
                role: context.role)
        }
        return TaskExecutionCoordinates(
            runner: context.runner,
            execution: execution,
            backend: executor.backend,
            artifact: action.requirements.artifactTarget)
    }

    /// Lexical normalization, memoized for one plan.
    ///
    /// Claims are derived from every task's locks and effects, and the roots
    /// they name repeat heavily across a graph -- the checkout, the store, a
    /// handful of scratch roots. Normalizing is pure and its inputs are few, so
    /// a plan normalizes each distinct path once instead of once per task that
    /// mentions it.
    private final class NormalizationCache {
        private var normalized: [FilePath: String] = [:]

        func callAsFunction(_ path: FilePath) -> String {
            if let existing = normalized[path] { return existing }
            let result = path.lexicallyNormalized().string
            normalized[path] = result
            return result
        }
    }

    private func normalizedClaims(
        for task: TaskDeclaration,
        normalizing normalize: NormalizationCache
    ) -> [PlannedTaskClaim] {
        var claims: [String: PlannedTaskClaim] = [:]
        func insert(_ claim: PlannedTaskClaim) {
            let key = claim.canonicalKey
            if claims[key]?.access == .exclusive { return }
            claims[key] = claim
        }
        for lock in task.locks {
            let name =
                switch lock {
                case .checkout(let value): "checkout:\(value)"
                case .shared(let path):
                    "shared:\(normalize(path))"
                }
            insert(
                PlannedTaskClaim(
                    subject: .named(name),
                    access: .exclusive))
        }
        for effect in task.action?.requirements.effects ?? [] {
            insert(
                PlannedTaskClaim(
                    subject: .path(normalize(effect.scope.root)),
                    access: effect.access == .read ? .shared : .exclusive))
        }
        for effect in task.action?.requirements.persistentWorkspaceEffects ?? [] {
            insert(
                PlannedTaskClaim(
                    subject: .named(
                        "persistent-workspace:\(effect.workspace.identity.schedulingKey)"),
                    access: .exclusive))
        }
        return claims.values.sorted { $0.canonicalKey < $1.canonicalKey }
    }

    func validateCompleteGraph(_ tasks: [TaskDeclaration]) throws {
        var outputs = GraphOutputPathIndex()
        var outputOrdinal = 0
        for task in tasks {
            for output in task.outputs {
                if let owner = outputs.insert(
                    output.path,
                    owner: task.id,
                    ordinal: outputOrdinal)
                {
                    throw ColliderPlanningFailure.overlappingOutput(
                        first: owner,
                        second: task.id,
                        path: output.path)
                }
                outputOrdinal += 1
            }
        }

        for task in tasks {
            for input in task.inputs {
                guard let path = rawInputPath(input) else { continue }
                if let producer = outputs.firstProducer(
                    containing: path,
                    excluding: task.id)
                {
                    throw ColliderPlanningFailure.rawGeneratedOutputConsumption(
                        consumer: task.id,
                        producer: producer,
                        path: path)
                }
            }
        }

        var implementationsByKind: [ActionKind: String] = [:]
        for task in tasks {
            guard let action = task.action else { continue }
            guard action.kind.rawValue.hasPrefix(task.component.rawValue + ".") else {
                throw ColliderPlanningFailure.actionNamespaceMismatch(
                    task: task.id,
                    component: task.component,
                    kind: action.kind)
            }
            if let existing = implementationsByKind[action.kind],
                existing != action.implementationType
            {
                throw ColliderPlanningFailure.duplicateActionKind(
                    kind: action.kind,
                    first: existing,
                    second: action.implementationType)
            }
            implementationsByKind[action.kind] = action.implementationType
        }
    }

    private func rawInputPath(_ input: ArtifactInput) -> FilePath? {
        switch input {
        case .file(let path), .tree(let path), .sourceCheckout(let path):
            path
        case .sourceCheckoutClosure:
            nil
        case .tool(.taskOutput(let path)), .tool(.path(let path)):
            path
        case .tool(.artifact):
            nil
        case .value, .string, .environment, .swiftBuildContext, .tool(.named),
            .tool(.operationalNamed):
            nil
        }
    }

}

public struct ColliderPlanningSession {
    public let preparedCatalog: PreparedComponentCatalog
    private let services: TaskPlanningServices
    private var identityCache: [TaskID: TaskIdentitySnapshot] = [:]

    public init(
        catalog: ComponentCatalog,
        services: TaskPlanningServices
    ) throws {
        preparedCatalog = try PreparedComponentCatalog(catalog)
        self.services = services
    }

    public init(
        preparedCatalog: PreparedComponentCatalog,
        services: TaskPlanningServices
    ) {
        self.preparedCatalog = preparedCatalog
        self.services = services
    }

    public mutating func plan(
        requests: [ComponentEntrypointRequest],
        rebuildSelected: Bool,
        lowerings: [any TaskPlanLowering]
    ) async throws -> ExecutionPlan {
        try await ColliderPlanner().plan(
            graph: preparedCatalog.graph,
            selected: preparedCatalog.selectedTasks(for: requests),
            rebuildSelected: rebuildSelected,
            lowerings: lowerings,
            services: services,
            identityCache: &identityCache,
            validateGraph: false)
    }
}

public enum ColliderPlanningFailure: Error, CustomStringConvertible, Sendable {
    case unloweredLogicalRequirements([TaskID])
    case missingOtherRoleIdentity(task: TaskID, role: BuildRole)
    case unsupportedExecution(execution: ExecutionPlatform, role: BuildRole)
    case unsupportedNativeArtifact(artifact: ArtifactTarget, role: BuildRole)
    case duplicateActionKind(kind: ActionKind, first: String, second: String)
    case actionNamespaceMismatch(
        task: TaskID, component: ComponentID, kind: ActionKind)
    case overlappingOutput(first: TaskID, second: TaskID, path: FilePath)
    case rawGeneratedOutputConsumption(
        consumer: TaskID, producer: TaskID, path: FilePath)

    public var description: String {
        switch self {
        case .unloweredLogicalRequirements(let tasks):
            "selected logical tasks have no installed lowering: "
                + tasks.map(\.rawValue).joined(separator: ", ")
        case .missingOtherRoleIdentity(let task, let role):
            "the \(role.rawValue) build role's index names no identity for '\(task)'"
        case .unsupportedExecution(let execution, let role):
            {
                let platform =
                    "\(execution.operatingSystem.rawValue)/"
                    + execution.architecture.rawValue
                let owners = BuildRole.allCases.filter {
                    BuildExecutorContext(role: $0).executor(for: execution) != nil
                }
                guard !owners.isEmpty else {
                    return "no build role executes \(platform)"
                }
                return "\(platform) executes on the "
                    + owners.map(\.rawValue).joined(separator: " or ")
                    + " build role; this host is \(role.rawValue)"
            }()
        case .unsupportedNativeArtifact(let artifact, let role):
            "native execution on the \(role.rawValue) build role cannot produce "
                + "\(artifact.operatingSystem.rawValue)/\(artifact.architecture.rawValue)"
        case .duplicateActionKind(let kind, let first, let second):
            "action kind '\(kind)' is declared by both '\(first)' and '\(second)'"
        case .actionNamespaceMismatch(let task, let component, let kind):
            "task '\(task)' owned by '\(component)' declares foreign action kind '\(kind)'"
        case .overlappingOutput(let first, let second, let path):
            "tasks '\(first)' and '\(second)' overlap output ownership at '\(path)'"
        case .rawGeneratedOutputConsumption(let consumer, let producer, let path):
            "task '\(consumer)' consumes generated output '\(path)' from '\(producer)' "
                + "through a raw path instead of its typed artifact reference"
        }
    }
}
