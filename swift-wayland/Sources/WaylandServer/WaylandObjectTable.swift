/// One display owns the aggregate slot budget. Charges cover holes until
/// the connection gives its tables back, including during owner callbacks.
@MainActor final class WaylandObjectBudget {
    private let limit: Int
    private(set) var count = 0
    private(set) var peak = 0

    init(limit: Int) { self.limit = limit }

    fileprivate func acquire() -> Bool {
        guard count < limit else { return false }
        count += 1
        peak = max(peak, count)
        return true
    }

    fileprivate func release(_ slots: Int) { count -= slots }
}

/// Identity survives cleanup, while the owner and table are never kept
/// alive by a handle. ID reuse always creates a different identity.
@MainActor final class WaylandObjectIdentity {
    let client: WaylandClientID
    let id: UInt32
    let version: Int32
    let interface: ObjectIdentifier
    fileprivate weak var table: WaylandObjectTable?

    fileprivate init<I: WaylandServerInterface>(
        table: WaylandObjectTable,
        id: UInt32, interface: I.Type, version: Int32
    ) {
        self.client = table.client
        self.table = table
        self.id = id
        self.interface = ObjectIdentifier(interface)
        self.version = version
    }

    var isLive: Bool { table?.binding(for: self) != nil }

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
    private let limit: Int
    private let deleteID: (UInt32) -> Void
    // A failed append leaves charged storage but does not advance the
    // protocol namespace. Neither a hole nor a pending ID authorizes a gap.
    private var nextClientID: UInt32 = 1
    private var clients: [Slot] = []
    private var servers: [Slot] = []
    private var freeServerIDs: [UInt32] = []
    private var callbackDepth = 0
    private var draining = false
    private(set) var closed = false
    private(set) var liveCount = 0

    init(
        client: WaylandClientID, budget: WaylandObjectBudget, limit: Int,
        deleteID: @escaping (UInt32) -> Void
    ) {
        self.client = client
        self.budget = budget
        self.limit = limit
        self.deleteID = deleteID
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
            guard clients.count + servers.count < limit, budget.acquire() else { throw .capacity }
            if server { servers.append(.vacant) } else { clients.append(.vacant) }
        } else if server {
            freeServerIDs.removeLast()
        }
    }

    private func vacate(_ id: UInt32) {
        self[id] = .vacant
        if id >= Self.serverBase { freeServerIDs.append(id) }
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
        guard let box = make(key), !closed else {
            key.table = nil
            vacate(id)
            throw closed ? .closed : .unfulfilled
        }
        if id == nextClientID && requested != nil { nextClientID += 1 }
        self[id] = .live(key, box)
        liveCount += 1
        return key
    }

    func identity(_ id: UInt32) -> WaylandObjectIdentity? {
        guard !closed, case .live(let key, _) = self[id] else { return nil }
        return key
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
        guard key.id != 1, binding(for: key) != nil else { return false }
        retire(key.id)
        return true
    }

    private func retire(_ id: UInt32) {
        guard case .live(let key, let box) = self[id] else { return }
        self[id] = .destroying
        key.table = nil
        liveCount -= 1
        callbackDepth += 1
        defer { leaveCallback() }
        (box.dispatchBoxOwner as? WaylandResourceOwnerLifetime)?.willDestroyResourceOwner()
        if !closed && id < Self.serverBase { deleteID(id) }
        vacate(id)
    }

    private func leaveCallback() {
        callbackDepth -= 1
        if closed && callbackDepth == 0 && !draining { drain() }
    }

    func disconnect() {
        guard !closed else { return }
        closed = true
        if callbackDepth == 0 { drain() }
    }

    private func drain() {
        draining = true
        for index in clients.indices { retire(UInt32(index + 1)) }
        for index in servers.indices { retire(Self.serverBase + UInt32(index)) }
        budget.release(clients.count + servers.count)
        clients = []
        servers = []
        freeServerIDs = []
        draining = false
    }
}
