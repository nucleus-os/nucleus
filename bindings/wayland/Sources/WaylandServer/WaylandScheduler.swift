import Glibc

/// Each source has one turn per round. A round can span multiple host
/// callbacks. Sources still waiting from the previous callback go first.
@MainActor
final class WaylandScheduler {
    struct Limits {
        var requests = 32
        var readBytes = 16 * 1024
        var writeBytes = 16 * 1024
        var rights = 32
        var accepts = 16
        var operations = 256
        var turn: Duration = .microseconds(500)
        var round: Duration = .milliseconds(2)
    }

    struct Turn {
        var requests: Int
        var readBytes: Int
        var writeBytes: Int
        var rights: Int
        var operations: Int
        var accepts: Int
        let deadline: ContinuousClock.Instant
        var expired: Bool { operations <= 0 || ContinuousClock.now >= deadline }
    }

    enum Wait: Int, Equatable {
        case input, output, storage, acquire, runnable, closed
    }

    struct Observation {
        let token: UInt64
        let round: UInt64
        let ready: ContinuousClock.Instant
        let start: ContinuousClock.Instant
        let duration: Duration
        let wait: Wait
        let requests: Int
        let runnable: Int
    }

    @MainActor
    protocol Source: AnyObject {
        var descriptor: Int32 { get }
        var wantsWrite: Bool { get }
        func service(readable: Bool, writable: Bool, turn: inout Turn) throws -> Wait
        func removed()
    }

    private final class Entry {
        let source: any Source
        let descriptor: Int32
        var queued: ContinuousClock.Instant?
        var generation: UInt64 = 0
        var readable = false
        var writable = false
        var watchingWrite = false
        var paused = false

        @MainActor init(_ source: any Source) {
            self.source = source
            descriptor = source.descriptor
        }
    }

    let descriptors: WaylandDescriptorBudget
    private let poller: WaylandPoller
    private let limits: Limits
    var rightsPerTurn: Int { limits.rights }
    private var last: UInt64 = 0
    private var entries: [UInt64: Entry] = [:]
    private var queue: [UInt64] = []
    private var generation: UInt64 = 0
    private var retiring: [(WaylandObjectTable, WaylandAccounts)] = []
    private var servicing = false
    var observe: ((Observation) -> Void)?
    weak var display: WaylandDisplay?
    var descriptor: Int32 { poller.descriptor }
    var hasRunnableWork: Bool { !queue.isEmpty || !retiring.isEmpty }

    init?(
        limits: Limits = Limits(), descriptors: WaylandDescriptorBudget = WaylandDescriptorBudget(),
        counter: WaylandCounter = WaylandCounter()
    ) {
        guard limits.requests > 0, limits.readBytes > 0, limits.writeBytes > 0,
            (1...WaylandSocket.maximumRights).contains(limits.rights), limits.accepts > 0,
            limits.operations > 0, limits.turn > .zero, limits.round > .zero,
            let poller = WaylandPoller(counter: counter)
        else { return nil }
        self.descriptors = descriptors
        self.poller = poller
        self.limits = limits
    }

    isolated deinit {
        for token in Array(entries.keys) { remove(token) }
        for (objects, accounts) in retiring {
            objects.disconnect()
            accounts.release(.connections)
        }
    }

    func add(_ source: any Source, hangupOnly: Bool = false) -> UInt64? {
        guard last < UInt64.max else { return nil }
        last += 1
        let entry = Entry(source)
        guard poller.watch(entry.descriptor, token: last, hangupOnly: hangupOnly) else {
            return nil
        }
        entries[last] = entry
        return last
    }

    func remove(_ token: UInt64) {
        guard let entry = entries.removeValue(forKey: token) else { return }
        if entry.source === storage { storage = nil }
        poller.remove(entry.descriptor)
        if entry.queued != nil { queue.removeAll { $0 == token } }
        entry.source.removed()
    }

    private func enqueue(_ token: UInt64, _ entry: Entry) {
        guard entry.queued == nil else { return }
        entry.queued = .now
        entry.generation = generation &+ 1
        queue.append(token)
    }

    /// Events produced outside dispatch and worker completions also need
    /// to wake an otherwise sleeping reactor.
    func schedule(_ token: UInt64) throws {
        guard let entry = entries[token] else { return }
        enqueue(token, entry)
        if !servicing { try poller.signal() }
    }

    /// The worker already published a result but failed to wake its own
    /// descriptor. If the scheduler also cannot wake, use the same terminal
    /// path as a failed display dispatch. No client can await this source.
    func recoverStorageWake(_ token: UInt64) {
        do {
            try schedule(token)
        } catch {
            remove(token)
            display?.destroyClients()
        }
    }

    private weak var storage: ShmWorkers?
    private var copyWorkers = 4

    func configureCopyWorkers(_ count: Int) {
        precondition(storage == nil && (2...4).contains(count))
        copyWorkers = count
    }

    /// Supplies the memory snapshots are copied into; nil keeps them in
    /// sealed files.
    var shmStorage: WaylandShmStorageSupplier? {
        didSet { storage?.snapshots.supplier = shmStorage }
    }

    func releaseRetiredStorage(nextFrameIn: Duration?) {
        storage?.releaseRetiredStorage(nextFrameIn: nextFrameIn)
    }

    func stopSnapshots() {
        storage?.snapshots.stop()
    }

    func shmWorkers() -> ShmWorkers? {
        if let storage { return storage }
        guard let workers = ShmWorkers(scheduler: self, workerCount: copyWorkers) else {
            return nil
        }
        workers.snapshots.supplier = shmStorage
        storage = workers
        return workers
    }

    func retire(_ objects: WaylandObjectTable, accounts: WaylandAccounts) {
        objects.scheduleDisconnect()
        storage?.cancelAll(accounts)
        retiring.append((objects, accounts))
        if !servicing {
            do { try poller.signal() } catch { finishRetirements() }
        }
    }

    func finishRetirements() {
        while !retiring.isEmpty {
            let (objects, accounts) = retiring.removeFirst()
            objects.disconnect()
            accounts.release(.connections)
        }
    }

    private func serviceRetirements() {
        let end = ContinuousClock.now + limits.turn
        for _ in 0..<min(retiring.count, 4) {
            let (objects, accounts) = retiring.removeFirst()
            if objects.drain(upTo: 32, deadline: end) {
                accounts.release(.connections)
            } else {
                retiring.append((objects, accounts))
            }
            if ContinuousClock.now >= end { break }
        }
    }

    /// The host can publish events after dispatch. Flush only already
    /// scheduled clients, without reentering input handlers or accepting
    /// another round of connections. The wake remains armed for blocked
    /// writers, continuations and any clients we did not reach.
    func flushClients(until deadline: ContinuousClock.Instant? = nil) {
        guard !servicing, !queue.isEmpty else { return }
        let ceiling = ContinuousClock.now + limits.round
        let end = min(deadline ?? ceiling, ceiling)
        for token in queue {
            guard let client = entries[token]?.source as? WaylandServerConnection,
                !client.wantsWrite
            else { continue }
            let start = ContinuousClock.now
            guard start < end else { break }
            var turn = Turn(
                requests: 0, readBytes: 0, writeBytes: limits.writeBytes,
                rights: limits.rights, operations: limits.operations, accepts: 0,
                deadline: min(end, start + limits.turn))
            client.flushScheduled(turn: &turn)
        }
    }

    func dispatch(until deadline: ContinuousClock.Instant? = nil) throws {
        guard !servicing else { return }
        servicing = true
        defer { servicing = false }
        let ceiling = ContinuousClock.now + limits.round
        let end = min(deadline ?? ceiling, ceiling)
        for event in try poller.ready() {
            guard let entry = entries[event.token] else { continue }
            entry.readable = entry.readable || event.readable
            entry.writable = entry.writable || event.writable
            enqueue(event.token, entry)
        }
        descriptors.beginRound()
        var accepts = limits.accepts
        // Keep the head's round across deadline interruptions. New arrivals
        // and requeued sources join the following round, even when epoll
        // reports them before the unfinished tail gets another callback.
        if let first = queue.first, let head = entries[first] {
            generation = head.generation
        }
        let count = queue.count
        for _ in 0..<count {
            guard let token = queue.first, let entry = entries[token],
                entry.generation == generation, let ready = entry.queued
            else { break }
            queue.removeFirst()
            entry.queued = nil
            let start = ContinuousClock.now
            var turn = Turn(
                requests: limits.requests, readBytes: limits.readBytes,
                writeBytes: limits.writeBytes, rights: limits.rights,
                operations: limits.operations, accepts: accepts,
                deadline: start + limits.turn)
            let readable = entry.readable
            let writable = entry.writable
            entry.readable = false
            entry.writable = false
            let wait: Wait
            do {
                wait = try entry.source.service(readable: readable, writable: writable, turn: &turn)
            } catch {
                remove(token)
                throw error
            }
            accepts = turn.accepts
            if entries[token] === entry {
                let write = entry.source.wantsWrite
                let paused = wait == .storage
                if wait == .closed {
                    remove(token)
                } else if (write != entry.watchingWrite || paused != entry.paused)
                    && !poller.watch(
                        entry.descriptor, token: token, modifying: true, write: write,
                        paused: paused)
                {
                    remove(token)
                } else {
                    entry.watchingWrite = write
                    entry.paused = paused
                    if wait == .runnable { enqueue(token, entry) }
                }
            }
            let observation = Observation(
                token: token, round: generation, ready: ready, start: start,
                duration: start.duration(to: .now), wait: wait,
                requests: limits.requests - turn.requests,
                runnable: queue.count + retiring.count)
            WaylandDiagnostics.turn(observation)
            observe?(observation)
            if ContinuousClock.now >= end { break }
        }
        if !retiring.isEmpty { serviceRetirements() }
        if !queue.isEmpty || !retiring.isEmpty { try poller.signal() }
    }
}
