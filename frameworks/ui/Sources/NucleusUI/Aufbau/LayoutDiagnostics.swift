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
    var rootDistributions = 0
    var placementVisits = 0
    var invalidationVisits = 0
    var enqueueAttempts = 0
    var queuedEdits = 0
    var drainedEdits = 0
    var queueGrowths = 0
    var dirtyBranches = 0
    var freezeRounds = 0
    var factorScans = 0
    var occupiedCells = 0
    var plansBuilt = 0
    var fixedLines = 0
    var equalLines = 0
    var equalResumes = 0
    var sizingTime = Duration.zero
    var placementTime = Duration.zero
    var invalidationTime = Duration.zero
    var drainTime = Duration.zero

    // Live array capacity, including unfinished ancestors. The placement
    // stack can itself initiate sizing of an absolutely positioned child.
    private var sizingStack = 0
    private var placement = 0
    private var assignments = 0
    private var branches = 0
    private var peak = 0

    func sizingBuffers(stack: Int) {
        sizingStack = stack
        temporaryBuffer(0)
    }

    func placementBuffers(_ bytes: Int) {
        placement = bytes
        temporaryBuffer(0)
    }

    func assignmentBuffers(_ bytes: Int) {
        assignments = bytes
        temporaryBuffer(0)
    }

    func branchBuffer(_ bytes: Int) {
        branches = bytes
        temporaryBuffer(0)
    }

    func temporaryBuffer(_ bytes: Int) {
        peak = max(peak, placement + sizingStack + assignments + branches + bytes)
    }

    var counters: [(String, Int)] {
        #if LAYOUT_PHASES
        return [
            ("invalidationNs", invalidationTime.layoutNanoseconds),
            ("drainNs", drainTime.layoutNanoseconds),
            ("sizingNs", sizingTime.layoutNanoseconds),
            ("placementNs", placementTime.layoutNanoseconds),
        ]
        #else
        precondition(placement == 0 && sizingStack == 0 && assignments == 0 && branches == 0)
        return [
            ("sizingVisits", sizingVisits), ("placementVisits", placementVisits),
            ("rootDistributions", rootDistributions),
            ("invalidationVisits", invalidationVisits), ("hits", lookups - misses),
            ("misses", misses), ("stores", stores), ("displacements", displacements),
            ("invalidatedEntries", invalidatedEntries), ("freezeRounds", freezeRounds),
            ("factorScans", factorScans), ("peakStackAndItemBytes", peak),
            ("occupiedCells", occupiedCells), ("plansBuilt", plansBuilt),
            ("fixedLines", fixedLines), ("equalLines", equalLines), ("equalResumes", equalResumes),
            ("enqueueAttempts", enqueueAttempts), ("queuedEdits", queuedEdits),
            ("drainedEdits", drainedEdits),
            ("queueGrowths", queueGrowths), ("dirtyBranches", dirtyBranches),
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
            sizes(LayoutRules.self), sizes(MeasurementPayload.self), sizes(SizingFrame.self),
            sizes(Placement.self), sizes(LayoutBranch.self),
        ]
    }
}

extension Duration {
    var layoutNanoseconds: Int {
        Int(components.seconds) * 1_000_000_000 + Int(components.attoseconds / 1_000_000_000)
    }
}

#endif
