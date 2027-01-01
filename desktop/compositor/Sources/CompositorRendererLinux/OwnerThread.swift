import CompositorDrmC
import Glibc
internal import BitmeadowSynchronization
import Tracy

/// The thread a renderer or a display device lives on, as the executor of the
/// actor that owns it.
///
/// It runs what it is given in the order given, whoever gives it: an actor's
/// jobs and plain closures share one queue. With nothing left to run it sleeps
/// until more comes, or until what its `turn` waits for.
///
/// LIFETIME: the running thread retains this, so the last job it runs can be
/// the one that releases the actor. `end` lets the thread go once everything
/// given to it ran.
@safe final class OwnerThread: SerialExecutor {
    /// What ends a sleep besides new work.
    struct Wait: Sendable {
        /// Descriptors that turn readable.
        var descriptors: [Int32] = []
        /// How long to sleep at most, in nanoseconds; nil for no limit.
        var timeoutNs: UInt64?
    }

    private enum Work {
        case job(UnownedJob)
        case call(@Sendable () -> Void)
    }

    /// Work and when it was given, which only a trace asks for.
    private struct Given {
        var work: Work
        var ns: UInt64?
    }

    private struct State {
        var work: [Given] = []
        var turn: (@Sendable () -> Wait)?
        /// Whether the thread sleeps or is about to, so new work has to wake
        /// it.
        var sleeping = false
        var ended = false
        var thread: pthread_t?
        /// When the piece of work running now began; nil while the thread
        /// sleeps or is about to.
        var pieceStartedNs: UInt64?
    }

    private enum Next {
        /// With `depth` pieces waiting, this one among them.
        case run(Given, depth: Int, startedNs: UInt64)
        case nothing
        case end
    }

    private let name: String
    private let state = Lock(State())
    private let wakeDescriptor: Int32
    private let depthPlot: String
    private let waitPlot: String

    /// Start a thread named `name`, of which the kernel keeps fifteen bytes.
    /// Nil when the process has no thread or descriptor left.
    init?(name: String) {
        self.name = name
        depthPlot = "swift.owner.\(name).queue_depth"
        waitPlot = "swift.owner.\(name).queue_wait_ns"
        wakeDescriptor = eventfd(0, Int32(EFD_CLOEXEC | EFD_NONBLOCK))
        guard wakeDescriptor >= 0 else { return nil }
        let retained = unsafe Unmanaged.passRetained(self)
        var thread = pthread_t()
        let created = unsafe pthread_create(
            &thread, nil,
            { thread in
                unsafe Unmanaged<OwnerThread>.fromOpaque(thread!).takeRetainedValue().main()
                return nil
            }, retained.toOpaque())
        guard created == 0 else {
            unsafe retained.release()
            return nil
        }
        pthread_detach(thread)
    }

    deinit { if wakeDescriptor >= 0 { close(wakeDescriptor) } }

    /// What the thread does once nothing is left to run and after each sleep
    /// that its wait ended. It names the next wait.
    var turn: (@Sendable () -> Wait)? {
        get { state.withLock { $0.turn } }
        set { state.withLock { $0.turn = newValue } }
    }

    // MARK: Giving it work

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        give(.job(job))
    }

    /// Run `call` after everything given before it.
    func perform(_ call: @escaping @Sendable () -> Void) {
        give(.call(call))
    }

    private func give(_ work: Work) {
        let given = Given(work: work, ns: Trace.enabled ? Self.monotonicNs() : nil)
        signal { $0.work.append(given) }
    }

    /// Let the thread go once it ran everything given to it.
    func end() {
        signal { $0.ended = true }
    }

    /// Change the state, and wake the thread for it where it sleeps.
    private func signal(_ change: (inout State) -> Void) {
        let sleeping = state.withLock { state in
            change(&state)
            defer { state.sleeping = false }
            return state.sleeping
        }
        guard sleeping else { return }
        var count: UInt64 = 1
        _ = unsafe write(wakeDescriptor, &count, MemoryLayout<UInt64>.size)
    }

    /// When the piece of work the thread runs now began, on
    /// `CLOCK_MONOTONIC`: a job, a call or a turn. Nil while it sleeps. A
    /// thread that never sleeps under load still starts a piece for each.
    var busySinceNanoseconds: UInt64? { state.withLock { $0.pieceStartedNs } }

    /// The runtime asks this where code says that it is on the actor.
    func isIsolatingCurrentContext() -> Bool? {
        guard let thread = state.withLock({ $0.thread }) else { return false }
        return pthread_equal(thread, pthread_self()) != 0
    }

    // MARK: The thread

    private func main() {
        _ = name.withCString { unsafe pthread_setname_np(pthread_self(), $0) }
        Trace.setThreadName(name)
        state.withLock { $0.thread = pthread_self() }
        // What to wait for; nil once something ran that can change it.
        var wait: Wait?
        while true {
            // A piece is released before the next one starts, so whoever
            // awaits a later one may count on what it held being gone.
            switch next(sleeping: wait != nil) {
            case .run(let given, let depth, let startedNs):
                if let givenNs = given.ns {
                    Trace.plot(depthPlot, UInt64(depth))
                    Trace.plot(waitPlot, startedNs - min(startedNs, givenNs))
                }
                switch given.work {
                case .job(let job): unsafe job.runSynchronously(on: asUnownedSerialExecutor())
                case .call(let call): call()
                }
                wait = nil
            case .nothing:
                if let known = wait {
                    if sleep(known) { wait = nil }
                } else {
                    wait = turn?() ?? Wait()
                }
            case .end:
                return
            }
        }
    }

    /// The next piece to run, which starts now. A thread that is not about to
    /// sleep takes its turn next.
    private func next(sleeping: Bool) -> Next {
        let nowNs = Self.monotonicNs()
        return state.withLock { state in
            if !state.work.isEmpty {
                state.pieceStartedNs = nowNs
                let depth = state.work.count
                return .run(state.work.removeFirst(), depth: depth, startedNs: nowNs)
            }
            if state.ended {
                state.pieceStartedNs = nil
                return .end
            }
            state.sleeping = sleeping
            state.pieceStartedNs = sleeping ? nil : nowNs
            return .nothing
        }
    }

    private static func monotonicNs() -> UInt64 {
        var now = timespec()
        unsafe clock_gettime(CLOCK_MONOTONIC, &now)
        return UInt64(now.tv_sec) &* 1_000_000_000 &+ UInt64(now.tv_nsec)
    }

    /// Sleep until new work or what `wait` names. Returns false for new work.
    private func sleep(_ wait: Wait) -> Bool {
        let events = Int16(POLLIN)
        var polled = [pollfd(fd: wakeDescriptor, events: events, revents: 0)]
        polled += wait.descriptors.map { pollfd(fd: $0, events: events, revents: 0) }
        if let timeout = wait.timeoutNs {
            var limit = timespec(
                tv_sec: Int(timeout / 1_000_000_000), tv_nsec: Int(timeout % 1_000_000_000))
            _ = unsafe ppoll(&polled, nfds_t(polled.count), &limit, nil)
        } else {
            _ = unsafe ppoll(&polled, nfds_t(polled.count), nil, nil)
        }
        state.withLock { $0.sleeping = false }
        guard polled[0].revents != 0 else { return true }
        var count: UInt64 = 0
        _ = unsafe read(wakeDescriptor, &count, MemoryLayout<UInt64>.size)
        return false
    }
}
