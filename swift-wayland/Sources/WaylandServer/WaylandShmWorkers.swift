import Dispatch
import Glibc
import NucleusSynchronization
import WaylandSocketC

/// A worker has a single slot. The scheduler returns it to the idle
/// stack only after consuming the completion. Stop adds one wakeup so
/// that even a job which has yet to start runs before the thread exits.
private final class ShmThread: Sendable {
    private let slot = Lock<(@Sendable (ShmReader) -> Void)?>(nil)
    private let wake = DispatchSemaphore(value: 0)

    static func start() -> ShmThread? {
        let worker = ShmThread()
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

    func submit(_ work: @escaping @Sendable (ShmReader) -> Void) {
        slot.withLock { current in
            precondition(current == nil)
            current = work
        }
        wake.signal()
    }

    func stop() { wake.signal() }

    private func run() {
        let reader = ShmReader()
        while true {
            wake.wait()
            let work = slot.withLock { current in
                defer { current = nil }
                return current
            }
            guard let work else { return }
            work(reader)
        }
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
            let queued = ready.withLock { queue in
                guard queue != nil else { return false }
                queue?.append(result)
                return true
            }
            guard queued else {
                // The scheduler no longer has a source to drain. Complete
                // ownership on the actor once this worker has stopped I/O.
                let client = result.client
                Task { @MainActor in self.retire(client) }
                return
            }
            while eventfd_write(fd, 1) != 0 && errno == EINTR {}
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
        let reservation: Reservation
        let work: @Sendable (ShmReader) -> Result<[UInt8], ShmFailure>
        let finish: @MainActor (Result<Image, ShmFailure>) -> Void
    }

    private let mailbox = Mailbox()
    let snapshots = ShmSnapshotCache()
    private var idle: [ShmThread] = []
    private var active: [ObjectIdentifier: (job: Job, worker: ShmThread)] = [:]
    private var pending: [Job] = []
    private var stopped = false
    var descriptor: Int32 { mailbox.fd }
    var wantsWrite: Bool { false }

    init?(scheduler: WaylandScheduler) {
        guard descriptor >= 0 else { return nil }
        for _ in 0..<4 {
            guard let worker = ShmThread.start() else {
                for thread in idle { thread.stop() }
                return nil
            }
            idle.append(worker)
        }
        guard scheduler.add(self) != nil else {
            for thread in idle { thread.stop() }
            return nil
        }
    }

    func submit(
        accounts: WaylandAccounts, bytes: Int, pool: ShmPool? = nil,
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
                client: client, ticket: ticket,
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

    /// One active job per connection preserves read/write order on a
    /// shared pool. Skip blocked clients while retaining global FIFO order.
    private func pump() {
        while !idle.isEmpty,
            let index = pending.firstIndex(where: { active[$0.client] == nil })
        {
            let job = pending.remove(at: index)
            let worker = idle.removeLast()
            active[job.client] = (job, worker)
            mailbox.reservations[job.client] = job.reservation
            worker.submit {
                [mailbox, client = job.client, work = job.work] reader in
                mailbox.post(Completion(client: client, result: work(reader)))
            }
        }
    }

    func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
        -> WaylandScheduler.Wait
    {
        var count: eventfd_t = 0
        while unsafe eventfd_read(descriptor, &count) != 0 && errno == EINTR {}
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
