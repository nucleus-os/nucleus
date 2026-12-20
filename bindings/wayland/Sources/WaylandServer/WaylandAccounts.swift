/// Count retained work against both budgets until the last consumer
/// releases its charge. Objects can outlive their connection.
@MainActor
package final class WaylandAccounts {
    package enum Item: Int, CaseIterable {
        case connections, input, output, terminalBytes, rights, listeners, registries,
            advertisements
        case callbacks, pools, snapshots, snapshotSlots, operations
        case fileJobs, fileBytes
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
            // What clients declare, not memory the display holds: foot declares
            // 512 MiB, mostly holes, for each scrolling buffer's pool and
            // holds two across a resize.
            case .pools: (16 << 30, 64 << 30)
            case .snapshots: (256 << 20, 1 << 30)
            case .snapshotSlots: (64, 512)
            case .operations: (8, 64)
            // Two outstanding gamma writes or one ordered read per client.
            // Allow two full profiles to coexist during replacement.
            case .fileJobs: (2, 4)
            case .fileBytes: (64 << 20, 256 << 20)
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
    // Dense counters avoid hashing and dictionary growth on each event.
    struct Counts {
        private(set) var values = [Int](repeating: 0, count: Item.allCases.count)
        subscript(item: Item) -> Int {
            get { values[item.rawValue] }
            set { values[item.rawValue] = newValue }
        }
    }
    private var limits = Counts()
    private(set) var used = Counts()
    private(set) var peak = Counts()
    /// On the display's accounts, the most any one connection has held.
    private(set) var connectionPeak = Counts()

    init(parent: WaylandAccounts? = nil, limits: [Item: Int] = [:]) {
        self.parent = parent
        for item in Item.allCases {
            self.limits[item] =
                limits[item] ?? (parent == nil ? item.limits.display : item.limits.client)
        }
    }

    func credit(_ item: Item) -> Int {
        min(localCredit(item), sharedCredit(item))
    }

    func localCredit(_ item: Item) -> Int {
        limits[item] - used[item]
    }

    /// What every client's accounts together leave.
    func sharedCredit(_ item: Item) -> Int {
        parent?.credit(item) ?? .max
    }

    func reserve(_ item: Item, _ amount: Int = 1) -> Bool {
        if amount == 0 { return true }
        guard amount > 0, amount <= localCredit(item) else { return false }
        if let parent, !parent.reserve(item, amount) { return false }
        used[item] += amount
        let charged = used[item]
        if charged > peak[item] {
            peak[item] = charged
            if let parent, charged > parent.connectionPeak[item] {
                parent.connectionPeak[item] = charged
            }
            WaylandDiagnostics.peak(item, charged, aggregate: parent == nil)
        }
        return true
    }

    func release(_ item: Item, _ amount: Int = 1) {
        if amount == 0 { return }
        precondition(amount > 0 && amount <= used[item])
        used[item] -= amount
        parent?.release(item, amount)
    }

    isolated deinit {
        guard let parent else { return }
        for item in Item.allCases where used[item] != 0 { parent.release(item, used[item]) }
    }
}
