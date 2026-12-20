#if os(Linux)
import Dispatch
import Glibc
import LinuxPrimitives
import LinuxReactorC
internal import NucleusSynchronization
import SystemPackage

private func reactorMonotonicNowNanoseconds() -> UInt64 {
    LinuxMonotonicClock.nowNanoseconds()
}

package enum LinuxReactorPollMode: Sendable, Equatable {
    case oneShot
    case multishot
}

package struct LinuxReactorInterest: Sendable, Equatable {
    package let token: UInt64
    package let fileDescriptor: Int32
    package let events: Int16
    package let mode: LinuxReactorPollMode

    package init(
        token: UInt64,
        fileDescriptor: Int32,
        events: Int16,
        mode: LinuxReactorPollMode = .oneShot
    ) {
        self.token = token
        self.fileDescriptor = fileDescriptor
        self.events = events
        self.mode = mode
    }
}

package struct LinuxReactorEvent: Sendable, Equatable {
    package let token: UInt64
    package let result: Int32

    package init(token: UInt64, result: Int32) {
        self.token = token
        self.result = result
    }

    package var failureCode: Int32? {
        result < 0 ? result : nil
    }

    package var returnedEvents: Int16 {
        result >= 0 ? Int16(truncatingIfNeeded: result) : 0
    }
}

package struct LinuxPollResult: Sendable, Equatable {
    package let returnedEvents: Int16

    package init(returnedEvents: Int16) {
        self.returnedEvents = returnedEvents
    }

    package var isReadable: Bool {
        returnedEvents & Int16(POLLIN) != 0
    }

    package var isWritable: Bool {
        returnedEvents & Int16(POLLOUT) != 0
    }

    package var isHungUp: Bool {
        returnedEvents & Int16(POLLHUP) != 0
    }

    package var isInvalid: Bool {
        returnedEvents & Int16(POLLNVAL) != 0
    }

    package var hasError: Bool {
        returnedEvents & Int16(POLLERR) != 0
    }

    package var isTerminal: Bool {
        isHungUp || isInvalid || hasError
    }
}

package struct LinuxReactorBatch: Sendable, Equatable {
    package let events: [LinuxReactorEvent]
    package let didReachDeadline: Bool
    package let wasExplicitlyWoken: Bool
    /// The reactor intentionally left CQ work for the next host turn.
    package let didExhaustCompletionBudget: Bool
    /// Dispatch-source wake to resumed-main-actor latency for this batch.
    package let executorResumeLatencyNanoseconds: UInt64?

    package init(
        events: [LinuxReactorEvent],
        didReachDeadline: Bool,
        wasExplicitlyWoken: Bool,
        didExhaustCompletionBudget: Bool = false,
        executorResumeLatencyNanoseconds: UInt64? = nil
    ) {
        self.events = events
        self.didReachDeadline = didReachDeadline
        self.wasExplicitlyWoken = wasExplicitlyWoken
        self.didExhaustCompletionBudget = didExhaustCompletionBudget
        self.executorResumeLatencyNanoseconds = executorResumeLatencyNanoseconds
    }
}

package struct LinuxReactorMetrics: Sendable, Equatable {
    package let waitCalls: UInt64
    package let batchesReturned: UInt64
    package let pollsPrepared: UInt64
    package let cancellationsPrepared: UInt64
    package let submissionCalls: UInt64
    package let requestsSubmitted: UInt64
    package let completionsConsumed: UInt64
    package let cancellationCompletions: UInt64
    package let staleCompletionsRejected: UInt64
    package let completionBudgetExhaustions: UInt64
    package let completionSourceWakeups: UInt64
    package let coalescedCompletionSignals: UInt64
    package let immediateContinuationResumes: UInt64
    package let explicitWakeRequests: UInt64
    package let controlSignalWrites: UInt64
    package let coalescedControlWakeRequests: UInt64
    package let controlSignalWriteFailures: UInt64
    package let maximumExecutorResumeLatencyNanoseconds: UInt64
    package let activeRegistrations: UInt64
    package let activeContexts: UInt64
}

private func incrementSaturating(
    _ value: inout UInt64,
    by amount: UInt64 = 1
) {
    let sum = value.addingReportingOverflow(amount)
    value = sum.overflow ? .max : sum.partialValue
}

package enum LinuxHostReactorError: Error, Sendable, Equatable,
    CustomStringConvertible
{
    case system(operation: String, code: Int32)
    case duplicateToken(UInt64)
    case reservedToken(UInt64)
    case invalidInterest(token: UInt64, fileDescriptor: Int32, events: Int16)
    case cancelled
    case stopped

    package var description: String {
        switch self {
        case .system(let operation, let code):
            return "\(operation) failed (\(code))"
        case .duplicateToken(let token):
            return "duplicate reactor token \(token)"
        case .reservedToken(let token):
            return "reactor token \(token) is reserved"
        case .invalidInterest(let token, let descriptor, let events):
            return "invalid reactor interest token=\(token) fd=\(descriptor) events=\(events)"
        case .cancelled:
            return "reactor wait was cancelled"
        case .stopped:
            return "reactor is stopped"
        }
    }
}

enum LinuxReactorFaultPoint: Sendable, Hashable {
    case controlWrite
    case controlRead
    case preparePoll
    case prepareCancellation
    case submit
    case programTimer
}

/// Deterministic syscall/SQ fault schedule used by the reactor tests. Production
/// construction has no schedule, so the only hot-path cost is one predictable
/// nil check at each kernel boundary.
struct LinuxReactorFaultPlan: Sendable {
    private var failures: [LinuxReactorFaultPoint: [Int: Int32]]
    private var attempts: [LinuxReactorFaultPoint: Int] = [:]

    init(failures: [LinuxReactorFaultPoint: [Int: Int32]]) {
        self.failures = failures
    }

    mutating func failureCode(
        at point: LinuxReactorFaultPoint
    ) -> Int32? {
        let attempt = (attempts[point] ?? 0) + 1
        attempts[point] = attempt
        return failures[point]?[attempt]
    }
}

struct LinuxReactorRegistrationRecord: Sendable, Equatable {
    var fileDescriptor: Int32
    var events: Int16
    var mode: LinuxReactorPollMode
    var context: UInt64?
}

struct LinuxReactorCompletionSnapshot: Sendable, Equatable {
    var context: UInt64
    var result: Int32
    var willContinue: Bool
}

enum LinuxReactorCompletionResolution: Sendable, Equatable {
    case active(token: UInt64, result: Int32)
    case cancellation
    case stale
}

/// The authoritative context-generation ledger. Keeping this independent from
/// io_uring makes stale/cancel/multishot behavior model-testable without a
/// kernel race while production still uses direct, statically typed IORing calls.
struct LinuxReactorContextLedger: Sendable {
    private var tokenByContext: [UInt64: UInt64] = [:]

    var count: Int { tokenByContext.count }

    mutating func bind(context: UInt64, to token: UInt64) {
        precondition(context != 0)
        precondition(tokenByContext.updateValue(token, forKey: context) == nil)
    }

    mutating func removeAll() {
        tokenByContext.removeAll()
    }

    mutating func resolve(
        _ completion: LinuxReactorCompletionSnapshot,
        registrations: inout [UInt64: LinuxReactorRegistrationRecord]
    ) -> LinuxReactorCompletionResolution {
        guard completion.context != 0 else { return .cancellation }
        guard let token = tokenByContext[completion.context] else {
            return .stale
        }
        if !completion.willContinue {
            tokenByContext.removeValue(forKey: completion.context)
        }
        guard var registration = registrations[token],
            registration.context == completion.context
        else {
            return completion.result == -ECANCELED ? .cancellation : .stale
        }
        if !completion.willContinue {
            registration.context = nil
            registrations[token] = registration
        }
        if completion.result == -ECANCELED { return .cancellation }
        return .active(token: token, result: completion.result)
    }
}

private final class ReactorWaitSignal: Sendable {
    private struct State: ~Copyable {
        var pending = false
        var continuation: Continuation<UInt64?, Never>?
        var completionSourceWakeups: UInt64 = 0
        var coalescedSignals: UInt64 = 0
        var immediateResumes: UInt64 = 0
    }

    struct Snapshot {
        var completionSourceWakeups: UInt64
        var coalescedSignals: UInt64
        var immediateResumes: UInt64
    }

    private let state = Lock(State())

    private func install(
        _ continuation: consuming Continuation<UInt64?, Never>
    ) -> Continuation<UInt64?, Never>? {
        var transfer = Optional(consume continuation)
        return state.withLock { state in
            switch transfer.take() {
            case .some(let continuation):
                if state.pending {
                    state.pending = false
                    incrementSaturating(&state.immediateResumes)
                    return .some(consume continuation)
                }
                precondition(
                    state.continuation == nil,
                    "LinuxHostReactor supports one waiter")
                state.continuation = consume continuation
                return .none
            case .none:
                preconditionFailure(
                    "LinuxHostReactor continuation transfer was empty")
            }
        }
    }

    // Resume the suspended reactor directly on its owner. A nonisolated
    // wait can enqueue a worker job before returning to the main actor.
    @MainActor
    func wait() async -> UInt64? {
        await withContinuation(of: UInt64?.self) { continuation in
            let resumeImmediately = install(consume continuation)
            switch consume resumeImmediately {
            case .some(let continuation):
                // The completion arrived before the actor actually suspended,
                // so there is no executor-resume latency to report.
                continuation.resume(returning: nil)
            case .none:
                break
            }
        }
    }

    func signal(measureExecutorResume: Bool = false) {
        let timestampNanoseconds =
            measureExecutorResume
            ? reactorMonotonicNowNanoseconds()
            : nil
        let continuation: Continuation<UInt64?, Never>? = state.withLock { state in
            if measureExecutorResume {
                incrementSaturating(&state.completionSourceWakeups)
            }
            guard state.continuation != nil else {
                if state.pending {
                    incrementSaturating(&state.coalescedSignals)
                }
                state.pending = true
                return .none
            }
            return state.continuation.take()
        }
        switch consume continuation {
        case .some(let continuation):
            continuation.resume(returning: timestampNanoseconds)
        case .none:
            break
        }
    }

    func snapshot() -> Snapshot {
        state.withLock { state in
            Snapshot(
                completionSourceWakeups: state.completionSourceWakeups,
                coalescedSignals: state.coalescedSignals,
                immediateResumes: state.immediateResumes)
        }
    }
}

private func makeCompletionEventHandler(
    fileDescriptor: Int32,
    waitSignal: ReactorWaitSignal
) -> DispatchWorkItem {
    DispatchWorkItem {
        while nucleus_linux_reactor_drain_counter(fileDescriptor) > 0 {}
        waitSignal.signal(measureExecutorResume: true)
    }
}

/// Bridges DispatchSource's asynchronous cancellation handler into the
/// reactor's structured-concurrency shutdown boundary.
private final class ReactorShutdownSignal: Sendable {
    private struct State {
        var isComplete = false
        var continuations: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Lock(State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeImmediately = state.withLock { state in
                guard !state.isComplete else { return true }
                state.continuations.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    func complete() {
        let continuations = state.withLock { state in
            guard !state.isComplete else {
                return [CheckedContinuation<Void, Never>]()
            }
            state.isComplete = true
            let continuations = state.continuations
            state.continuations.removeAll(keepingCapacity: false)
            return continuations
        }
        for continuation in continuations {
            continuation.resume()
        }
    }
}

private func makeCloseHandler(
    fileDescriptor: Int32,
    shutdownSignal: ReactorShutdownSignal
) -> DispatchWorkItem {
    DispatchWorkItem {
        _ = Glibc.close(fileDescriptor)
        shutdownSignal.complete()
    }
}

/// Serializes cross-thread eventfd writes with close so a late wake can never
/// write through a recycled descriptor number after reactor teardown.
private final class ReactorControlSignal: Sendable {
    private struct State {
        var faults: LinuxReactorFaultPlan?
        var failure: LinuxHostReactorError?
        var isOpen = true
        var isPending = false
        var wakeRequests: UInt64 = 0
        var writes: UInt64 = 0
        var coalescedRequests: UInt64 = 0
        var writeFailures: UInt64 = 0
    }

    struct Snapshot {
        var wakeRequests: UInt64
        var writes: UInt64
        var coalescedRequests: UInt64
        var writeFailures: UInt64
    }

    private let fileDescriptor: Int32
    private let state: Lock<State>

    init(fileDescriptor: Int32, faults: LinuxReactorFaultPlan?) {
        self.fileDescriptor = fileDescriptor
        state = Lock(State(faults: faults))
    }

    var failure: LinuxHostReactorError? { state.withLock { $0.failure } }

    // Never resume a waiter under the descriptor lock. Only a failed
    // write needs the independent continuation wake.
    func signal() -> Bool {
        state.withLock { state in
            incrementSaturating(&state.wakeRequests)
            guard state.isOpen, state.failure == nil else { return true }
            if state.isPending {
                incrementSaturating(&state.coalescedRequests)
                return true
            }
            state.isPending = true
            incrementSaturating(&state.writes)
            let result =
                state.faults?.failureCode(at: .controlWrite)
                ?? nucleus_linux_reactor_signal(fileDescriptor)
            if result != 0 {
                state.isPending = false
                incrementSaturating(&state.writeFailures)
                state.failure = .system(operation: "writing reactor control eventfd", code: result)
                return false
            }
            return true
        }
    }

    func drain() -> Int32 {
        state.withLock { state in
            guard state.isOpen else { return 0 }
            // A single non-semaphore eventfd read consumes the full count.
            let result =
                state.faults?.failureCode(at: .controlRead)
                ?? nucleus_linux_reactor_drain_counter(fileDescriptor)
            state.isPending = false
            return result
        }
    }

    func close() {
        state.withLock { state in
            guard state.isOpen else { return }
            state.isOpen = false
            state.isPending = false
            _ = Glibc.close(fileDescriptor)
        }
    }

    func snapshot() -> Snapshot {
        state.withLock { state in
            Snapshot(
                wakeRequests: state.wakeRequests,
                writes: state.writes,
                coalescedRequests: state.coalescedRequests,
                writeFailures: state.writeFailures)
        }
    }

    deinit {
        close()
    }
}

/// Single-owner io_uring reactor with an awaitable completion boundary.
///
/// All ring mutation and CQ consumption stays on the main actor. The dispatch
/// source only drains the kernel's completion eventfd and resumes the suspended
/// actor task; it never touches the ring or host state.
@MainActor
package final class LinuxHostReactor {
    private static let controlToken = UInt64.max
    private static let timerToken = UInt64.max - 1
    private static let requestablePollEvents = UInt16(
        truncatingIfNeeded:
            POLLIN | POLLPRI | POLLOUT | POLLRDNORM | POLLRDBAND
            | POLLWRNORM | POLLWRBAND)

    private struct BatchBuilder {
        var events: [LinuxReactorEvent] = []
        var didReachDeadline = false
        var wasExplicitlyWoken = false
    }

    private struct Counters {
        var waitCalls: UInt64 = 0
        var batchesReturned: UInt64 = 0
        var pollsPrepared: UInt64 = 0
        var cancellationsPrepared: UInt64 = 0
        var submissionCalls: UInt64 = 0
        var requestsSubmitted: UInt64 = 0
        var completionsConsumed: UInt64 = 0
        var cancellationCompletions: UInt64 = 0
        var staleCompletionsRejected: UInt64 = 0
        var completionBudgetExhaustions: UInt64 = 0
        var maximumExecutorResumeLatencyNanoseconds: UInt64 = 0
    }

    /// Optional solely so shutdown can destroy the noncopyable RAII ring before
    /// the reactor itself leaves scope.
    private var ring: IORing?
    private let controlSignal: ReactorControlSignal
    private let controlFileDescriptor: Int32
    private let completionFileDescriptor: Int32
    private let timerFileDescriptor: Int32
    private let waitSignal: ReactorWaitSignal
    private let shutdownSignal: ReactorShutdownSignal
    private let completionSource: any DispatchSourceRead
    private var registrations: [UInt64: LinuxReactorRegistrationRecord] = [:]
    private var contextLedger = LinuxReactorContextLedger()
    private var nextContext: UInt64 = 1
    private var preparedRequestCount = 0
    private var isStopped = false
    private var failure: LinuxHostReactorError?
    private let completionBudget: Int
    /// One CQE consumed only to prove that the prior host turn hit real backlog.
    /// Processing waits until the next turn, after its desired interests have
    /// been reconciled, so a one-shot poll cannot re-arm before its event is
    /// returned and a removed/replaced token cannot leak a stale event.
    private var deferredCompletion: LinuxReactorCompletionSnapshot?
    private var counters = Counters()
    private var faultPlan: LinuxReactorFaultPlan?

    package convenience init(
        queueDepth: UInt32 = 256,
        completionBudget: Int = 256
    ) throws(LinuxHostReactorError) {
        try self.init(
            queueDepth: queueDepth,
            completionBudget: completionBudget,
            faultPlan: nil)
    }

    init(
        queueDepth: UInt32,
        completionBudget: Int,
        faultPlan: LinuxReactorFaultPlan?
    ) throws(LinuxHostReactorError) {
        precondition(completionBudget > 0, "completion budget must be positive")
        let completionFD = nucleus_linux_reactor_create_event_fd()
        guard completionFD >= 0 else {
            throw .system(
                operation: "creating io_uring completion eventfd",
                code: completionFD)
        }
        var closeCompletionFD = true
        defer { if closeCompletionFD { _ = Glibc.close(completionFD) } }

        let controlFD = nucleus_linux_reactor_create_event_fd()
        guard controlFD >= 0 else {
            throw .system(
                operation: "creating reactor control eventfd",
                code: controlFD)
        }
        var closeControlFD = true
        defer { if closeControlFD { _ = Glibc.close(controlFD) } }

        let timerFD = nucleus_linux_reactor_create_timer_fd()
        guard timerFD >= 0 else {
            throw .system(
                operation: "creating reactor timerfd",
                code: timerFD)
        }
        var closeTimerFD = true
        defer { if closeTimerFD { _ = Glibc.close(timerFD) } }

        let ring: IORing
        do {
            // MainActor serializes ring mutation. Under `LinuxMainRunLoop` its
            // jobs all run on the main thread, but a process that drives the
            // main actor through `dispatchMain()`, as an async test runner
            // does, resumes them on different Linux tasks after suspension.
            // IORING_SETUP_SINGLE_ISSUER promises the kernel a stable task
            // identity, so using it here would make a valid actor hop fail the
            // next io_uring_enter with EEXIST.
            ring = try IORing(queueDepth: queueDepth)
        } catch let error {
            throw .system(
                operation: "creating io_uring",
                code: -Int32(error.rawValue))
        }
        self.ring = consume ring
        do {
            try self.ring!.registerEventFD(
                FileDescriptor(rawValue: completionFD))
        } catch {
            throw .system(
                operation: "registering io_uring completion eventfd",
                code: -Int32(error.rawValue))
        }

        let waitSignal = ReactorWaitSignal()
        let shutdownSignal = ReactorShutdownSignal()
        let source = DispatchSource.makeReadSource(
            fileDescriptor: completionFD,
            queue: DispatchQueue(
                label: "org.nucleus.linux-reactor.completions",
                qos: .userInteractive))
        source.setEventHandler(
            handler: makeCompletionEventHandler(
                fileDescriptor: completionFD,
                waitSignal: waitSignal))
        source.activate()

        self.controlSignal = ReactorControlSignal(fileDescriptor: controlFD, faults: faultPlan)
        self.controlFileDescriptor = controlFD
        self.completionFileDescriptor = completionFD
        self.timerFileDescriptor = timerFD
        self.waitSignal = waitSignal
        self.shutdownSignal = shutdownSignal
        self.completionSource = source
        self.completionBudget = completionBudget
        self.faultPlan = faultPlan
        closeCompletionFD = false
        closeControlFD = false
        closeTimerFD = false
    }

    isolated deinit {
        beginShutdown()
    }

    /// Interrupt an outstanding wait. Safe from renderer, JS, and other worker
    /// threads. Eventfd coalesces repeated requests until the actor drains it.
    package nonisolated func wake() {
        if !controlSignal.signal() { waitSignal.signal() }
    }

    package var metrics: LinuxReactorMetrics {
        let wait = waitSignal.snapshot()
        let control = controlSignal.snapshot()
        return LinuxReactorMetrics(
            waitCalls: counters.waitCalls,
            batchesReturned: counters.batchesReturned,
            pollsPrepared: counters.pollsPrepared,
            cancellationsPrepared: counters.cancellationsPrepared,
            submissionCalls: counters.submissionCalls,
            requestsSubmitted: counters.requestsSubmitted,
            completionsConsumed: counters.completionsConsumed,
            cancellationCompletions: counters.cancellationCompletions,
            staleCompletionsRejected: counters.staleCompletionsRejected,
            completionBudgetExhaustions: counters.completionBudgetExhaustions,
            completionSourceWakeups: wait.completionSourceWakeups,
            coalescedCompletionSignals: wait.coalescedSignals,
            immediateContinuationResumes: wait.immediateResumes,
            explicitWakeRequests: control.wakeRequests,
            controlSignalWrites: control.writes,
            coalescedControlWakeRequests: control.coalescedRequests,
            controlSignalWriteFailures: control.writeFailures,
            maximumExecutorResumeLatencyNanoseconds:
                counters.maximumExecutorResumeLatencyNanoseconds,
            activeRegistrations: UInt64(registrations.count),
            activeContexts: UInt64(contextLedger.count))
    }

    package func wait(
        interests: [LinuxReactorInterest],
        timeoutNanoseconds: UInt64?
    ) async throws(LinuxHostReactorError) -> LinuxReactorBatch {
        incrementSaturating(&counters.waitCalls)
        guard !Task.isCancelled else { throw .cancelled }
        if let failure { throw failure }
        guard !isStopped else { throw .stopped }

        do {
            try reconcile(interests)
            try programTimer(relativeNanoseconds: timeoutNanoseconds)
            try ensureInternalRegistrations()
            try submitPreparedRequests()
        } catch let error {
            fail(error)
            throw error
        }

        var executorResumeLatencyNanoseconds: UInt64?
        while true {
            if let error = controlSignal.failure {
                fail(error)
                throw error
            }
            if let failure { throw failure }
            guard !isStopped else { throw .stopped }
            let batch = drainCompletions(
                executorResumeLatencyNanoseconds:
                    executorResumeLatencyNanoseconds)
            if let failure { throw failure }
            if Task.isCancelled { throw .cancelled }
            if !batch.events.isEmpty
                || batch.didReachDeadline
                || batch.wasExplicitlyWoken
                || batch.didExhaustCompletionBudget
            {
                incrementSaturating(&counters.batchesReturned)
                return batch
            }
            await withTaskCancellationHandler {
                let signaledAtNanoseconds = await waitSignal.wait()
                if let signaledAtNanoseconds,
                    signaledAtNanoseconds != 0
                {
                    let resumedAtNanoseconds =
                        reactorMonotonicNowNanoseconds()
                    executorResumeLatencyNanoseconds =
                        resumedAtNanoseconds >= signaledAtNanoseconds
                        ? resumedAtNanoseconds - signaledAtNanoseconds
                        : 0
                    counters.maximumExecutorResumeLatencyNanoseconds = max(
                        counters.maximumExecutorResumeLatencyNanoseconds,
                        executorResumeLatencyNanoseconds ?? 0)
                }
            } onCancel: {
                self.wake()
            }
            if Task.isCancelled {
                throw .cancelled
            }
        }
    }

    /// Stops the reactor and returns only after its ring, kernel descriptors,
    /// and dispatch-source event handler are no longer live.
    package func shutdown() async {
        beginShutdown()
        await shutdownSignal.wait()
    }

    private func beginShutdown() {
        guard !isStopped else { return }
        isStopped = true
        waitSignal.signal()
        try? ring!.unregisterEventFD()
        ring = nil
        completionSource.setCancelHandler(
            handler: makeCloseHandler(
                fileDescriptor: completionFileDescriptor,
                shutdownSignal: shutdownSignal))
        completionSource.cancel()
        controlSignal.close()
        _ = Glibc.close(timerFileDescriptor)
        registrations.removeAll()
        contextLedger.removeAll()
    }

    private func fail(_ error: LinuxHostReactorError) {
        failure = error
        waitSignal.signal()
    }

    private func reconcile(
        _ interests: [LinuxReactorInterest]
    ) throws(LinuxHostReactorError) {
        var desired: [UInt64: LinuxReactorInterest] = [:]
        desired.reserveCapacity(interests.count + 2)
        for interest in interests {
            guard interest.token != Self.controlToken,
                interest.token != Self.timerToken
            else { throw .reservedToken(interest.token) }
            let eventBits = UInt16(bitPattern: interest.events)
            guard interest.fileDescriptor >= 0,
                interest.events > 0,
                eventBits & ~Self.requestablePollEvents == 0
            else {
                throw .invalidInterest(
                    token: interest.token,
                    fileDescriptor: interest.fileDescriptor,
                    events: interest.events)
            }
            guard desired.updateValue(interest, forKey: interest.token) == nil
            else { throw .duplicateToken(interest.token) }
        }

        let removedTokens = registrations.keys.filter {
            $0 != Self.controlToken && $0 != Self.timerToken
                && desired[$0] == nil
        }
        for token in removedTokens {
            try removeRegistration(token: token)
        }

        for (token, interest) in desired {
            if let existing = registrations[token],
                existing.fileDescriptor == interest.fileDescriptor,
                existing.events == interest.events,
                existing.mode == interest.mode
            {
                if existing.context == nil {
                    try arm(token: token)
                }
                continue
            }
            if registrations[token] != nil {
                try removeRegistration(token: token)
            }
            registrations[token] = LinuxReactorRegistrationRecord(
                fileDescriptor: interest.fileDescriptor,
                events: interest.events,
                mode: interest.mode,
                context: nil)
            try arm(token: token)
        }
    }

    private func ensureInternalRegistrations() throws(LinuxHostReactorError) {
        if registrations[Self.controlToken] == nil {
            registrations[Self.controlToken] = LinuxReactorRegistrationRecord(
                fileDescriptor: controlFileDescriptor,
                events: Int16(POLLIN),
                mode: .multishot,
                context: nil)
        }
        if registrations[Self.timerToken] == nil {
            registrations[Self.timerToken] = LinuxReactorRegistrationRecord(
                fileDescriptor: timerFileDescriptor,
                events: Int16(POLLIN),
                mode: .multishot,
                context: nil)
        }
        if registrations[Self.controlToken]?.context == nil {
            try arm(token: Self.controlToken)
        }
        if registrations[Self.timerToken]?.context == nil {
            try arm(token: Self.timerToken)
        }
    }

    private func arm(token: UInt64) throws(LinuxHostReactorError) {
        guard var registration = registrations[token],
            registration.context == nil
        else { return }
        let context = allocateContext()
        try preparePoll(
            fileDescriptor: registration.fileDescriptor,
            events: registration.events,
            isMultiShot: registration.mode == .multishot,
            context: context)
        registration.context = context
        registrations[token] = registration
        contextLedger.bind(context: context, to: token)
    }

    private func removeRegistration(
        token: UInt64
    ) throws(LinuxHostReactorError) {
        guard let registration = registrations.removeValue(forKey: token)
        else { return }
        guard let context = registration.context else { return }
        try prepareCancellation(matchingContext: context)
    }

    private func preparePoll(
        fileDescriptor: Int32,
        events: Int16,
        isMultiShot: Bool,
        context: UInt64
    ) throws(LinuxHostReactorError) {
        func makeRequest() -> IORing.Request {
            IORing.Request.pollAdd(
                FileDescriptor(rawValue: fileDescriptor),
                events: IORing.Request.PollEvents(
                    rawValue: UInt32(UInt16(bitPattern: events))),
                isMultiShot: isMultiShot,
                context: context)
        }
        if injectedFailure(at: .preparePoll) == nil,
            ring!.prepare(request: makeRequest())
        {
            recordPreparedPoll()
            return
        }
        try submitPreparedRequests()
        guard injectedFailure(at: .preparePoll) == nil,
            ring!.prepare(request: makeRequest())
        else {
            throw .system(operation: "preparing io_uring poll", code: -ENOSPC)
        }
        recordPreparedPoll()
    }

    private func prepareCancellation(
        matchingContext context: UInt64
    ) throws(LinuxHostReactorError) {
        if injectedFailure(at: .prepareCancellation) == nil,
            ring!.prepare(
                request: .cancel(
                    .first,
                    matchingContext: context))
        {
            recordPreparedCancellation()
            return
        }
        try submitPreparedRequests()
        guard injectedFailure(at: .prepareCancellation) == nil,
            ring!.prepare(
                request: .cancel(
                    .first,
                    matchingContext: context))
        else {
            throw .system(
                operation: "preparing io_uring poll cancellation",
                code: -ENOSPC)
        }
        recordPreparedCancellation()
    }

    private func submitPreparedRequests() throws(LinuxHostReactorError) {
        guard preparedRequestCount > 0 else { return }
        if let code = injectedFailure(at: .submit) {
            throw .system(
                operation: "submitting io_uring requests",
                code: code)
        }
        do {
            try ring!.submitPreparedRequests()
            incrementSaturating(&counters.submissionCalls)
            incrementSaturating(
                &counters.requestsSubmitted,
                by: UInt64(preparedRequestCount))
            preparedRequestCount = 0
        } catch let error {
            throw .system(
                operation: "submitting io_uring requests",
                code: -Int32(error.rawValue))
        }
    }

    private func recordPreparedPoll() {
        preparedRequestCount += 1
        incrementSaturating(&counters.pollsPrepared)
    }

    private func recordPreparedCancellation() {
        preparedRequestCount += 1
        incrementSaturating(&counters.cancellationsPrepared)
    }

    private func programTimer(
        relativeNanoseconds: UInt64?
    ) throws(LinuxHostReactorError) {
        if let code = injectedFailure(at: .programTimer) {
            throw .system(operation: "programming reactor timer", code: code)
        }
        let result = nucleus_linux_reactor_program_timer(
            timerFileDescriptor,
            relativeNanoseconds ?? 0,
            relativeNanoseconds == nil ? 0 : 1)
        guard result == 0 else {
            throw .system(operation: "programming reactor timer", code: result)
        }
    }

    private func drainCompletions(
        executorResumeLatencyNanoseconds: UInt64?
    ) -> LinuxReactorBatch {
        var batch = BatchBuilder()
        var consumed = 0
        if let deferredCompletion {
            self.deferredCompletion = nil
            consumed = 1
            process(deferredCompletion, into: &batch)
        }
        while consumed < completionBudget,
            let completion = ring!.tryConsumeCompletion()
        {
            consumed += 1
            incrementSaturating(&counters.completionsConsumed)
            process(
                LinuxReactorCompletionSnapshot(
                    context: completion.context,
                    result: completion.result,
                    willContinue: completion.flags.contains(.moreCompletions)),
                into: &batch)
        }

        var didExhaustCompletionBudget = false
        if consumed == completionBudget,
            let completion = ring!.tryConsumeCompletion()
        {
            // Consume one CQE to distinguish an exactly-full batch from actual
            // backlog. Its observable outcome and registration transition are
            // both held for the next host turn.
            incrementSaturating(&counters.completionsConsumed)
            deferredCompletion = LinuxReactorCompletionSnapshot(
                context: completion.context,
                result: completion.result,
                willContinue: completion.flags.contains(.moreCompletions))
            didExhaustCompletionBudget = true
            incrementSaturating(&counters.completionBudgetExhaustions)
        }
        return LinuxReactorBatch(
            events: batch.events,
            didReachDeadline: batch.didReachDeadline,
            wasExplicitlyWoken: batch.wasExplicitlyWoken,
            didExhaustCompletionBudget: didExhaustCompletionBudget,
            executorResumeLatencyNanoseconds:
                executorResumeLatencyNanoseconds)
    }

    private func process(
        _ completion: LinuxReactorCompletionSnapshot,
        into batch: inout BatchBuilder
    ) {
        let resolution = contextLedger.resolve(
            completion, registrations: &registrations)
        switch resolution {
        case .cancellation:
            incrementSaturating(&counters.cancellationCompletions)
            return
        case .stale:
            incrementSaturating(&counters.staleCompletionsRejected)
            return
        case .active(let token, let result):
            if result < 0,
                token == Self.controlToken || token == Self.timerToken
            {
                fail(
                    .system(
                        operation: token == Self.controlToken
                            ? "polling reactor control eventfd"
                            : "polling reactor timerfd",
                        code: result))
                return
            }
            if token == Self.controlToken {
                let read = controlSignal.drain()
                if read < 0 {
                    fail(.system(operation: "reading reactor control eventfd", code: read))
                } else if read > 0 {
                    batch.wasExplicitlyWoken = true
                }
            } else if token == Self.timerToken {
                drainCounterDescriptor(timerFileDescriptor)
                batch.didReachDeadline = true
            } else {
                batch.events.append(
                    LinuxReactorEvent(
                        token: token,
                        result: result))
            }
        }
    }

    private func drainCounterDescriptor(_ descriptor: Int32) {
        while nucleus_linux_reactor_drain_counter(descriptor) > 0 {}
    }

    private func allocateContext() -> UInt64 {
        let context = nextContext
        nextContext &+= 1
        precondition(nextContext != 0, "io_uring context space exhausted")
        return context
    }

    private func injectedFailure(
        at point: LinuxReactorFaultPoint
    ) -> Int32? {
        faultPlan?.failureCode(at: point)
    }
}
#endif
