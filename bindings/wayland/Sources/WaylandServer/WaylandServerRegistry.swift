import WaylandWire

/// An inert binding is shared by every retired name with the same behavior.
/// Keep the live bind closure exclusively in the directory.
@MainActor
final class WaylandGlobalBinding {
    typealias Bind = (WaylandServerConnection, UInt32, Int32) throws -> Void
    let interface: String
    let version: Int32
    let bind: Bind
    var onRetired: (@MainActor () -> Void)?
    isolated deinit { onRetired?() }

    init<I: WaylandServerInterface>(_ interface: I.Type, version: Int32, bind: @escaping Bind) {
        precondition(version > 0 && version <= I.protocolVersion)
        self.interface = I.descriptor.wireName
        self.version = version
        self.bind = bind
    }
}

@MainActor
final class WaylandDirectory {
    struct Global {
        let live: WaylandGlobalBinding
        let retired: WaylandGlobalBinding
    }

    /// The walk needs only the inert, pre-encoded description. A paused
    /// cursor never retains an old list or a withdrawn live binding.
    struct Listing {
        let name: UInt32
        let interface: String
        let event: WireBatch
    }

    /// Up to sixteen entries share one capacity check. Keep the selection
    /// local to this turn, never cache a client's access decisions.
    struct Selection {
        let entries: ArraySlice<Listing>
        private(set) var mask: UInt16 = 0
        private(set) var bytes = 0
        var count: Int { mask.nonzeroBitCount }

        mutating func include(_ index: Int) {
            mask |= 1 << (index - entries.startIndex)
            bytes += entries[index].event.bytes.count
        }

        func forEach(_ body: (Listing) -> Void) {
            var remaining = mask
            while remaining != 0 {
                body(entries[entries.startIndex + remaining.trailingZeroBitCount])
                remaining &= remaining - 1
            }
        }
    }

    private var last: UInt32 = 0
    private var listings: [Listing] = []
    private(set) var globals: [UInt32: Global] = [:]
    private var registries: [WaylandClientID: [WaylandServerRegistry]] = [:]
    var visible: (WaylandClientID, String) -> Bool = { _, _ in true }

    func publish(_ live: WaylandGlobalBinding, retired: WaylandGlobalBinding) -> UInt32? {
        guard last < .max, listings.count < 4096, live.interface == retired.interface,
            live.version == retired.version
        else { return nil }
        let name = last + 1
        guard
            let event = try? WireCodec.encode(
                sender: 1, opcode: 0, signature: [.uint, .string(nullable: false), .uint],
                values: [.uint(name), .string(live.interface), .uint(UInt32(live.version))],
                byteCredit: WireHeader.maximumSize, descriptorCredit: 0)
        else { return nil }
        last = name
        listings.append(Listing(name: name, interface: live.interface, event: event))
        globals[name] = Global(live: live, retired: retired)
        deliver(name, binding: retired, announcement: listings.last)
        return name
    }

    func withdraw(_ name: UInt32) {
        guard let global = globals.removeValue(forKey: name) else { return }
        listings.removeAll { $0.name == name }
        deliver(name, binding: global.retired, announcement: nil)
    }

    /// One ordered job per connection. The list is shared until a registry
    /// changes, and only inert metadata survives a withdrawal.
    private func deliver(_ name: UInt32, binding: WaylandGlobalBinding, announcement: Listing?) {
        let additions = announcement.map { entry -> Selection in
            var selection = Selection(entries: [entry])
            selection.include(0)
            return selection
        }
        for recipients in registries.values {
            guard let connection = recipients.first?.connection else { continue }
            var index = 0
            connection.enqueueBatch {
                let end = min(index + 16, recipients.count)
                for registry in recipients[index..<end] {
                    if let additions {
                        registry.advertise(additions, interface: binding.interface)
                    } else {
                        registry.withdraw(name, binding: binding)
                    }
                }
                index = end
                return index == recipients.count
            }
        }
    }

    func attach(_ registry: WaylandServerRegistry) {
        registries[registry.key.client, default: []].append(registry)
        registry.start(through: last)
    }

    /// Seek once per turn. A callback may change the directory, so keep
    /// an immutable slice only for the duration of this batch.
    fileprivate func batch(after cursor: UInt32) -> ArraySlice<Listing> {
        var lo = 0
        if cursor != 0 {
            var hi = listings.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if listings[mid].name <= cursor { lo = mid + 1 } else { hi = mid }
            }
        }
        return listings[lo...].prefix(16)
    }

    func detach(_ registry: WaylandServerRegistry) {
        let id = registry.key.client
        registries[id]?.removeAll { $0 === registry }
        if registries[id]?.isEmpty == true { registries[id] = nil }
    }
}

@MainActor
final class WaylandServerRegistry: WaylandResourceOwnerLifetime {
    private struct RangeRecord {
        var lower: UInt32
        var upper: UInt32
        let binding: WaylandGlobalBinding
    }

    fileprivate weak var connection: WaylandServerConnection?
    private weak var directory: WaylandDirectory?
    fileprivate let key: WaylandObjectIdentity
    private let accounts: WaylandAccounts
    private var active: Set<UInt32> = []
    private var retired: [RangeRecord] = []
    private var count = 0
    private var cursor: UInt32 = 0
    private var through: UInt32 = 0
    var rangeCount: Int { retired.count }

    init?(
        connection: WaylandServerConnection, directory: WaylandDirectory, key: WaylandObjectIdentity
    ) {
        guard connection.accounts.reserve(.registries) else { return nil }
        self.connection = connection
        self.directory = directory
        self.key = key
        self.accounts = connection.accounts
    }

    func willDestroyResourceOwner() {
        directory?.detach(self)
        accounts.release(.advertisements, count)
        accounts.release(.registries)
        active = []
        retired = []
        count = 0
        connection = nil
    }

    fileprivate func start(through last: UInt32) {
        through = last
        connection?.enqueueBatch { self.announceBatch() }
    }

    private func announceBatch() -> Bool {
        guard let directory, let connection, key.isLive else { return true }
        let batch = directory.batch(after: cursor)
        var selected = WaylandDirectory.Selection(entries: batch)
        var done = batch.count < 16
        for index in batch.indices {
            let entry = batch[index]
            if entry.name > through { done = true; break }
            cursor = entry.name
            if directory.visible(key.client, entry.interface) { selected.include(index) }
        }
        if key.isLive && connection.end == nil { record(selected, connection: connection) }
        return done || cursor == through
    }

    fileprivate func advertise(_ selected: WaylandDirectory.Selection, interface: String) {
        guard let connection, connection.end == nil, let directory,
            directory.visible(key.client, interface), key.isLive
        else { return }
        record(selected, connection: connection)
    }

    private func record(_ selected: WaylandDirectory.Selection, connection: WaylandServerConnection)
    {
        guard selected.count > 0 else { return }
        // Monotonic publication numbers and the walk's upper bound keep
        // the initial set disjoint from later queued announcements.
        guard accounts.reserve(.advertisements, selected.count) else {
            connection.fail(.capacity); return
        }
        count += selected.count
        if active.isEmpty { active.reserveCapacity(selected.count) }
        selected.forEach { active.insert($0.name) }
        connection.announce(selected, registry: key.id)
    }

    /// First range whose last member is at least name. Ranges stay sorted
    /// even when removals arrive out of order or a middle name is acknowledged.
    private func index(_ name: UInt32) -> Int {
        var lo = 0
        var hi = retired.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if retired[mid].upper < name { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    fileprivate func withdraw(_ name: UInt32, binding: WaylandGlobalBinding) {
        guard active.remove(name) != nil, let connection else { return }
        let i = index(name)
        let left = i > 0 && retired[i - 1].upper == name - 1 && retired[i - 1].binding === binding
        let right =
            i < retired.count && retired[i].lower - 1 == name && retired[i].binding === binding
        if left && right {
            let upper = retired.remove(at: i).upper
            retired[i - 1].upper = upper
        } else if left {
            retired[i - 1].upper = name
        } else if right {
            retired[i].lower = name
        } else {
            guard retired.count < 256 else { connection.fail(.capacity); return }
            retired.insert(RangeRecord(lower: name, upper: name, binding: binding), at: i)
        }
        connection.send(sender: key.id, opcode: 1, signature: [.uint], values: [.uint(name)])
    }

    func acknowledge(_ name: UInt32) -> Bool {
        let i = index(name)
        guard i < retired.count, retired[i].lower <= name else { return false }
        let record = retired[i]
        if record.lower == record.upper {
            retired.remove(at: i)
        } else if name == record.lower {
            retired[i].lower += 1
        } else if name == record.upper {
            retired[i].upper -= 1
        } else {
            guard retired.count < 256 else { connection?.fail(.capacity); return false }
            retired[i].upper = name - 1
            retired.insert(
                RangeRecord(lower: name + 1, upper: record.upper, binding: record.binding),
                at: i + 1)
        }
        count -= 1
        accounts.release(.advertisements)
        return true
    }

    func bind(_ values: [WireValue]) {
        guard let connection, let directory else { return }
        guard values.count == 4, case .uint(let name) = values[0],
            case .string(let interface?) = values[1], case .uint(let raw) = values[2],
            case .newID(let id) = values[3]
        else { connection.fail(.protocolError); return }
        let binding: WaylandGlobalBinding?
        if active.contains(name) {
            binding = directory.globals[name]?.live
        } else {
            let i = index(name)
            binding = i < retired.count && retired[i].lower <= name ? retired[i].binding : nil
        }
        guard let binding, binding.interface == interface, let version = Int32(exactly: raw),
            version > 0, version <= binding.version, directory.visible(connection.client, interface)
        else {
            connection.fail(
                .protocolError, object: key.id, code: 0, message: "Invalid global binding")
            return
        }
        do { try binding.bind(connection, id, version) } catch {
            connection.fail(.protocolError, object: key.id, code: 0, message: "Invalid global ID")
        }
    }
}
