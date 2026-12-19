#if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
// Only the synchronous, main-actor benchmark replay compiles these probes.
// There is no observer, storage or observer dispatch in a release solve.
@MainActor
final class LayoutDiagnostics {
    static var current = LayoutDiagnostics()
    init() {}

    /// Offers answered from an earlier answer, and those worked out.
    var hits = 0
    var misses = 0
    var placements = 0
    var lines = 0
    var itemsRead = 0
    var grids = 0
    var columnProbes = 0
    var rowProbes = 0
    var occupiedCells = 0
    var invalidationVisits = 0
    var invalidationTime = Duration.zero
    var scheduleTime = Duration.zero

    var counters: [(String, Int)] {
        #if LAYOUT_PHASES
        return [
            ("invalidationNs", invalidationTime.layoutNanoseconds),
            ("scheduleRootNs", scheduleTime.layoutNanoseconds),
        ]
        #else
        return [
            ("hits", hits), ("misses", misses), ("placements", placements),
            ("lines", lines), ("itemsRead", itemsRead), ("grids", grids),
            ("columnProbes", columnProbes), ("rowProbes", rowProbes),
            ("occupiedCells", occupiedCells), ("invalidationVisits", invalidationVisits),
        ]
        #endif
    }

    static var typeSizes: [(String, Int, Int, Int)] {
        func sizes<T: ~Copyable>(_ type: T.Type, _ name: String) -> (String, Int, Int, Int) {
            (name, MemoryLayout<T>.size, MemoryLayout<T>.stride, MemoryLayout<T>.alignment)
        }
        return [
            sizes(LayoutStyle.self, "LayoutStyle"), sizes(LayoutResult.self, "LayoutResult"),
            sizes(LayoutAttachment.self, "LayoutAttachment"),
            sizes(LayoutLink.self, "LayoutLink"), sizes(BoxStyle.self, "BoxStyle"),
            sizes(RareStyle.self, "RareStyle"), sizes(Placed.self, "Placed"),
            sizes(AnswerCache.self, "AnswerCache"),
            sizes(PublishedDetails.self, "PublishedDetails"),
            sizes(Offer.self, "Offer"), sizes(Metrics.self, "Metrics"),
            sizes(FlexItem.self, "FlexItem"), sizes(FlexLine.self, "FlexLine"),
            sizes(GridCell.self, "GridCell"), sizes(GridState.self, "GridState"),
            sizes(LayoutRevision.self, "LayoutRevision"),
            sizes(LayoutDelivery.self, "LayoutDelivery"),
        ]
    }
}

extension Duration {
    var layoutNanoseconds: Int {
        Int(components.seconds) * 1_000_000_000 + Int(components.attoseconds / 1_000_000_000)
    }
}
#endif
