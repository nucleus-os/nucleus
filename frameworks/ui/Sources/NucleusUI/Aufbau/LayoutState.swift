/// Reasons for revisiting an attachment in the next layout pass.
struct LayoutChange: OptionSet, Sendable {
    let rawValue: UInt8

    static let style = Self(rawValue: 1 << 0)
    static let intrinsic = Self(rawValue: 1 << 1)
    static let children = Self(rawValue: 1 << 2)
    static let environment = Self(rawValue: 1 << 3)
    static let assignment = Self(rawValue: 1 << 4)
    static let descendant = Self(rawValue: 1 << 5)
}

// A query stays read-only throughout the subtree. A provisional offer
// can supply metrics to an assignment but cannot commit descendant work.
enum SizingIntent {
    case query, provisional, assignment
}

// A size query can answer another query or supply a leaf to placement.
// It cannot publish, replace committed line data, or retain a child plan.
struct MeasurementPayload: Sendable {
    let key: LayoutProposal
    let metrics: LayoutMetrics
    private enum Kind { case container, plain, padded, singleAtOrigin }
    private let kind: Kind
    let mode: UInt8
    init(_ value: Sizing, mode: UInt8) {
        self.mode = mode
        key = value.key
        metrics = value.metrics
        switch value.reuse {
        case .plainLeaf: kind = .plain
        case .paddedLeaf: kind = .padded
        case .singleAtOrigin: kind = .singleAtOrigin
        default: kind = .container
        }
    }
    func match(_ proposal: LayoutProposal) -> Sizing? {
        guard key.hasSameInputs(as: proposal) else { return nil }
        let reuse: Sizing.Reuse =
            switch kind {
            case .plain: .plainLeaf
            case .padded: .paddedLeaf
            case .singleAtOrigin: .singleAtOrigin
            case .container: .none
            }
        return Sizing(key: proposal, metrics: metrics, reuse: reuse)
    }
}

/// Cache and published geometry for one attachment in a root's dense store.
struct LayoutState: Sendable {
    /// The most recent placement, preserved across invalidation and sizing queries.
    var result: LayoutResult?
    private(set) var changes: LayoutChange = .assignment
    var dirty: Bool { !changes.isEmpty }
    // Ordinals belong to the parent's committed membership. Its children
    // edit clears the list before the new order can be used.
    // UIContext bounds the entire view namespace below 2^31. The
    // unchanged ends belong to this attachment, never to a detached view.
    var ordinal: Int32 = -1
    private var prefix = Int32.max
    var singleProposal = false
    private(set) var firstAffected = -1
    var nextAffected = -1
    private(set) var staleSizing = false
    var publishedLine = false
    // The existing rule arrays supply the operands. This tag certifies
    // their composition only until the next edit or ordinary assignment.
    enum Region: Sendable { case unknown, leaves, nested, fixed }
    var region = Region.unknown
    var sizing: Sizing?
    var placement: PlacementKey?
    private var measurements: [MeasurementPayload] = []
    var assignedVisibility = LayoutVisibility.visible
    var assignedOverflow = LayoutOverflow.visible
    private var suffix = Int32.max

    mutating func editMembership(start: Int, tail: Int) {
        prefix = min(prefix, Int32(start))
        suffix = min(suffix, Int32(tail))
    }

    var unchangedEnds: (start: Int, tail: Int)? {
        guard staleSizing, changes.contains(.children), prefix != .max else { return nil }
        // A pending descendant can now occupy a different ordinal. Inspect
        // the whole current order, still reusing clean measurements.
        return changes == .children ? (Int(prefix), Int(suffix)) : (0, 0)
    }

    #if LAYOUT_DIAGNOSTICS
    var alternateBytes: Int {
        measurements.capacity * MemoryLayout<MeasurementPayload>.stride
    }

    func countInvalidated(includePrimary: Bool) {
        let count = entryCount - (!includePrimary && sizing != nil ? 1 : 0)
        LayoutDiagnostics.record { $0.invalidatedEntries += count }
    }

    private var entryCount: Int {
        (sizing == nil ? 0 : 1) + measurements.count
    }
    #endif

    // Link a newly dirty branch once. Repeated invalidation after a
    // query still has to drop any measurements made since the last edit.
    mutating func invalidate(_ change: LayoutChange, child: Int) -> Bool {
        // A parent can cache a query that skipped this child entirely
        // (for example while excluded). Always reach the parent of an
        // edited attachment. Only merge on an already invalid ancestor.
        let propagate =
            change != .descendant || !dirty || !measurements.isEmpty
            || (!staleSizing && sizing != nil)
        changes.formUnion(change)
        publishedLine = false
        region = .unknown
        if changes.contains(.children) {
            firstAffected = -1
        } else if child >= 0 {
            firstAffected = child
        }
        let membership =
            changes.contains(.children) && changes.isSubset(of: [.children, .descendant])
            && sizing?.reuse.keepsMembershipInputs == true
        if changes == .descendant || membership,
            let sizing, let placement, placement.proposal == sizing.key,
            placement.visibility != .excluded
        {
            staleSizing = true
            #if LAYOUT_DIAGNOSTICS
            countInvalidated(includePrimary: false)
            #endif
            measurements = []
        } else {
            // Intrinsic edits invalidate the answer, but a leaf's one
            // committed offer remains the input to its parent program.
            let keepOffer = changes == .intrinsic && singleProposal && sizing?.reuse.isLeaf == true
            evict(keepingOffer: keepOffer)
        }
        return propagate
    }

    var affectedChild: Int? {
        changes == .descendant && staleSizing && firstAffected >= 0 ? firstAffected : nil
    }

    // A sibling may still cause an ancestor to offer new constraints.
    // Restore the exact metrics while leaving descendant placement dirty.
    mutating func keepContribution() {
        staleSizing = false
    }

    mutating func finishAssignment() {
        changes = []
        prefix = .max
        suffix = .max
        firstAffected = -1
        nextAffected = -1
        staleSizing = false
    }

    enum Request {
        case hit(LayoutMetrics)
        case leaf
        case solve
    }

    mutating func request(_ key: LayoutProposal, intent: SizingIntent) -> Request {
        if let cached = resolved(key, intent: intent) {
            return .hit(cached.metrics)
        }
        if !dirty, case .plainLeaf = sizing?.reuse { return .leaf }
        return .solve
    }

    mutating func resolved(_ key: LayoutProposal, intent: SizingIntent) -> Sizing? {
        if let cached = lookup(key) { return cached }
        // An independent line keeps its local child assignments. Column
        // baselines can clamp, so require the original contributions there.
        if let axis = sizing?.reuse.independentAxis, canResize(to: key, along: axis),
            let prior = sizing,
            axis == .row
                || (prior.metrics.firstBaseline == nil && prior.metrics.lastBaseline == nil)
        {
            let metrics = LayoutMetrics(
                size: key.constrain(LayoutSize()), firstBaseline: prior.metrics.firstBaseline,
                lastBaseline: prior.metrics.lastBaseline)
            let entry = Sizing(key: key, metrics: metrics, reuse: prior.reuse)
            store(entry, intent: intent)
            return entry
        }
        return nil
    }

    func lookup(_ key: LayoutProposal) -> Sizing? {
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record { $0.lookups += 1 }
        #endif
        if !staleSizing, let sizing {
            if sizing.key == key { return sizing }
            if sizing.key.hasSameInputs(as: key) {
                return Sizing(key: key, metrics: sizing.metrics, reuse: sizing.reuse)
            }
        }
        for index in measurements.indices {
            if let hit = measurements[index].match(key) { return hit }
        }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.record { $0.misses += 1 }
        #endif
        return nil
    }

    mutating func store(_ entry: Sizing, intent: SizingIntent) {
        #if LAYOUT_DIAGNOSTICS
        let before = entryCount
        defer {
            let after = entryCount
            LayoutDiagnostics.record {
                $0.stores += 1
                $0.displacements += before + 1 - after
            }
        }
        #endif
        if intent == .assignment {
            staleSizing = false
            region = .unknown
            sizing = entry
        } else {
            remember(entry, query: intent == .query)
        }
    }

    // Queries and provisional offers each keep the last bounded result
    // per pair of definite axes. Share the one intrinsic contribution.
    // New widths replace their slot, never the committed assignment.
    private mutating func remember(_ entry: Sizing, query: Bool) {
        let mode = entry.key.measurementMode(query: query)
        for index in measurements.indices where measurements[index].mode == mode {
            measurements[index] = MeasurementPayload(entry, mode: mode)
            return
        }
        measurements.append(MeasurementPayload(entry, mode: mode))
    }

    /// Creates state for a new node.
    init() {}

    fileprivate mutating func evict(keepingOffer: Bool = false) {
        #if LAYOUT_DIAGNOSTICS
        countInvalidated(includePrimary: true)
        #endif
        staleSizing = false
        sizing = nil
        measurements = []
        if !keepingOffer { placement = nil }
        publishedLine = false
        region = .unknown
    }
}

extension View {
    // Independent eviction preserves geometry and produces no edit.
    // Discard the activation of any region spanning this attachment.
    func evictLayoutCache() {
        withLayoutState { $0.evict() }
        layoutAttachment?.store.lastRootInput = nil
    }
}

extension LayoutProposal {
    fileprivate func measurementMode(query: Bool) -> UInt8 {
        if width.limit == nil && height.limit == nil { return 0 }
        return (query ? 5 : 1) + (width.definite == nil ? 0 : 1) + (height.definite == nil ? 0 : 2)
    }
}
