import SystemPackage

public struct TaskDurationWorkload: Codable, Hashable, Sendable {
    public let task: TaskID
    public let lane: TaskExecutionLane
    public let coordinates: TaskExecutionCoordinates?
    public let mode: String?

    public init(
        task: TaskID,
        lane: TaskExecutionLane,
        coordinates: TaskExecutionCoordinates?,
        mode: String?
    ) {
        self.task = task
        self.lane = lane
        self.coordinates = coordinates
        self.mode = mode
    }
}

public struct TaskDurationEstimate: Codable, Hashable, Sendable {
    public let workload: TaskDurationWorkload
    public let durationNanoseconds: UInt64

    public init(
        workload: TaskDurationWorkload,
        durationNanoseconds: UInt64
    ) {
        precondition(durationNanoseconds > 0)
        self.workload = workload
        self.durationNanoseconds = durationNanoseconds
    }
}

public struct TaskPlanEntry: Codable, Sendable {
    public let task: TaskID
    public let identity: ArtifactDigest
    /// Frozen source and recipe key, before consuming produced artifact bytes.
    public let recipeIdentity: ArtifactDigest
    public let isClean: Bool
    public let isDeferred: Bool
    public let isForced: Bool
    public let explanation: String
    public let coordinates: TaskExecutionCoordinates?
    public let lane: TaskExecutionLane
    public let claims: [PlannedTaskClaim]
    public let logicalOwners: [TaskID]
    public let attribution: String?
    public let durationWorkload: TaskDurationWorkload?
    public let durationEstimate: TaskDurationEstimate?
    /// The identity components of a task no later planning can recover.
    ///
    /// A logical task's identity can always be recomputed by planning the same
    /// revision again. A lowered one cannot: a lowering expands only what
    /// assessment found unclean, so once its outputs are valid the task that
    /// named a directory is never constructed again, and the encoding behind
    /// that name is gone. Recording it is what lets two machines, or two
    /// checkouts sharing one store, compare what they each encoded without
    /// either being able to read the other.
    public let identityComponents: [UInt8]?
    /// The build role that executes this task when it is not the planning
    /// host's. Such a task is never executed here: its product is fetched by
    /// identity, and a run that finds none fails naming this role.
    public let foreignRole: BuildRole?

    public init(
        task: TaskID,
        identity: ArtifactDigest,
        isClean: Bool,
        explanation: String,
        coordinates: TaskExecutionCoordinates?,
        lane: TaskExecutionLane = .lightweight,
        claims: [PlannedTaskClaim] = [],
        logicalOwners: [TaskID] = [],
        attribution: String? = nil,
        durationWorkload: TaskDurationWorkload? = nil,
        durationEstimate: TaskDurationEstimate? = nil,
        identityComponents: [UInt8]? = nil,
        recipeIdentity: ArtifactDigest? = nil,
        isDeferred: Bool = false,
        isForced: Bool = false,
        foreignRole: BuildRole? = nil
    ) {
        self.task = task
        self.identity = identity
        self.recipeIdentity = recipeIdentity ?? identity
        self.isClean = isClean
        self.isDeferred = isDeferred
        self.isForced = isForced
        self.explanation = explanation
        self.coordinates = coordinates
        self.lane = lane
        self.claims = claims
        self.logicalOwners = logicalOwners
        self.attribution = attribution
        self.durationWorkload = durationWorkload
        self.durationEstimate = durationEstimate
        self.identityComponents = identityComponents
        self.foreignRole = foreignRole
    }

    /// The same entry with what assessment concluded.
    ///
    /// Assessment answers a deferral; it does not undo one. Dropping
    /// `isDeferred` here leaves a record that says what the assessment decided
    /// and not that the decision waited for a producer, which is the one thing
    /// separating a consumer judged against completed content from one judged
    /// against whatever was on disk when planning ran.
    public func assessed(identity: ArtifactDigest, isClean: Bool, explanation: String) -> Self {
        Self(
            task: task, identity: identity, isClean: isClean, explanation: explanation,
            coordinates: coordinates, lane: lane, claims: claims, logicalOwners: logicalOwners,
            attribution: attribution, durationWorkload: durationWorkload,
            durationEstimate: durationEstimate,
            identityComponents: identityComponents, recipeIdentity: recipeIdentity,
            isDeferred: isDeferred,
            isForced: isForced,
            foreignRole: foreignRole)
    }
}

public enum TaskExecutionLane: String, Codable, Hashable, Sendable {
    case lightweight
    case linuxBuild
    case hostExclusive
}

public enum PlannedTaskClaimAccess: String, Codable, Hashable, Sendable {
    case shared
    case exclusive
}

public enum PlannedTaskClaimSubject: Codable, Hashable, Sendable {
    case named(String)
    case path(String)
}

public struct PlannedTaskClaim: Codable, Hashable, Sendable {
    public let subject: PlannedTaskClaimSubject
    public let access: PlannedTaskClaimAccess

    public init(
        subject: PlannedTaskClaimSubject,
        access: PlannedTaskClaimAccess
    ) {
        self.subject = subject
        self.access = access
    }

    public var canonicalKey: String {
        switch subject {
        case .named(let value): "named:\(value)"
        case .path(let value): "path:\(value)"
        }
    }
}

public struct TaskExecutionCoordinates: Codable, Hashable, Sendable {
    public let runner: RunnerPlatform
    public let execution: ExecutionPlatform
    public let backend: ExecutionBackend
    public let artifact: ArtifactTarget?

    public init(
        runner: RunnerPlatform,
        execution: ExecutionPlatform,
        backend: ExecutionBackend,
        artifact: ArtifactTarget?
    ) {
        self.runner = runner
        self.execution = execution
        self.backend = backend
        self.artifact = artifact
    }
}

public struct TaskAssessment: Sendable {
    public let isClean: Bool
    public let explanation: String

    public init(
        isClean: Bool,
        explanation: String
    ) {
        self.isClean = isClean
        self.explanation = explanation
    }
}

public enum PlanningTaskState: Sendable {
    case missing
    case corrupt
    case record(TaskStateRecord)
}

/// Which of a task's encodings an observation carries.
///
/// Most tasks have one. A lowered task has two: the encoding a lowering
/// derived its name from, and the encoding built from its declared inputs.
/// Only the second decides whether it runs again, and the two are equal for
/// neither the same reasons nor at the same times.
public enum PlannedIdentityKind: Hashable, Sendable {
    /// What planning compares against a record.
    case assessment
    /// What a lowering derived the task's name from.
    case name
}

public struct ExecutionPlan: Sendable {
    public let declaredTasks: [TaskDeclaration]
    public let declaredEntries: [TaskPlanEntry]
    public let loweredTasks: [LoweredExecutionTask]
    public let loweredEntries: [TaskPlanEntry]
    /// What each task's identity was computed from, for the state record it
    /// writes when it completes.
    ///
    /// Every task, unlike `TaskPlanEntry.identityComponents`, which a run's
    /// history keeps only where planning cannot recompute it. A state record
    /// is the opposite case. Recomputing an identity answers what the inputs
    /// are now; the record is the only account of what they were when the task
    /// last ran, and that is precisely what is gone once they change. Held
    /// beside the entries rather than on them so it reaches the record without
    /// enlarging what every run persists.
    public let identityComponents: [TaskID: [UInt8]]

    public init(
        declaredTasks: [TaskDeclaration],
        declaredEntries: [TaskPlanEntry],
        loweredTasks: [LoweredExecutionTask],
        loweredEntries: [TaskPlanEntry],
        identityComponents: [TaskID: [UInt8]] = [:]
    ) {
        precondition(declaredTasks.count == declaredEntries.count)
        precondition(loweredTasks.count == loweredEntries.count)
        self.declaredTasks = declaredTasks
        self.declaredEntries = declaredEntries
        self.loweredTasks = loweredTasks
        self.loweredEntries = loweredEntries
        self.identityComponents = identityComponents
    }

    public var reportedEntries: [TaskPlanEntry] {
        loweredEntries + declaredEntries
    }
}

/// One source closure a plan read, and the identity that closure had when
/// planning read it.
///
/// Planning digests every source input the plan names, so these pairs are the
/// run's own statement of what source it consumed. Revalidating a run means
/// re-reading exactly them: a run is superseded by a change to something it
/// read rather than by a change anywhere in the checkout.
public struct PlannedSourceClosure: Hashable, Sendable {
    public let paths: [FilePath]
    public let digest: ArtifactDigest

    public init(paths: [FilePath], digest: ArtifactDigest) {
        self.paths = paths
        self.digest = digest
    }
}

public struct ToolIdentitySnapshot: Sendable {
    public let path: FilePath
    public let digest: ArtifactDigest

    public init(path: FilePath, digest: ArtifactDigest) {
        self.path = path
        self.digest = digest
    }
}

public struct TaskPlanningServices {
    public let executorContext: BuildExecutorContext
    public let identityPathMap: IdentityPathMap
    public let digestBytes: ([UInt8]) -> ArtifactDigest
    public let digestFile: (FilePath) throws -> ArtifactDigest
    public let digestTree: (FilePath) throws -> ArtifactDigest
    public let digestArtifact: (ArtifactReference) throws -> ArtifactDigest
    public let digestSourceCheckout: (FilePath) async throws -> ArtifactDigest
    public let digestSourceCheckoutClosure: ([FilePath]) async throws -> ArtifactDigest
    public let semanticToolIdentity:
        (CommandSpec.Executable, [String: String]) throws -> ToolIdentitySnapshot
    public let taskState: (TaskID) -> PlanningTaskState
    /// The identities the other build role planned for this revision, read
    /// from the index its CI job published. `nil` plans a role job, which
    /// leaves every task that consumes the other role's products to the
    /// cross-role stage; an index plans that stage, which runs exactly those.
    /// A task of the other role is never hashed here: its tools exist only on
    /// that role's hosts.
    public let otherRoleIdentities: [TaskID: ArtifactDigest]?
    /// The part of a role job this run executes; `nil` executes all of it.
    /// The cross-role stage is never partitioned.
    public let partition: RolePartition?
    public let durationEstimate: (TaskDurationWorkload) -> UInt64?
    public let validateOutputs: (TaskDeclaration) throws -> Void
    /// Receives each task's encoded identity components as planning computes
    /// them. Identity is a digest, so two plans that disagree otherwise report
    /// only that they disagree; this is how an inspection reads back what went
    /// into one. It observes and must not influence what is encoded.
    ///
    /// A lowered task reports twice, because it has two encodings and they
    /// answer different questions. Reporting only one leaves an inspection
    /// showing components that cannot contain the difference it is being
    /// asked about.
    public let observeIdentity: ((TaskID, PlannedIdentityKind, [UInt8]) -> Void)?
    /// Receives both encodings behind a rejected record: what a prior
    /// execution recorded and what this plan computed.
    ///
    /// Both sides together rather than the recorded one alone, because only
    /// planning knows which encoding it compared. A lowered task is named by
    /// one identity and assessed by another -- `observeIdentity` reports the
    /// first, so that a name lowering invents can be explained at all -- and
    /// pairing the recorded side with that would compare two things that were
    /// never meant to match.
    public let observeIdentityDivergence:
        ((TaskID, _ recorded: [UInt8], _ planned: [UInt8]) -> Void)?

    public init(
        executorContext: BuildExecutorContext,
        identityPathMap: IdentityPathMap = .empty,
        digestBytes: @escaping ([UInt8]) -> ArtifactDigest,
        digestFile: @escaping (FilePath) throws -> ArtifactDigest,
        digestTree: @escaping (FilePath) throws -> ArtifactDigest,
        digestSourceCheckout: @escaping (FilePath) async throws -> ArtifactDigest,
        digestSourceCheckoutClosure:
            (([FilePath]) async throws -> ArtifactDigest)? = nil,
        semanticToolIdentity:
            @escaping (CommandSpec.Executable, [String: String]) throws -> ToolIdentitySnapshot,
        taskState: @escaping (TaskID) -> PlanningTaskState,
        otherRoleIdentities: [TaskID: ArtifactDigest]? = nil,
        partition: RolePartition? = nil,
        durationEstimate: @escaping (TaskDurationWorkload) -> UInt64? = { _ in nil },
        validateOutputs: @escaping (TaskDeclaration) throws -> Void,
        observeIdentity: ((TaskID, PlannedIdentityKind, [UInt8]) -> Void)? = nil,
        observeIdentityDivergence:
            ((TaskID, [UInt8], [UInt8]) -> Void)? = nil,
        digestArtifact: ((ArtifactReference) throws -> ArtifactDigest)? = nil
    ) {
        self.executorContext = executorContext
        self.identityPathMap = identityPathMap
        self.observeIdentity = observeIdentity
        self.observeIdentityDivergence = observeIdentityDivergence
        self.digestBytes = digestBytes
        self.digestFile = digestFile
        self.digestTree = digestTree
        self.digestArtifact =
            digestArtifact ?? { reference in
                if reference.validation == .nonEmptyDirectory {
                    try digestTree(reference.path)
                } else {
                    try digestFile(reference.path)
                }
            }
        self.digestSourceCheckout = digestSourceCheckout
        self.digestSourceCheckoutClosure =
            digestSourceCheckoutClosure ?? { paths in
                // Capture suspends and `appendSequence` does not, so the
                // digests are resolved first and encoded after. The encoded
                // order and contents are unchanged: one entry per checkout in
                // sorted path order, each a path followed by its digest.
                var resolved: [(path: FilePath, digest: ArtifactDigest)] = []
                for path in paths.sorted(by: { $0.string < $1.string }) {
                    resolved.append((path, try await digestSourceCheckout(path)))
                }
                var encoder = IdentityEncoder()
                encoder.appendSequence(resolved) { entry, element in
                    entry.append(path: element.path)
                    entry.append(bytes: element.digest.bytes)
                }
                return digestBytes(encoder.bytes)
            }
        self.semanticToolIdentity = semanticToolIdentity
        self.taskState = taskState
        self.otherRoleIdentities = otherRoleIdentities
        self.partition = partition
        self.durationEstimate = durationEstimate
        self.validateOutputs = validateOutputs
    }
}
