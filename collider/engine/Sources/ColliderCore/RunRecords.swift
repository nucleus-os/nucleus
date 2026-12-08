import Foundation
import SystemPackage

public struct RunID: RawRepresentable, Hashable, Codable, Sendable,
    CustomStringConvertible
{
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

public enum RunStatus: String, Codable, Hashable, Sendable {
    case running
    case succeeded
    case failed
    case interrupted
    case superseded
}

public enum TaskRunOutcome: String, Codable, Sendable {
    case localClean
    case executed
}

public struct SandboxExecutionTimings: Codable, Hashable, Sendable {
    public let configurationDurationNanoseconds: UInt64
    public let creationDurationNanoseconds: UInt64
    public let bootstrapDurationNanoseconds: UInt64
    public let processDurationNanoseconds: UInt64
    public let cleanupDurationNanoseconds: UInt64
    public let totalDurationNanoseconds: UInt64

    public init(
        configurationDurationNanoseconds: UInt64,
        creationDurationNanoseconds: UInt64,
        bootstrapDurationNanoseconds: UInt64,
        processDurationNanoseconds: UInt64,
        cleanupDurationNanoseconds: UInt64,
        totalDurationNanoseconds: UInt64
    ) {
        self.configurationDurationNanoseconds = configurationDurationNanoseconds
        self.creationDurationNanoseconds = creationDurationNanoseconds
        self.bootstrapDurationNanoseconds = bootstrapDurationNanoseconds
        self.processDurationNanoseconds = processDurationNanoseconds
        self.cleanupDurationNanoseconds = cleanupDurationNanoseconds
        self.totalDurationNanoseconds = totalDurationNanoseconds
    }

    public static let zero = Self(
        configurationDurationNanoseconds: 0,
        creationDurationNanoseconds: 0,
        bootstrapDurationNanoseconds: 0,
        processDurationNanoseconds: 0,
        cleanupDurationNanoseconds: 0,
        totalDurationNanoseconds: 0)
}

public struct SandboxExecutionObservation: Codable, Hashable, Sendable {
    public let imageDigest: ArtifactDigest
    public let executionPlatform: ExecutionPlatform
    public let artifactTarget: ArtifactTarget
    public let userPolicy: SandboxUserPolicy
    public let capabilityPolicy: SandboxCapabilityPolicy
    public let privilegePolicy: SandboxPrivilegePolicy
    public let processFilesystemPolicy: SandboxProcessFilesystemPolicy
    public let executableRequirements: Set<SandboxExecutableRequirement>
    public let resourceLimits: SandboxResourceLimits
    public let status: Int32
    public let timings: SandboxExecutionTimings?

    public init(
        imageDigest: ArtifactDigest,
        executionPlatform: ExecutionPlatform,
        artifactTarget: ArtifactTarget,
        userPolicy: SandboxUserPolicy,
        capabilityPolicy: SandboxCapabilityPolicy,
        privilegePolicy: SandboxPrivilegePolicy,
        processFilesystemPolicy: SandboxProcessFilesystemPolicy,
        executableRequirements: Set<SandboxExecutableRequirement>,
        resourceLimits: SandboxResourceLimits,
        status: Int32,
        timings: SandboxExecutionTimings? = nil
    ) {
        self.imageDigest = imageDigest
        self.executionPlatform = executionPlatform
        self.artifactTarget = artifactTarget
        self.userPolicy = userPolicy
        self.capabilityPolicy = capabilityPolicy
        self.privilegePolicy = privilegePolicy
        self.processFilesystemPolicy = processFilesystemPolicy
        self.executableRequirements = executableRequirements
        self.resourceLimits = resourceLimits
        self.status = status
        self.timings = timings
    }
}

public struct ActionStageObservation: Codable, Hashable, Sendable {
    public let name: String
    public let durationNanoseconds: UInt64
    public let inputByteCount: UInt64
    public let outputByteCount: UInt64

    public init(
        name: String,
        durationNanoseconds: UInt64,
        inputByteCount: UInt64,
        outputByteCount: UInt64
    ) {
        precondition(!name.isEmpty)
        self.name = name
        self.durationNanoseconds = durationNanoseconds
        self.inputByteCount = inputByteCount
        self.outputByteCount = outputByteCount
    }
}

public struct TestCaseObservation: Codable, Hashable, Sendable {
    public enum Outcome: String, Codable, Hashable, Sendable {
        case passed
        case failed
        case skipped
    }

    public let suite: String?
    public let name: String
    public let durationNanoseconds: UInt64
    public let outcome: Outcome

    public init(
        suite: String?,
        name: String,
        durationNanoseconds: UInt64,
        outcome: Outcome
    ) {
        precondition(!name.isEmpty)
        self.suite = suite
        self.name = name
        self.durationNanoseconds = durationNanoseconds
        self.outcome = outcome
    }
}

public struct TaskExecutionObservations: Codable, Hashable, Sendable {
    public var sandboxExecutions: [SandboxExecutionObservation]
    public var actionStages: [ActionStageObservation]
    public var testCases: [TestCaseObservation]
    /// Absolute paths the action reported reading, in report order.
    public var discoveredInputs: [String]

    public init(
        sandboxExecutions: [SandboxExecutionObservation] = [],
        actionStages: [ActionStageObservation] = [],
        testCases: [TestCaseObservation] = [],
        discoveredInputs: [String] = []
    ) {
        self.sandboxExecutions = sandboxExecutions
        self.actionStages = actionStages
        self.testCases = testCases
        self.discoveredInputs = discoveredInputs
    }

    public var isEmpty: Bool {
        sandboxExecutions.isEmpty && actionStages.isEmpty && testCases.isEmpty
            && discoveredInputs.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case sandboxExecutions
        case actionStages
        case testCases
        case discoveredInputs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sandboxExecutions =
            try container.decodeIfPresent(
                [SandboxExecutionObservation].self,
                forKey: .sandboxExecutions
            ) ?? []
        actionStages =
            try container.decodeIfPresent(
                [ActionStageObservation].self,
                forKey: .actionStages
            ) ?? []
        testCases =
            try container.decodeIfPresent(
                [TestCaseObservation].self,
                forKey: .testCases
            ) ?? []
        discoveredInputs =
            try container.decodeIfPresent(
                [String].self,
                forKey: .discoveredInputs
            ) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sandboxExecutions, forKey: .sandboxExecutions)
        if !actionStages.isEmpty {
            try container.encode(actionStages, forKey: .actionStages)
        }
        if !testCases.isEmpty {
            try container.encode(testCases, forKey: .testCases)
        }
        if !discoveredInputs.isEmpty {
            try container.encode(discoveredInputs, forKey: .discoveredInputs)
        }
    }
}

public struct RunTaskRecord: Codable, Sendable {
    public let plan: TaskPlanEntry
    public var outcome: TaskRunOutcome?
    public var durationNanoseconds: UInt64?
    /// How long the task was ready to run before the scheduler started it.
    ///
    /// A task waits either because the graph blocked it or because the
    /// scheduler preferred other work, and only the second is a scheduling
    /// decision. Measuring from the moment the task became ready separates
    /// them: a task that was never ready until its dependencies finished
    /// records no wait at all.
    public var schedulingWaitNanoseconds: UInt64?
    public var observations: TaskExecutionObservations?

    public init(
        plan: TaskPlanEntry,
        outcome: TaskRunOutcome? = nil,
        durationNanoseconds: UInt64? = nil,
        schedulingWaitNanoseconds: UInt64? = nil,
        observations: TaskExecutionObservations? = nil
    ) {
        self.plan = plan
        self.outcome = outcome
        self.durationNanoseconds = durationNanoseconds
        self.schedulingWaitNanoseconds = schedulingWaitNanoseconds
        self.observations = observations
    }
}

/// Why one run's evidence is worth keeping. Retention treats protected-main
/// verification records as a separate class from ordinary local runs, so a
/// day of local building cannot evict the record a red `main` push produced.
public struct RunProvenance: Codable, Hashable, Sendable {
    public let sourceAuthority: ProductArtifactSourceAuthority
    public let sourceCommit: String?
    public let producerTrustDomain: ProductArtifactProducerTrustDomain

    public static let local = RunProvenance(
        sourceAuthority: .localDevelopment,
        sourceCommit: nil,
        producerTrustDomain: .localDeveloper)

    public init(
        sourceAuthority: ProductArtifactSourceAuthority,
        sourceCommit: String?,
        producerTrustDomain: ProductArtifactProducerTrustDomain
    ) {
        self.sourceAuthority = sourceAuthority
        self.sourceCommit = sourceCommit
        self.producerTrustDomain = producerTrustDomain
    }
}

public struct RunManifest: Codable, Sendable {
    public let runID: RunID
    public let command: [String]
    public let startedAt: String
    public var finishedAt: String?
    public var status: RunStatus
    /// The tasks that failed, in the order they failed.
    public var failedTasks: [TaskID]
    public var planningDurationNanoseconds: UInt64?
    public var selectedInputHashingDurationNanoseconds: UInt64?
    public var swiftPMInvocationCount: Int?
    public var executionDurationNanoseconds: UInt64?
    public var criticalPathDurationNanoseconds: UInt64?
    public var schedulingWaitDurationNanoseconds: UInt64?
    public var activeArtifacts: [String: ArtifactDigest]
    public var tasks: [String: RunTaskRecord]?
    public var resumedAt: [String]?
    public var resumeCount: Int?
    /// Absent only in records written before runs carried provenance. Those
    /// remain readable so retention can still reclaim them.
    public var provenance: RunProvenance?

    public init(
        runID: RunID,
        command: [String],
        startedAt: String,
        provenance: RunProvenance = .local
    ) {
        self.runID = runID
        self.command = command
        self.startedAt = startedAt
        self.provenance = provenance
        finishedAt = nil
        status = .running
        failedTasks = []
        planningDurationNanoseconds = nil
        selectedInputHashingDurationNanoseconds = nil
        swiftPMInvocationCount = nil
        executionDurationNanoseconds = nil
        criticalPathDurationNanoseconds = nil
        schedulingWaitDurationNanoseconds = nil
        activeArtifacts = [:]
        tasks = nil
        resumedAt = nil
        resumeCount = nil
    }
}

public struct TaskStateRecord: Codable, Sendable {
    public let task: TaskID
    public let identity: ArtifactDigest
    public let outputs: [String]
    public let completedAt: String
    /// What the identity was computed from, kept so a later plan that
    /// disagrees can say where.
    ///
    /// The digest alone answers whether this task must run again and nothing
    /// about why. Two accounts or two machines planning one revision
    /// differently is then a pair of hashes, and locating the disagreement
    /// means rereading every input by hand. Base64 rather than a byte array
    /// because this is written for every executed task and JSON spends four
    /// characters on each byte of the latter.
    ///
    /// Optional because records written before this existed decode without
    /// it, and because a plan that carried no components has nothing to keep.
    public let identityComponents: Data?
    /// Every file the action reported reading beyond its declared inputs,
    /// with the digest it had when the action succeeded. The record is reused
    /// only while each one still has that digest.
    ///
    /// Optional for the same reason `identityComponents` is: a record written
    /// by a task that reported nothing carries nothing to check.
    public let discoveredInputs: [DiscoveredInputRecord]?

    public init(
        task: TaskID,
        identity: ArtifactDigest,
        outputs: [String],
        completedAt: String,
        identityComponents: [UInt8]? = nil,
        discoveredInputs: [DiscoveredInputRecord] = []
    ) {
        self.task = task
        self.identity = identity
        self.outputs = outputs
        self.completedAt = completedAt
        self.identityComponents = identityComponents.map { Data($0) }
        self.discoveredInputs = discoveredInputs.isEmpty ? nil : discoveredInputs
    }

    /// Whether every discovered input still exists with its recorded digest.
    ///
    /// A file that cannot be read counts as changed: the action read it
    /// once, and a result that depended on it cannot be trusted to describe
    /// a world where it is gone.
    public func discoveredInputsAreCurrent(
        digest: (FilePath) throws -> ArtifactDigest
    ) -> Bool {
        (discoveredInputs ?? []).allSatisfy { input in
            (try? digest(FilePath(input.path))) == input.digest
        }
    }
}

public struct DiscoveredInputRecord: Codable, Hashable, Sendable {
    public let path: String
    public let digest: ArtifactDigest

    public init(path: String, digest: ArtifactDigest) {
        self.path = path
        self.digest = digest
    }
}

public struct RunEvent: Codable, Hashable, Sendable {
    public let sequence: UInt64
    public let timestamp: String
    public let runID: RunID
    public let payload: Payload

    public init(
        sequence: UInt64,
        timestamp: String,
        runID: RunID,
        payload: Payload
    ) {
        self.sequence = sequence
        self.timestamp = timestamp
        self.runID = runID
        self.payload = payload
    }

    public enum Payload: Codable, Hashable, Sendable {
        case runStarted(resumed: Bool)
        case hostPhase(HostPhaseEvent)
        case task(TaskEvent)
        case operation(OperationEvent)
        case download(DownloadEvent)
        case wait(WaitEvent)
        case artifact(ArtifactEvent)
        case interruption(InterruptionEvent)
        case terminal(TerminalRunEvent)
    }
}

public struct HostPhaseID: Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        precondition(!rawValue.isEmpty)
        self.rawValue = rawValue
    }
}

public enum HostPhaseEvent: Codable, Hashable, Sendable {
    case started(id: HostPhaseID, name: String, totalItems: Int?)
    case advanced(id: HostPhaseID, completedItems: Int, totalItems: Int?)
    case finished(HostPhaseID)
    case failed(HostPhaseID)
}

public enum TaskEvent: Codable, Hashable, Sendable {
    case started(TaskID)
    case skipped(task: TaskID, explanation: String)
    case succeeded(TaskID)
    case cancelled(TaskID)
    case failed(task: TaskID, failure: ExecutionFailure)
    /// The task never ran because tasks it depends on, directly or
    /// transitively, failed; `by` names those failed tasks.
    case blocked(task: TaskID, by: [TaskID])

    public var task: TaskID {
        switch self {
        case .started(let task), .succeeded(let task), .cancelled(let task): task
        case .skipped(let task, _), .failed(let task, _), .blocked(let task, _): task
        }
    }
}

public enum OperationEvent: Codable, Hashable, Sendable {
    case started(OperationContext)
    case finished(OperationResult)
    case failed(ExecutionFailure)
}

public struct OperationContext: Codable, Hashable, Sendable {
    public let task: TaskID?
    public let operation: String
    public let command: [String]
    public let invocation: String
    public let workingDirectory: String
    public let logPath: String?

    public init(
        task: TaskID?,
        operation: String,
        command: [String],
        invocation: String,
        workingDirectory: String,
        logPath: String?
    ) {
        self.task = task
        self.operation = operation
        self.command = command
        self.invocation = invocation
        self.workingDirectory = workingDirectory
        self.logPath = logPath
    }
}

public struct OperationResult: Codable, Hashable, Sendable {
    public let context: OperationContext
    public let status: Int32
    public let signal: Int32?
    public let timedOut: Bool

    public init(
        context: OperationContext,
        status: Int32,
        signal: Int32?,
        timedOut: Bool
    ) {
        self.context = context
        self.status = status
        self.signal = signal
        self.timedOut = timedOut
    }
}

public struct DownloadEvent: Codable, Hashable, Sendable {
    public let task: TaskID?
    public let digest: ArtifactDigest
    public let receivedBytes: Int64
    public let expectedBytes: Int64?

    public init(
        task: TaskID? = nil,
        digest: ArtifactDigest,
        receivedBytes: Int64,
        expectedBytes: Int64?
    ) {
        self.task = task
        self.digest = digest
        self.receivedBytes = receivedBytes
        self.expectedBytes = expectedBytes
    }
}

public enum WaitEvent: Codable, Hashable, Sendable {
    case started(task: TaskID?, resource: String)
    case finished(task: TaskID?, resource: String)
}

public struct ActiveWait: Codable, Hashable, Sendable {
    public let task: TaskID?
    public let resource: String

    public init(task: TaskID?, resource: String) {
        self.task = task
        self.resource = resource
    }
}

public struct ArtifactEvent: Codable, Hashable, Sendable {
    public let name: String
    public let digest: ArtifactDigest

    public init(name: String, digest: ArtifactDigest) {
        self.name = name
        self.digest = digest
    }
}

public struct InterruptionEvent: Codable, Hashable, Sendable {
    public let signal: Int32?
    public let reason: String

    public init(signal: Int32? = nil, reason: String) {
        self.signal = signal
        self.reason = reason
    }
}

public struct TerminalRunEvent: Codable, Hashable, Sendable {
    public let status: RunStatus
    /// The tasks that failed, in the order they failed.
    public let failedTasks: [TaskID]

    public init(status: RunStatus, failedTasks: [TaskID] = []) {
        self.status = status
        self.failedTasks = failedTasks
    }

    private enum CodingKeys: String, CodingKey {
        case status, failedTasks, failedTask
    }

    // Event logs are append-only, so one written before a run could report
    // several failures names a single `failedTask`; it reads as that one.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decode(RunStatus.self, forKey: .status)
        failedTasks =
            try container.decodeIfPresent([TaskID].self, forKey: .failedTasks)
            ?? container.decodeIfPresent(TaskID.self, forKey: .failedTask).map { [$0] }
            ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(status, forKey: .status)
        try container.encode(failedTasks, forKey: .failedTasks)
    }
}

/// Every failure of a run that kept going past its first: each task that
/// failed, and each task that never ran because of them.
public struct RunFailure: Error, Hashable, Sendable, CustomStringConvertible {
    /// The failures, in the order the tasks failed.
    public let failures: [ExecutionFailure]
    /// Each blocked task and the failed tasks it depends on.
    public let blocked: [TaskID: [TaskID]]

    public init(failures: [ExecutionFailure], blocked: [TaskID: [TaskID]]) {
        precondition(!failures.isEmpty)
        self.failures = failures
        self.blocked = blocked
    }

    /// The failed tasks, in the order they failed.
    public var failedTasks: [TaskID] { failures.compactMap(\.task) }

    /// How many blocked tasks each failed task kept from running.
    public var blockedCounts: [TaskID: Int] {
        blocked.values.reduce(into: [:]) { counts, causes in
            for cause in causes { counts[cause, default: 0] += 1 }
        }
    }

    public var description: String {
        var lines = [
            failures.count == 1
                ? "1 task failed" : "\(failures.count) tasks failed"
        ]
        let counts = blockedCounts
        for failure in failures {
            lines.append("- \(failure.task?.rawValue ?? "run"): \(failure.reason)")
            if let task = failure.task, let count = counts[task] {
                lines.append("  blocked \(count) dependent task\(count == 1 ? "" : "s")")
            }
            if let logPath = failure.logPath { lines.append("  log: \(logPath)") }
        }
        return lines.joined(separator: "\n")
    }
}

public struct ExecutionFailure: Error, Codable, Hashable, Sendable,
    CustomStringConvertible
{
    public let task: TaskID?
    public let operation: String?
    public let command: [String]?
    public let status: Int32?
    public let signal: Int32?
    public let invocation: String?
    public let workingDirectory: String?
    public let logPath: String?
    public let reason: String

    public init(
        task: TaskID? = nil,
        operation: String? = nil,
        command: [String]? = nil,
        status: Int32? = nil,
        signal: Int32? = nil,
        invocation: String? = nil,
        workingDirectory: String? = nil,
        logPath: String? = nil,
        reason: String
    ) {
        self.task = task
        self.operation = operation.map(CredentialScrubber.text)
        self.command = command.map(CredentialScrubber.command)
        self.status = status
        self.signal = signal
        self.invocation = invocation.map(CredentialScrubber.text)
        self.workingDirectory = workingDirectory.map(CredentialScrubber.text)
        self.logPath = logPath.map(CredentialScrubber.text)
        self.reason = CredentialScrubber.text(reason)
    }

    public var description: String {
        var result = reason
        if let task { result += "\n  task: \(task.rawValue)" }
        if let operation { result += "\n  operation: \(operation)" }
        if let invocation { result += "\n  command: \(invocation)" }
        if let status { result += "\n  status: \(status)" }
        if let signal { result += "\n  signal: \(signal)" }
        if let workingDirectory { result += "\n  directory: \(workingDirectory)" }
        if let logPath { result += "\n  log: \(logPath)" }
        return result
    }

    public func addingContext(
        task: TaskID? = nil,
        logPath: String? = nil
    ) -> ExecutionFailure {
        ExecutionFailure(
            task: self.task ?? task,
            operation: operation,
            command: command,
            status: status,
            signal: signal,
            invocation: invocation,
            workingDirectory: workingDirectory,
            logPath: self.logPath ?? logPath,
            reason: reason)
    }
}

public enum ReducedTaskState: Codable, Hashable, Sendable {
    case running
    case skipped(explanation: String)
    case succeeded
    case cancelled
    case failed(ExecutionFailure)
    case blocked(by: [TaskID])
}

public struct ReducedRunState: Codable, Hashable, Sendable {
    public fileprivate(set) var runID: RunID?
    public fileprivate(set) var status: RunStatus?
    public fileprivate(set) var resumeCount: Int
    public fileprivate(set) var tasks: [TaskID: ReducedTaskState]
    /// The tasks that failed, in the order they failed.
    public fileprivate(set) var failedTasks: [TaskID]
    public fileprivate(set) var activeWaits: Set<ActiveWait>

    public init() {
        runID = nil
        status = nil
        resumeCount = 0
        tasks = [:]
        failedTasks = []
        activeWaits = []
    }
}

public enum RunEventReductionFailure: Error, Hashable, Sendable,
    CustomStringConvertible
{
    case unexpectedSequence(expected: UInt64, actual: UInt64)
    case mixedRuns(expected: RunID, actual: RunID)

    public var description: String {
        switch self {
        case .unexpectedSequence(let expected, let actual):
            "expected run event sequence \(expected), found \(actual)"
        case .mixedRuns(let expected, let actual):
            "expected run '\(expected)', found event for '\(actual)'"
        }
    }
}

public struct RunEventReducer: Sendable {
    public private(set) var state = ReducedRunState()
    private var nextSequence: UInt64
    private var progress = RunProgressReductionState()

    public init(startingAtSequence: UInt64 = 0) {
        nextSequence = startingAtSequence
    }

    public mutating func consumePlan(
        _ entries: [TaskPlanEntry],
        runID: RunID
    ) throws {
        if let observedRunID = state.runID, observedRunID != runID {
            throw RunEventReductionFailure.mixedRuns(
                expected: observedRunID,
                actual: runID)
        }
        state.runID = runID
        progress.consumePlan(entries)
    }

    public func progressSnapshot(
        at date: Date,
        maximumRows: Int = 7
    ) -> RunProgressSnapshot {
        progress.snapshot(
            runID: state.runID,
            status: state.status,
            tasks: state.tasks,
            date: date,
            maximumRows: maximumRows)
    }

    public mutating func consume(_ event: RunEvent) throws {
        guard event.sequence == nextSequence else {
            throw RunEventReductionFailure.unexpectedSequence(
                expected: nextSequence,
                actual: event.sequence)
        }
        if let runID = state.runID, runID != event.runID {
            throw RunEventReductionFailure.mixedRuns(
                expected: runID,
                actual: event.runID)
        }
        state.runID = event.runID
        nextSequence += 1
        switch event.payload {
        case .runStarted(let resumed):
            state.status = .running
            state.failedTasks = []
            if resumed { state.resumeCount += 1 }
            progress.consumeRunStarted(event.timestamp)
        case .hostPhase(let phase):
            progress.consumeHostPhase(phase)
        case .task(let taskEvent):
            switch taskEvent {
            case .started(let task):
                state.tasks[task] = .running
                progress.consumeTaskStarted(task, timestamp: event.timestamp)
            case .skipped(let task, let explanation):
                state.tasks[task] = .skipped(explanation: explanation)
                progress.consumeTaskTerminal(task)
            case .succeeded(let task): state.tasks[task] = .succeeded
            case .cancelled(let task):
                state.tasks[task] = .cancelled
                progress.consumeTaskTerminal(task)
            case .failed(let task, let failure):
                state.tasks[task] = .failed(failure)
                if !state.failedTasks.contains(task) { state.failedTasks.append(task) }
                progress.consumeTaskTerminal(task)
            case .blocked(let task, let causes):
                state.tasks[task] = .blocked(by: causes)
                progress.consumeTaskTerminal(task)
            }
            if case .succeeded(let task) = taskEvent {
                progress.consumeTaskTerminal(task)
            }
        case .interruption:
            state.status = .interrupted
        case .terminal(let terminal):
            state.status = terminal.status
            for task in terminal.failedTasks where !state.failedTasks.contains(task) {
                state.failedTasks.append(task)
            }
            progress.consumeRunTerminal(event.timestamp)
        case .wait(let wait):
            progress.consumeWait(wait)
            switch wait {
            case .started(let task, let resource):
                state.activeWaits.insert(
                    ActiveWait(task: task, resource: resource))
            case .finished(let task, let resource):
                state.activeWaits.remove(
                    ActiveWait(task: task, resource: resource))
            }
        case .operation(let operation):
            progress.consumeOperation(operation)
        case .download(let download):
            progress.consumeDownload(download)
        case .artifact:
            break
        }
    }

    public static func reduce(_ events: some Sequence<RunEvent>) throws -> ReducedRunState {
        var reducer = RunEventReducer()
        for event in events { try reducer.consume(event) }
        return reducer.state
    }
}
