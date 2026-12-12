/// Count retained work against both budgets until the last consumer
/// releases its charge. Objects can outlive their connection.
@MainActor
final class WaylandAccounts {
    enum Item: CaseIterable {
        case connections, input, output, terminalBytes, rights, listeners, registries,
            advertisements
        case callbacks, pools, snapshots, snapshotSlots, operations
        case batches, configures, fragments, feedback, commits, transfers, payloadBytes

        var limits: (client: Int, display: Int) {
            switch self {
            case .connections: (1, 256)
            case .input, .output: (32768, 4 << 20)
            case .terminalBytes: (256, 65536)
            case .rights: (64, 512)
            case .listeners: (8, 64)
            case .registries: (64, 1024)
            case .advertisements: (4096, 65536)
            case .callbacks: (2048, 32768)
            case .pools: (512 << 20, 2 << 30)
            case .snapshots: (256 << 20, 1 << 30)
            case .snapshotSlots: (64, 512)
            case .operations: (8, 64)
            case .batches: (256, 4096)
            case .configures: (1024, 16384)
            case .fragments: (16384, 262144)
            case .feedback: (2048, 32768)
            case .commits: (256, 4096)
            case .transfers: (64, 512)
            case .payloadBytes: (16 << 20, 256 << 20)
            }
        }
    }

    private let parent: WaylandAccounts?
    var disconnected = false
    private let limits: [Item: Int]
    private(set) var used: [Item: Int] = [:]
    private(set) var peak: [Item: Int] = [:]

    init(parent: WaylandAccounts? = nil, limits: [Item: Int] = [:]) {
        self.parent = parent
        self.limits = limits
    }

    func credit(_ item: Item) -> Int {
        min(localCredit(item), parent?.credit(item) ?? .max)
    }

    func localCredit(_ item: Item) -> Int {
        let limit = limits[item] ?? (parent == nil ? item.limits.display : item.limits.client)
        return limit - used[item, default: 0]
    }

    func reserve(_ item: Item, _ amount: Int = 1) -> Bool {
        guard amount >= 0, amount <= credit(item) else { return false }
        if let parent, !parent.reserve(item, amount) { return false }
        used[item, default: 0] += amount
        let charged = used[item, default: 0]
        if charged > peak[item, default: 0] {
            peak[item] = charged
            WaylandDiagnostics.peak(item, charged, aggregate: parent == nil)
        }
        return true
    }

    func release(_ item: Item, _ amount: Int = 1) {
        precondition(amount >= 0 && amount <= used[item, default: 0])
        used[item, default: 0] -= amount
        parent?.release(item, amount)
    }

    isolated deinit {
        guard let parent else { return }
        for (item, count) in used where count != 0 { parent.release(item, count) }
    }
}
