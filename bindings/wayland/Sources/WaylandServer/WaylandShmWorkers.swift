import Dispatch
import Glibc
import BitmeadowSynchronization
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
        fileprivate let storage: ShmStorageHolding
    }

    private struct Completion: Sendable {
        let client: ObjectIdentifier
        let result: Result<[UInt8], ShmFailure>
    }

    private struct Reservation {
        let operation: WaylandCharge
        let storage: ShmStorageHolding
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

    @MainActor
    private final class Job {
        enum Storage {
            /// Waits for credit that storage being freed returns.
            case short(ShmStorageShortage)
            /// Waits for the supplier's memory.
            case asked(ShmStorageRequest)
            case held(ShmStorageHolding)
        }

        let accounts: WaylandAccounts
        let client: ObjectIdentifier
        let need: ShmStorageNeed
        let operation: WaylandCharge
        let pool: ShmPool?
        let ticket = Ticket()
        let retire: @MainActor () -> Void
        let work: @MainActor (ShmStorageHolding) -> ShmThread.Work
        let finish: @MainActor (Result<Image, ShmFailure>) -> Void
        var storage = Storage.short(.client)

        var readsImage: Bool {
            if case .image = need { true } else { false }
        }

        init(
            accounts: WaylandAccounts, need: ShmStorageNeed, operation: WaylandCharge,
            pool: ShmPool?, retire: @escaping @MainActor () -> Void,
            work: @escaping @MainActor (ShmStorageHolding) -> ShmThread.Work,
            finish: @escaping @MainActor (Result<Image, ShmFailure>) -> Void
        ) {
            self.accounts = accounts
            client = ObjectIdentifier(accounts)
            self.need = need
            self.operation = operation
            self.pool = pool
            self.work = work
            self.finish = finish
            self.retire = { [ticket] in
                retire()
                if ticket.cancelled { ticket.cancelledRetirement?() }
                ticket.cancelledRetirement = nil
            }
        }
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
        snapshots.creditReturned = { [weak self] in self?.admitShort() }
    }

    /// An image being copied is for a frame no output's clock knows of yet.
    /// Active jobs include replies the actor has not yet taken from the
    /// mailbox.
    func releaseRetiredStorage(nextFrameIn: Duration?) {
        guard snapshots.hasPendingRetirements else { return }
        if active.values.contains(where: { $0.job.readsImage })
            || pending.contains(where: { $0.readsImage })
        {
            Trace.plot("Wayland staging deferred for read", Int64(1))
            return
        }
        snapshots.releaseRetiredStorage(nextFrameIn: nextFrameIn)
    }

    /// Run `work`, whose client is charged `bytes` until `finish` lets go of
    /// its result.
    func submit(
        accounts: WaylandAccounts, bytes: Int, pool: ShmPool? = nil,
        retire: @escaping @MainActor () -> Void = {},
        work: @escaping @Sendable (ShmReader) -> Result<[UInt8], ShmFailure>,
        finish: @escaping @MainActor @Sendable (Result<Image, ShmFailure>) -> Void
    ) -> Ticket? {
        guard bytes >= 0 else { return nil }
        return enqueue(
            .credit(bytes), for: accounts, pool: pool, retire: retire,
            work: { _ in work }, finish: finish)
    }

    /// Copy the image of `layout` out of `pool` into the snapshot `work`
    /// receives once there is memory for it.
    func read(
        _ layout: ShmLayout, from pool: ShmPool, retire: @escaping @MainActor () -> Void,
        work:
            @escaping @MainActor (WaylandShmSnapshot) ->
            @Sendable (ShmReader) -> Result<
                [UInt8], ShmFailure
            >,
        finish: @escaping @MainActor (Result<WaylandShmSnapshot, ShmFailure>) -> Void
    ) -> Ticket? {
        enqueue(
            .image(layout), for: pool.accounts, pool: pool, retire: retire,
            work: { work($0.image) }, finish: { finish($0.map { $0.storage.image }) })
    }

    private func enqueue(
        _ need: ShmStorageNeed, for accounts: WaylandAccounts, pool: ShmPool?,
        retire: @escaping @MainActor () -> Void,
        work: @escaping @MainActor (ShmStorageHolding) -> ShmThread.Work,
        finish: @escaping @MainActor (Result<Image, ShmFailure>) -> Void
    ) -> Ticket? {
        guard !stopped, !accounts.disconnected,
            let operation = WaylandCharge(accounts, .operations)
        else { return nil }
        let job = Job(
            accounts: accounts, need: need, operation: operation, pool: pool, retire: retire,
            work: work, finish: finish)
        guard admit(job, behind: pending) else { return nil }
        job.ticket.workers = self
        pending.append(job)
        pump()
        return job.ticket
    }

    /// Get `job` its storage, or have it wait for that without holding up
    /// the actor. Returns false when it can never have it.
    private func admit(_ job: Job, behind earlier: [Job]) -> Bool {
        let isBehind = earlier.contains {
            guard case .short(let shortage) = $0.storage else { return false }
            return shortage == .display || $0.client == job.client
        }
        switch snapshots.admit(job.need, for: job.accounts, mayTakeCredit: !isBehind) {
        case .held(let holding): job.storage = .held(holding)
        case .short(let shortage): job.storage = .short(shortage)
        case .refused: return false
        case .asked(let request):
            job.storage = .asked(request)
            request.answered = { [weak self, weak job] image in
                job?.storage = .held(.image(image))
                self?.pump()
            }
        }
        return true
    }

    /// Freed storage returned credit. Offer it to the jobs that wait for
    /// some, oldest first.
    private func admitShort() {
        var waiting: [Job] = []
        var refused: [Job] = []
        for job in pending {
            if case .short = job.storage, !admit(job, behind: waiting) {
                refused.append(job)
            } else {
                waiting.append(job)
            }
        }
        pending = waiting
        pump()
        for job in refused {
            job.retire()
            job.finish(.failure(.exhausted))
        }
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
        giveUp(pending.remove(at: index))
    }

    private func giveUp(_ job: Job) {
        if case .asked(let request) = job.storage { snapshots.abandon(request) }
        job.retire()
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
        while !idle.isEmpty, let (index, holding) = nextJob() {
            let job = pending.remove(at: index)
            let worker = takeWorker(for: job.pool)
            active[job.client] = (job, worker)
            mailbox.reservations[job.client] = Reservation(
                operation: job.operation, storage: holding, pool: job.pool, retire: job.retire)
            worker.submit(job.work(holding)) { [mailbox, client = job.client] result in
                mailbox.post(Completion(client: client, result: result))
            }
        }
    }

    /// The oldest job that can run. A read waiting for its storage lets the
    /// same connection's later reads pass, since neither changes the pool.
    /// A write passes nothing and nothing passes it.
    private func nextJob() -> (index: Int, holding: ShmStorageHolding)? {
        /// The connections with an older job that waits, and whether a read
        /// may pass it.
        var waiting: [ObjectIdentifier: Bool] = [:]
        for (index, job) in pending.enumerated() where active[job.client] == nil {
            let readsPass = waiting[job.client]
            let mayRun = readsPass == nil || (readsPass == true && job.readsImage)
            if mayRun, case .held(let holding) = job.storage { return (index, holding) }
            waiting[job.client] = readsPass != false && job.readsImage
        }
        return nil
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
            guard let (job, worker) = active.removeValue(forKey: next.client),
                case .held(let holding) = job.storage
            else { continue }
            idle.append(worker)
            mailbox.retire(next.client)
            if !job.ticket.cancelled && !stopped {
                job.finish(next.result.map { Image(pixels: $0, storage: holding) })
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
            giveUp(job)
        }
        mailbox.closeDelivery()
    }
}
