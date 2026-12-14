/// One display owns the aggregate slot budget. Charges cover holes until
/// the connection gives its tables back, including during owner callbacks.
@MainActor final class WaylandObjectBudget {
    fileprivate let limit: Int
    private(set) var count = 0
    private(set) var peak = 0
    /// The most slots any one connection's tables have held.
    fileprivate(set) var connectionPeak = 0

    init(limit: Int) { self.limit = limit }

    fileprivate func acquire(_ amount: Int) -> Bool {
        guard amount <= limit - count else { return false }
        count += amount
        peak = max(peak, count)
        return true
    }

    fileprivate func release(_ slots: Int) { count -= slots }
}

/// All identities on a connection share one weak link. Closing the table
/// invalidates them together before any deferred owner cleanup runs.
@MainActor fileprivate final class WaylandTableLifetime {
    weak var table: WaylandObjectTable?
    var closed = false
}

/// Identity survives cleanup, while the owner and table are never kept
/// alive by a handle. ID reuse always creates a different identity.
@MainActor final class WaylandObjectIdentity {
    var retention: WaylandCharge?
    let client: WaylandClientID
    let id: UInt32
    let version: Int32
    let interface: ObjectIdentifier
    fileprivate var lifetime: WaylandTableLifetime?
    private var table: WaylandObjectTable? { lifetime?.table }

    fileprivate init<I: WaylandServerInterface>(
        table: WaylandObjectTable,
        id: UInt32, interface: I.Type, version: Int32
    ) {
        self.client = table.client
        lifetime = table.lifetime
        self.id = id
        self.interface = ObjectIdentifier(interface)
        self.version = version
    }

    var connection: WaylandServerConnection? { table?.connection }
    // Removing one slot detaches only that identity, even if its ID is reused.
    fileprivate var published = false
    var isValid: Bool { lifetime?.closed == false }
    var isLive: Bool { published && isValid }

    func owner<I: WaylandServerInterface, Owner: AnyObject>(
        _ interface: I.Type, as type: Owner.Type
    ) -> Owner? {
        guard let owner = table?.owner(self, interface: interface, since: 1, as: type),
            !(owner is BareResource)
        else { return nil }
        return owner
    }

    func cancelCreation() -> Bool {
        guard !published, isValid else { return false }
        lifetime = nil
        return true
    }

    @discardableResult
    func destroy() -> Bool { table?.destroy(self) ?? false }
}

/// The lifetime of a slot is independent of any references its user holds.
@MainActor final class WaylandObjectTable {
    enum Failure: Error, Equatable {
        case closed, invalidID, occupied, capacity, invalidVersion, unfulfilled
    }

    private enum Slot {
        case vacant
        case reserved(WaylandObjectIdentity)
        case live(WaylandObjectIdentity, any WaylandDispatchBoxOwning)
        case destroying
    }

    static let serverBase: UInt32 = 0xff00_0000
    let client: WaylandClientID
    private let budget: WaylandObjectBudget
    weak var connection: WaylandServerConnection?
    private let limit: Int
    private let deleteID: (UInt32) -> Void
    // A failed append leaves charged storage but does not advance the
    // protocol namespace. Neither a hole nor a pending ID authorizes a gap.
    private var nextClientID: UInt32 = 1
    // Fixed-size pages avoid uncharged geometric array growth and keep
    // insertion independent of the number of already-live owners.
    private struct Slots {
        let width: Int
        private var pages: [[Slot]] = []
        private(set) var count = 0
        var capacity: Int { pages.count * width }
        init(width: Int) { self.width = width }
        subscript(index: Int) -> Slot {
            get { pages[index / width][index % width] }
            set { pages[index / width][index % width] = newValue }
        }
        mutating func appendVacancy() {
            if count == capacity { pages.append(Array(repeating: .vacant, count: width)) }
            count += 1
        }
        mutating func clear() {
            pages = []
            count = 0
        }
    }
    private var clients: Slots
    private var servers: Slots
    private var cursor = 0
    private var scheduled = false
    private var freeServerIDs: [UInt32] = []
    private var callbackDepth = 0
    private var draining = false
    fileprivate let lifetime = WaylandTableLifetime()
    var closed: Bool { lifetime.closed }
    private(set) var liveCount = 0

    init(
        client: WaylandClientID, budget: WaylandObjectBudget, limit: Int,
        deleteID: @escaping (UInt32) -> Void
    ) {
        let width = min(limit, budget.limit) >= 256 && limit.isMultiple(of: 32) ? 32 : 1
        clients = Slots(width: width)
        servers = Slots(width: width)
        self.client = client
        self.budget = budget
        self.limit = limit
        self.deleteID = deleteID
        lifetime.table = self
    }

    isolated deinit { disconnect() }

    private subscript(id: UInt32) -> Slot {
        get {
            if id >= Self.serverBase {
                let index = Int(id - Self.serverBase)
                return index < servers.count ? servers[index] : .vacant
            }
            return id > 0 && id <= clients.count ? clients[Int(id) - 1] : .vacant
        }
        set {
            if id >= Self.serverBase {
                servers[Int(id - Self.serverBase)] = newValue
            } else {
                clients[Int(id) - 1] = newValue
            }
        }
    }

    private func reserveSlot(_ id: UInt32) throws(Failure) {
        let server = id >= Self.serverBase
        let index = server ? Int(id - Self.serverBase) : Int(id) - 1
        let count = server ? servers.count : clients.count
        guard index >= 0 && index <= count else { throw .invalidID }
        guard case .vacant = self[id] else { throw .occupied }
        if index == count {
            if count == (server ? servers.capacity : clients.capacity) {
                let width = clients.width
                guard width <= limit - clients.capacity - servers.capacity,
                    budget.acquire(width)
                else { throw .capacity }
            }
            if server { servers.appendVacancy() } else { clients.appendVacancy() }
            budget.connectionPeak = max(
                budget.connectionPeak, clients.capacity + servers.capacity)
        } else if server {
            freeServerIDs.removeLast()
        }
    }

    private func vacate(_ id: UInt32) {
        self[id] = .vacant
        if !closed && id >= Self.serverBase { freeServerIDs.append(id) }
    }

    /// Only the first creation can bind the display. Client IDs cannot
    /// allocate in the server namespace. A nil ID requests a server slot.
    func create<I: WaylandServerInterface>(
        id requested: UInt32?, interface: I.Type, version: Int32,
        make: (WaylandObjectIdentity) -> WaylandDispatchBox<I>?
    ) throws(Failure) -> WaylandObjectIdentity {
        guard !closed else { throw .closed }
        guard version > 0 && version <= I.protocolVersion else { throw .invalidVersion }
        let isDisplay = I.descriptor.wireName == "wl_display"
        guard isDisplay == (requested == 1), isDisplay || identity(1) != nil else {
            throw .invalidID
        }
        let id: UInt32
        if let requested {
            guard requested > 0 && requested < Self.serverBase && requested <= nextClientID else {
                throw .invalidID
            }
            id = requested
        } else {
            if let free = freeServerIDs.last {
                id = free
            } else {
                guard servers.count <= Int(UInt32.max - Self.serverBase) else { throw .capacity }
                id = Self.serverBase + UInt32(servers.count)
            }
        }
        try reserveSlot(id)
        let key = WaylandObjectIdentity(table: self, id: id, interface: interface, version: version)
        self[id] = .reserved(key)
        callbackDepth += 1
        defer { leaveCallback() }
        guard let box = make(key), !closed, key.lifetime === lifetime else {
            key.lifetime = nil
            vacate(id)
            throw closed ? .closed : .unfulfilled
        }
        if id == nextClientID && requested != nil { nextClientID += 1 }
        key.published = true
        self[id] = .live(key, box)
        liveCount += 1
        return key
    }

    func canCreate(_ id: UInt32) -> Bool {
        guard !closed, id > 1, id <= nextClientID, id < Self.serverBase,
            case .vacant = self[id]
        else { return false }
        return true
    }

    func identity(_ id: UInt32) -> WaylandObjectIdentity? {
        guard !closed, case .live(let key, _) = self[id] else { return nil }
        return key
    }

    /// A sync callback is created and retired in one non-reentrant step.
    /// Account its slot and enforce the same namespace as persistent objects.
    /// No request or owner callback can observe an intermediate binding.
    func consumeSyncID(_ id: UInt32) throws(Failure) {
        guard canCreate(id), identity(1) != nil else { throw .invalidID }
        try reserveSlot(id)
        if id == nextClientID { nextClientID += 1 }
    }

    fileprivate func binding(for key: WaylandObjectIdentity) -> (any WaylandDispatchBoxOwning)? {
        guard !closed, key.client == client, case .live(let current, let box) = self[key.id],
            current === key
        else { return nil }
        return box
    }

    func owner<I: WaylandServerInterface, Owner: AnyObject>(
        _ key: WaylandObjectIdentity, interface: I.Type, since: Int32, as: Owner.Type
    ) -> Owner? {
        guard key.interface == ObjectIdentifier(interface), since > 0, since <= key.version
        else { return nil }
        return binding(for: key)?.dispatchBoxOwner as? Owner
    }

    /// End table access before user code runs. A callback may invalidate
    /// this entry or request teardown of every entry on the connection.
    func dispatch(id: UInt32, _ body: (WaylandObjectIdentity, WaylandMethods?) -> Void) -> Bool {
        guard !closed, case .live(let key, let box) = self[id] else { return false }
        callbackDepth += 1
        defer { leaveCallback() }
        body(key, box.methods)
        return true
    }

    @discardableResult
    func dispatch(_ key: WaylandObjectIdentity, _ body: (any WaylandDispatchBoxOwning) -> Void)
        -> Bool
    {
        guard let box = binding(for: key) else { return false }
        callbackDepth += 1
        defer { leaveCallback() }
        body(box)
        return true
    }

    @discardableResult
    func destroy(_ key: WaylandObjectIdentity) -> Bool {
        guard key.id != 1, key.published, key.lifetime === lifetime, !closed else { return false }
        retire(key.id)
        return true
    }

    private func retire(_ id: UInt32) {
        guard case .live(let key, let box) = self[id] else { return }
        self[id] = .destroying
        key.lifetime = nil
        liveCount -= 1
        callbackDepth += 1
        defer { leaveCallback() }
        (box.dispatchBoxOwner as? WaylandResourceOwnerLifetime)?.willDestroyResourceOwner()
        if !closed && id < Self.serverBase { deleteID(id) }
        vacate(id)
    }

    private func leaveCallback() {
        callbackDepth -= 1
        if closed && callbackDepth == 0 && !draining && !scheduled { disconnect() }
    }

    func disconnect() {
        lifetime.closed = true
        if callbackDepth == 0 && !draining { _ = drain(upTo: .max) }
    }

    /// Invalidate every lookup immediately, even when the owner callbacks
    /// must span several host turns. Slot credit stays charged until done.
    func scheduleDisconnect() {
        lifetime.closed = true
        scheduled = true
    }

    func drain(upTo maximum: Int, deadline: ContinuousClock.Instant? = nil) -> Bool {
        guard closed, callbackDepth == 0, !draining else { return false }
        draining = true
        defer { draining = false }
        let total = clients.count + servers.count
        var remaining = maximum
        while cursor < total {
            guard remaining > 0 else { return false }
            if remaining < maximum, let deadline, ContinuousClock.now >= deadline { return false }
            let id =
                cursor < clients.count
                ? UInt32(cursor + 1) : Self.serverBase + UInt32(cursor - clients.count)
            cursor += 1
            remaining -= 1
            retire(id)
        }
        budget.release(clients.capacity + servers.capacity)
        clients.clear()
        servers.clear()
        freeServerIDs = []
        cursor = 0
        return true
    }
}
