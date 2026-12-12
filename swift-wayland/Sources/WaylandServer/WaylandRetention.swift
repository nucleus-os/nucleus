/// The charge follows the value through queues, snapshots and retirement.
/// Multiple readers retain one charge until the last reader releases it.
@MainActor
final class WaylandCharge {
    private let accounts: WaylandAccounts
    private let item: WaylandAccounts.Item
    private var amount: Int

    init?(_ accounts: WaylandAccounts, _ item: WaylandAccounts.Item, _ amount: Int = 1) {
        guard accounts.reserve(item, amount) else { return nil }
        self.accounts = accounts
        self.item = item
        self.amount = amount
    }

    /// The receiver assumes the reserved capacity in its own ledger.
    func transfer() { amount = 0 }

    isolated deinit { accounts.release(item, amount) }
}

/// Keep issued serials in protocol order, including through wrap. Only
/// an exact match consumes the prefix. The selected state and its charge
/// follow the commit that consumes it, independent of the issuing role.
@MainActor
final class WaylandConfigures<State> {
    struct Record {
        let serial: UInt32
        let state: State
        fileprivate let charge: WaylandCharge
    }

    private let accounts: WaylandAccounts
    private var outstanding: [Record] = []
    var count: Int { outstanding.count }

    init(accounts: WaylandAccounts) { self.accounts = accounts }

    func issue(serial: UInt32, make: () -> State, emit: (State) -> Void) -> Bool {
        guard !outstanding.contains(where: { $0.serial == serial }),
            let charge = WaylandCharge(accounts, .configures)
        else { return false }
        let value = make()
        outstanding.append(Record(serial: serial, state: value, charge: charge))
        emit(value)
        return true
    }

    func acknowledge(_ serial: UInt32) -> Record? {
        guard let index = outstanding.firstIndex(where: { $0.serial == serial }) else { return nil }
        let selected = outstanding[index]
        outstanding = Array(outstanding.dropFirst(index + 1))
        return selected
    }

    func reset() { outstanding = [] }
}
