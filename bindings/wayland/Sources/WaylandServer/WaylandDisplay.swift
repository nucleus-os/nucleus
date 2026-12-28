import Glibc

/// One scheduler owns listening sockets, accepted clients, storage
/// completions and the descriptor watched by the host's reactor.
@MainActor package final class WaylandDisplay {
    private let scheduler: WaylandScheduler
    private let accounts = WaylandAccounts()
    private let slots = WaylandObjectBudget(limit: 262144)
    let directory: WaylandDirectory
    private let install: (WaylandServerConnection) throws -> Void
    private let serial: () -> UInt32
    private var clients: [WaylandClientID: WaylandServerConnection] = [:]
    private var shm: WaylandGlobalRegistration?

    package init?<
        D: WaylandServerInterface, R: WaylandServerInterface,
        F: WaylandServerInterface, S: WaylandServerInterface
    >(
        display: D.Type, registry: R.Type, fixes: F.Type,
        sharedMemory: WaylandGlobalSpecification<S>
    ) {
        guard let scheduler = WaylandScheduler() else { return nil }
        self.scheduler = scheduler
        let core = WaylandCore<D, R, F>()
        directory = core.directory
        install = core.install
        serial = core.nextSerial
        scheduler.display = self
        shm = WaylandGlobalRegistration(display: self, specification: sharedMemory)
        if shm == nil { return nil }
    }

    /// Supplies the memory each client image is copied into, so that the
    /// display's owner reads it where the copier wrote it. An image waits for
    /// its memory without holding up any other. Nil, or a nil answer, keeps
    /// an image in a sealed file only the display reads.
    package var shmStorage: WaylandShmStorageSupplier? {
        get { scheduler.shmStorage }
        set { scheduler.shmStorage = newValue }
    }

    /// Free one slot of supplied storage set aside when that ends before the
    /// supplier's next frame starts, `nextFrameIn` from now; nil when no
    /// frame is due. Freeing waits for every client image being copied.
    package func releaseRetiredStorage(nextFrameIn: Duration?) {
        scheduler.releaseRetiredStorage(nextFrameIn: nextFrameIn)
    }

    /// Copy no client image any more, and hand all supplied memory back to its
    /// supplier: what nobody reads now, the rest once its last reader lets go.
    package func stopSnapshots() {
        scheduler.stopSnapshots()
    }

    /// Each account's highest charge since the display started beside its
    /// limit, as `account connection/limit display/limit`: what the limits
    /// are checked against after real clients have run.
    package var peakCharges: String {
        let accounts = WaylandAccounts.Item.allCases.map { item in
            "\(item) \(self.accounts.connectionPeak[item])/\(item.limits.client) "
                + "\(self.accounts.peak[item])/\(item.limits.display)"
        }
        let objects = "objects \(slots.connectionPeak)/16384 \(slots.peak)/262144"
        return (accounts + [objects]).joined(separator: ", ")
    }

    package var eventLoopFd: Int32 { scheduler.descriptor }
    package var hasPendingStorage: Bool {
        accounts.used[.operations] > 0 || accounts.used[.fileJobs] > 0
    }
    /// Whether events still wait for a turn or for room in a client's socket.
    package var hasUnsentOutput: Bool { accounts.used[.output] > 0 }
    package var hasRunnableWork: Bool { scheduler.hasRunnableWork }
    package func nextSerial() -> UInt32 { serial() }

    private func listen(_ name: String?) -> String? {
        guard let path = unsafe getenv("XDG_RUNTIME_DIR") else { return nil }
        return WaylandListener.named(
            name, runtime: unsafe String(cString: path), scheduler: scheduler
        ) {
            [weak self] (fd: consuming WaylandOwnedFileDescriptor) in
            _ = self?.adoptClient(fd: fd)
        }?.name
    }

    @discardableResult package func addSocketAuto() -> String? { listen(nil) }
    @discardableResult package func addSocket(named name: String) -> Bool { listen(name) != nil }

    package func adoptClient(
        fd: consuming WaylandOwnedFileDescriptor,
        onDisconnect: (@MainActor (WaylandClientID) -> Void)? = nil
    ) -> WaylandClientID? {
        guard
            let client = WaylandServerConnection(
                socket: fd, scheduler: scheduler, display: accounts, slots: slots)
        else { return nil }
        do { try install(client) } catch { client.close(); return nil }
        clients[client.client] = client
        client.onDisconnect = { [weak self] id in
            self?.clients[id] = nil
            onDisconnect?(id)
        }
        return client.client
    }

    package func listen(
        for owner: WaylandClientID, socket: consuming WaylandOwnedFileDescriptor,
        revoke: consuming WaylandOwnedFileDescriptor,
        admitted: @escaping @MainActor (WaylandClientID) -> Void,
        disconnected: @escaping @MainActor (WaylandClientID) -> Void
    ) -> Bool {
        guard let account = clients[owner]?.accounts,
            let listener = WaylandListener(
                socket: socket, scheduler: scheduler, accounts: account,
                admit: { [weak self] (fd: consuming WaylandOwnedFileDescriptor) in
                    if let id = self?.adoptClient(fd: fd, onDisconnect: disconnected) {
                        admitted(id)
                    }
                })
        else { return false }
        return listener.revokeOnHangup(revoke)
    }

    package func createManagedClient(fd: consuming WaylandOwnedFileDescriptor)
        -> WaylandManagedClient?
    {
        guard let id = adoptClient(fd: fd), let connection = clients[id] else { return nil }
        return WaylandManagedClient(connection)
    }

    package func setGlobalFilter(_ decision: @escaping @MainActor (WaylandClientID, String) -> Bool)
    {
        directory.visible = decision
    }

    package func configureCopyWorkers(_ count: Int) {
        scheduler.configureCopyWorkers(count)
    }

    package func dispatch(until deadline: ContinuousClock.Instant? = nil) {
        do { try scheduler.dispatch(until: deadline) } catch { destroyClients() }
    }

    package func flushClients(until deadline: ContinuousClock.Instant? = nil) {
        scheduler.flushClients(until: deadline)
    }

    package func processID(of id: WaylandClientID) -> Int32? { clients[id]?.credentials.pid }

    func withNewID<I: WaylandServerInterface, Result>(
        on identity: WaylandClientID, id: UInt32, interface: I.Type,
        version: Int32, _ body: (WlNewId<I>) -> Result?
    ) -> Result? {
        guard let client = clients[identity], client.objects.canCreate(id), version > 0,
            version <= I.maximumVersion
        else { return nil }
        return body(
            WlNewId(scope: self, claim: NewIDClaim(client: client, id: id), version: version))
    }

    func reference<I: WaylandServerInterface>(
        on identity: WaylandClientID, id: UInt32,
        interface: I.Type, retaining owner: AnyObject? = nil
    ) -> WaylandResourceReference<I>? {
        guard let key = clients[identity]?.objects.identity(id),
            key.interface == ObjectIdentifier(interface)
        else { return nil }
        return WaylandResourceReference(key, retaining: owner)
    }

    package func destroyClients() {
        for client in Array(clients.values) { client.close() }
        scheduler.finishRetirements()
    }

    isolated deinit { destroyClients() }
}

@MainActor package final class WaylandManagedClient {
    package let identity: WaylandClientID
    private weak var client: WaylandServerConnection?
    init(_ client: WaylandServerConnection) {
        self.client = client
        identity = client.client
    }
    package func destroy() { client?.close() }
    package var isAlive: Bool { client != nil && client?.end == nil }
}
