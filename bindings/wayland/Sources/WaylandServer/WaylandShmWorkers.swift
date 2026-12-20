import Dispatch
import Glibc
import NucleusSynchronization
import Tracy
import WaylandSocketC

/// A worker has a single slot. The scheduler returns it to the idle
/// stack only after consuming the completion. Stop adds one wakeup so
/// that even a job which has yet to start runs before the thread exits.
private final class ShmThread: Sendable {
    typealias Outcome = Result<[UInt8], ShmFailure>
    typealias Work = @Sendable (ShmReader) -> Outcome
    typealias Post = @Sendable (Outcome) -> Void

    private let slot = Lock<(work: Work, post: Post)?>(nil)
    private let wake = DispatchSemaphore(value: 0)
    private let index: Int
    @MainActor weak var lastClient: WaylandAccounts?

    private init(index: Int) { self.index = index }

    static func start(index: Int) -> ShmThread? {
        let worker = ShmThread(index: index)
        let retained = unsafe Unmanaged.passRetained(worker).toOpaque()
        var thread = pthread_t()
        let result = unsafe pthread_create(
            &thread, nil,
            { pointer in
                // The thread takes the single retain on success. Detach
                // so scheduler shutdown never joins a blocked transfer.
                _ = pthread_detach(pthread_self())
                let worker = unsafe Unmanaged<ShmThread>.fromOpaque(pointer!).takeRetainedValue()
                worker.run()
                return nil
            }, unsafe retained)
        guard result == 0 else {
            unsafe Unmanaged<ShmThread>.fromOpaque(retained).release()
            return nil
        }
        return worker
    }

    func submit(_ work: @escaping Work, post: @escaping Post) {
        slot.withLock { current in
            precondition(current == nil)
            current = (work, post)
        }
        wake.signal()
    }

    func stop() { wake.signal() }

    private func run() {
        let reader = ShmReader(workerIndex: index)
        while let (post, result) = performNext(reader) {
            post(result)
        }
    }

    // Release the worker's copy of the transfer closure before publishing
    // completion. Once signalled, the actor may immediately retire the pool
    // and count its file descriptor and snapshot storage as available.
    private func performNext(_ reader: ShmReader) -> (Post, Outcome)? {
        wake.wait()
        guard let job = slot.withLock({ $0.take() }) else { return nil }
        return (job.post, job.work(reader))
    }
}

/// Completion ownership stays with the scheduler. Workers never wait for
/// actor progress and never look up protocol objects.
@MainActor
final class ShmWorkers: WaylandScheduler.Source {
    @MainActor final class Ticket {
        fileprivate var cancelled = false
        var cancelledRetirement: (@MainActor () -> Void)?
        fileprivate weak var workers: ShmWorkers?

        func cancel() {
            guard !cancelled else { return }
            cancelled = true
            workers?.cancelPending(self)
        }
    }

    struct Image: Sendable {
        let pixels: [UInt8]
        fileprivate let charge: WaylandCharge
    }

    private struct Completion: Sendable {
        let client: ObjectIdentifier
        let result: Result<[UInt8], ShmFailure>
    }

    private struct Reservation {
        let operation: WaylandCharge
        let storage: WaylandCharge
        let pool: ShmPool?
        let retire: @MainActor () -> Void
    }

    private final class Mailbox: Sendable {
        private enum Publication { case closed, pending, wake }
        @MainActor weak var scheduler: WaylandScheduler?
        @MainActor var token: UInt64 = 0
        let counter: WaylandCounter

        init(counter: WaylandCounter) { self.counter = counter }

        // The worker retains this mailbox until it stops, including during
        // display teardown. Only the actor owns the reservations within it.
        // Never put a charge in a dispatch closure or worker result. The
        // worker can drop the last copy after signaling the actor, delaying
        // isolated deinit until an unrelated executor turn.
        @MainActor var reservations: [ObjectIdentifier: Reservation] = [:]
        let fd = eventfd(0, Int32(EFD_CLOEXEC | EFD_NONBLOCK))
        private let ready = Lock<[Completion]?>([])
        deinit { if fd >= 0 { _ = close(fd) } }

        func post(_ result: Completion) {
            let publication = ready.withLock { queue -> Publication in
                guard queue != nil else { return .closed }
                let first = queue?.isEmpty == true
                queue?.append(result)
                return first ? .wake : .pending
            }
            switch publication {
            case .closed:
                // The scheduler no longer has a source to drain. Complete
                // ownership on the actor once this worker has stopped I/O.
                let client = result.client
                Task { @MainActor in self.retire(client) }
            case .pending:
                // The consumer either drains this result or returns runnable.
                return
            case .wake:
                do {
                    try counter.signal(fd)
                } catch {
                    // The mailbox still owns the result. A removed token
                    // cannot address a replacement descriptor.
                    Task { @MainActor in scheduler?.recoverStorageWake(token) }
                }
            }
        }

        func take() -> Completion? {
            ready.withLock { queue in
                guard queue?.isEmpty == false else { return nil }
                return queue?.removeFirst()
            }
        }

        @MainActor func retire(_ client: ObjectIdentifier) {
            reservations.removeValue(forKey: client)?.retire()
        }

        @MainActor func closeDelivery() {
            // Linearize shutdown with post. A completion belongs either
            // to this drain or to the worker's final actor task.
            let clients = ready.withLock { queue in
                defer { queue = nil }
                return queue?.map(\.client) ?? []
            }
            for client in clients { retire(client) }
        }
    }

    private struct Job {
        let client: ObjectIdentifier
        let ticket: Ticket
        let readsSnapshot: Bool
        let reservation: Reservation
        let work: ShmThread.Work
        let finish: @MainActor (Result<Image, ShmFailure>) -> Void
    }

    private let mailbox: Mailbox
    let snapshots = ShmSnapshotCache()
    private var idle: [ShmThread] = []
    private var active: [ObjectIdentifier: (job: Job, worker: ShmThread)] = [:]
    private var pending: [Job] = []
    private var stopped = false
    var descriptor: Int32 { mailbox.fd }
    var wantsWrite: Bool { false }

    init?(
        scheduler: WaylandScheduler, counter: WaylandCounter = WaylandCounter(),
        workerCount: Int = 4
    ) {
        mailbox = Mailbox(counter: counter)
        guard descriptor >= 0 else { return nil }
        for index in 0..<workerCount {
            guard let worker = ShmThread.start(index: index) else {
                for thread in idle { thread.stop() }
                return nil
            }
            idle.append(worker)
        }
        guard let token = scheduler.add(self) else {
            for thread in idle { thread.stop() }
            return nil
        }
        mailbox.scheduler = scheduler
        mailbox.token = token
    }

    /// An output can be idle while its next image is being copied. Active
    /// jobs include replies the actor has not yet taken from the mailbox.
    func releaseRetiredStorage() {
        guard snapshots.hasPendingRetirements else { return }
        if active.values.contains(where: { $0.job.readsSnapshot })
            || pending.contains(where: { $0.readsSnapshot })
        {
            Trace.plot("Wayland staging deferred for read", Int64(1))
            return
        }
        snapshots.releaseRetiredStorage()
    }

    func submit(
        accounts: WaylandAccounts, bytes: Int, pool: ShmPool? = nil,
        readsSnapshot: Bool = false,
        retire: @escaping @MainActor () -> Void = {},
        work: @escaping @Sendable (ShmReader) -> Result<[UInt8], ShmFailure>,
        finish: @escaping @MainActor @Sendable (Result<Image, ShmFailure>) -> Void
    ) -> Ticket? {
        guard !stopped, !accounts.disconnected, bytes >= 0,
            let operation = WaylandCharge(accounts, .operations)
        else { return nil }
        snapshots.reclaim(for: accounts, bytes: bytes)
        guard let storage = WaylandCharge(accounts, .snapshots, bytes) else { return nil }
        let client = ObjectIdentifier(accounts)
        let ticket = Ticket()
        ticket.workers = self
        pending.append(
            Job(
                client: client, ticket: ticket, readsSnapshot: readsSnapshot,
                reservation: Reservation(
                    operation: operation, storage: storage, pool: pool,
                    retire: {
                        retire()
                        if ticket.cancelled { ticket.cancelledRetirement?() }
                        ticket.cancelledRetirement = nil
                    }),
                work: work, finish: finish))
        pump()
        return ticket
    }

    /// The socket is gone. Invalidate its deliveries before incremental
    /// object cleanup can leave a live protocol owner visible to a worker.
    func cancelAll(_ accounts: WaylandAccounts) {
        snapshots.disconnect(accounts)
        let client = ObjectIdentifier(accounts)
        active[client]?.job.ticket.cancel()
        let tickets = pending.filter { $0.client == client }.map(\.ticket)
        for ticket in tickets { ticket.cancel() }
    }

    private func cancelPending(_ ticket: Ticket) {
        guard let index = pending.firstIndex(where: { $0.ticket === ticket }) else { return }
        let job = pending.remove(at: index)
        job.reservation.retire()
    }

    /// Each copier caches one source and two alternating destinations.
    /// Prefer a warm copier, then an unclaimed one. Only idle workers
    /// participate so a cache preference never delays an eligible job.
    private func takeWorker(for pool: ShmPool?) -> ShmThread {
        guard let client = pool?.accounts else { return idle.removeLast() }
        let index =
            idle.lastIndex { $0.lastClient === client }
            ?? idle.lastIndex { $0.lastClient?.disconnected != false }
            ?? idle.index(before: idle.endIndex)
        let worker = idle.remove(at: index)
        worker.lastClient = client
        return worker
    }

    /// One active job per connection preserves read/write order on a
    /// shared pool. Skip blocked clients while retaining global FIFO order.
    private func pump() {
        while !idle.isEmpty,
            let index = pending.firstIndex(where: { active[$0.client] == nil })
        {
            let job = pending.remove(at: index)
            let worker = takeWorker(for: job.reservation.pool)
            active[job.client] = (job, worker)
            mailbox.reservations[job.client] = job.reservation
            worker.submit(job.work) { [mailbox, client = job.client] result in
                mailbox.post(Completion(client: client, result: result))
            }
        }
    }

    func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn) throws
        -> WaylandScheduler.Wait
    {
        try mailbox.counter.drain(descriptor)
        while !turn.expired {
            guard let next = mailbox.take() else {
                return .input
            }
            turn.operations -= 1
            guard let (job, worker) = active.removeValue(forKey: next.client) else { continue }
            idle.append(worker)
            mailbox.retire(next.client)
            if !job.ticket.cancelled && !stopped {
                job.finish(next.result.map { Image(pixels: $0, charge: job.reservation.storage) })
            }
            if stopped { return .closed }
            pump()
        }
        return .runnable
    }

    func removed() {
        stopped = true
        snapshots.stop()
        let queued = pending
        pending.removeAll()
        for worker in idle { worker.stop() }
        idle.removeAll()
        for entry in active.values {
            entry.job.ticket.cancel()
            entry.worker.stop()
        }
        active.removeAll()
        for job in queued {
            job.ticket.cancel()
            job.reservation.retire()
        }
        mailbox.closeDelivery()
    }
}
