import Dispatch
import Glibc
import NucleusSynchronization
import WaylandSocketC

/// Completion ownership stays with the scheduler. Workers never wait for
/// actor progress and never look up protocol objects.
@MainActor
final class ShmWorkers: WaylandScheduler.Source {
    @MainActor final class Ticket {
        fileprivate var cancelled = false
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
        let result: Result<Image, ShmFailure>
        // On display shutdown the actor may drop its job table before a
        // worker stops. Keep both reservations and backing until then.
        let operation: WaylandCharge
        let storage: WaylandCharge
        let pool: ShmPool?
    }

    private final class Mailbox: Sendable {
        let fd = eventfd(0, Int32(EFD_CLOEXEC | EFD_NONBLOCK))
        let ready = Lock<[Completion]>([])
        deinit { if fd >= 0 { _ = close(fd) } }

        func post(_ result: Completion) {
            ready.withLock { $0.append(result) }
            while eventfd_write(fd, 1) != 0 && errno == EINTR {}
        }
    }

    private struct Job {
        let client: ObjectIdentifier
        let ticket: Ticket
        let run: @Sendable () -> Completion
        let retire: @MainActor () -> Void
        let finish: @MainActor (Result<Image, ShmFailure>) -> Void
    }

    private let mailbox = Mailbox()
    private var active: [ObjectIdentifier: Job] = [:]
    private var pending: [Job] = []
    private var stopped = false
    var descriptor: Int32 { mailbox.fd }
    var wantsWrite: Bool { false }

    init?(scheduler: WaylandScheduler) {
        guard descriptor >= 0, scheduler.add(self) != nil else { return nil }
    }

    func submit(
        accounts: WaylandAccounts, bytes: Int, pool: ShmPool? = nil,
        retire: @escaping @MainActor () -> Void = {},
        work: @escaping @Sendable () -> Result<[UInt8], ShmFailure>,
        finish: @escaping @MainActor @Sendable (Result<Image, ShmFailure>) -> Void
    ) -> Ticket? {
        guard !stopped, bytes >= 0, let operation = WaylandCharge(accounts, .operations),
            let storage = WaylandCharge(accounts, .snapshots, bytes)
        else { return nil }
        let client = ObjectIdentifier(accounts)
        let ticket = Ticket()
        ticket.workers = self
        pending.append(
            Job(
                client: client, ticket: ticket,
                run: {
                    let result = work().map { Image(pixels: $0, charge: storage) }
                    return Completion(
                        client: client, result: result, operation: operation, storage: storage,
                        pool: pool)
                }, retire: retire, finish: finish))
        pump()
        return ticket
    }

    /// The socket is gone. Invalidate its deliveries before incremental
    /// object cleanup can leave a live protocol owner visible to a worker.
    func cancelAll(_ accounts: WaylandAccounts) {
        let client = ObjectIdentifier(accounts)
        active[client]?.ticket.cancel()
        let tickets = pending.filter { $0.client == client }.map(\.ticket)
        for ticket in tickets { ticket.cancel() }
    }

    private func cancelPending(_ ticket: Ticket) {
        guard let index = pending.firstIndex(where: { $0.ticket === ticket }) else { return }
        let job = pending.remove(at: index)
        job.retire()
    }

    /// One active job per connection preserves read/write order on a
    /// shared pool. Skip blocked clients while retaining global FIFO order.
    private func pump() {
        while active.count < 4,
            let index = pending.firstIndex(where: { active[$0.client] == nil })
        {
            let job = pending.remove(at: index)
            active[job.client] = job
            DispatchQueue.global(qos: .userInitiated).async { [mailbox, run = job.run] in
                mailbox.post(run())
            }
        }
    }

    func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
        -> WaylandScheduler.Wait
    {
        var count: eventfd_t = 0
        while unsafe eventfd_read(descriptor, &count) != 0 && errno == EINTR {}
        while !turn.expired {
            guard let next = mailbox.ready.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
                return .input
            }
            turn.operations -= 1
            guard let job = active.removeValue(forKey: next.client) else { continue }
            job.retire()
            if !job.ticket.cancelled && !stopped { job.finish(next.result) }
            if stopped { return .closed }
            pump()
        }
        return .runnable
    }

    func removed() {
        stopped = true
        pending.removeAll()
        active.removeAll()
    }
}
