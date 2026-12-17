#if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
// Only the synchronous, main-actor benchmark replay compiles these probes.
// There is no observer, storage or observer dispatch in a release solve.
@MainActor
final class LayoutDiagnostics {
    static var current = LayoutDiagnostics()
    init() {}

    nonisolated static func record(_ body: @MainActor (LayoutDiagnostics) -> Void) {
        MainActor.assumeIsolated { body(current) }
    }

    var lookups = 0
    var misses = 0
    var stores = 0
    var displacements = 0
    var invalidatedEntries = 0
    var sizingVisits = 0
    var placementVisits = 0
    var invalidationVisits = 0
    var freezeRounds = 0
    var factorScans = 0
    var occupiedCells = 0
    var plansBuilt = 0
    var sizingTime = Duration.zero
    var placementTime = Duration.zero
    var invalidationTime = Duration.zero

    // Live array capacity, including unfinished ancestors. The placement
    // stack can itself initiate sizing of an absolutely positioned child.
    private var containers = 0
    private var sizingStack = 0
    private var placement = 0
    private var peak = 0

    func sizingBuffers(delta: Int = 0, stack: Int? = nil) {
        containers += delta
        if let stack { sizingStack = stack }
        peak = max(peak, placement + containers + sizingStack)
    }

    func placementBuffers(_ bytes: Int) {
        placement = bytes
        peak = max(peak, placement)
    }

    func temporaryBuffer(_ bytes: Int) {
        peak = max(peak, placement + containers + sizingStack + bytes)
    }

    var counters: [(String, Int)] {
        #if LAYOUT_PHASES
        return [
            ("invalidationNs", invalidationTime.layoutNanoseconds),
            ("sizingNs", sizingTime.layoutNanoseconds),
            ("placementNs", placementTime.layoutNanoseconds),
        ]
        #else
        precondition(containers == 0 && placement == 0 && sizingStack == 0)
        return [
            ("sizingVisits", sizingVisits), ("placementVisits", placementVisits),
            ("invalidationVisits", invalidationVisits), ("hits", lookups - misses),
            ("misses", misses), ("stores", stores), ("displacements", displacements),
            ("invalidatedEntries", invalidatedEntries), ("freezeRounds", freezeRounds),
            ("factorScans", factorScans), ("peakStackAndItemBytes", peak),
            ("occupiedCells", occupiedCells), ("plansBuilt", plansBuilt),
        ]
        #endif
    }

    static var typeSizes: [(String, Int, Int, Int)] {
        func sizes<T>(_ type: T.Type) -> (String, Int, Int, Int) {
            (
                String(describing: type), MemoryLayout<T>.size, MemoryLayout<T>.stride,
                MemoryLayout<T>.alignment
            )
        }
        return [
            sizes(LayoutProposal.self), sizes(LayoutStyle.self), sizes(LayoutResult.self),
            sizes(LayoutState.self), sizes(Sizing.self), sizes(Optional<Sizing>.self),
            sizes(ChildPlan.self), sizes(Item.self), sizes(LayoutMetrics.self),
            sizes(FlexFactor.self), sizes(FlexRule.self),
            sizes(LayoutAttachment.self), sizes(LayoutStore.Record.self),
            sizes(LayoutStore.Child.self), sizes(LayoutDelivery.self),
        ]
    }
}

extension Duration {
    var layoutNanoseconds: Int {
        Int(components.seconds) * 1_000_000_000 + Int(components.attoseconds / 1_000_000_000)
    }
}

#if LAYOUT_DIAGNOSTICS
extension Container {
    var bufferBytes: Int {
        items.capacity * MemoryLayout<Item>.stride + lines.capacity * MemoryLayout<FlexLine>.stride
            + rowBaselines.capacity * MemoryLayout<Baselines>.stride + rows.bytes + columns.bytes
    }
}
#endif
#endif
