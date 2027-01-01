/// Runs property updates, layout and display in order over a set of roots.
///
/// Layout used to happen incidentally: the publisher called `layoutIfNeeded()`
/// on each view as it walked the tree to snapshot it. That interleaves three
/// jobs with different orderings — a `layout()` writes descendant frames, so a
/// tree being snapshotted top-down was reading geometry that later nodes were
/// still free to change, and a view could be captured before its own parent had
/// finished placing it.
///
/// Here layout completes for the whole tree, then display, then whoever asked
/// reads a tree that is entirely settled. The ordering *is* the mechanism.
@MainActor
public enum LayoutScheduler {
    /// Whether any root has outstanding property, layout or display work.
    public static func hasPendingWork(roots: [View]) -> Bool {
        roots.contains {
            $0.hasPropertyWork || $0.needsLayout || $0.subtreeLayoutNeedsUpdate || $0.needsDisplay
                || $0.subtreeDisplayNeedsUpdate
        }
    }

    /// Settle properties before layout, then display. All passes skip
    /// clean subtrees, so a steady-state frame with nothing dirty costs one
    /// flag check per root.
    public static func run(roots: [View]) {
        _ = run(roots: roots, measure: false)
    }

    static func run(roots: [View], measure: Bool) -> UInt64 {
        for root in roots {
            root.updateSubtreeProperties()
        }
        for root in roots where !root.uiContext.deferringLayoutChanges {
            repeat {
                root.layoutIfNeeded()
                // Measurement and delivery can insert views after the first
                // pass. Apply their content before paint and settle any
                // resulting intrinsic size changes in this same frame.
                guard root.hasPropertyWork else { break }
                root.updateSubtreeProperties()
            } while root.hasLayoutWork
        }
        // Display strictly after layout: `draw(in:)` reads `bounds`, which
        // layout may have just changed. Running them per-view interleaved is
        // what let a view paint at a stale size for one frame.
        let start = measure ? ContinuousClock.now : nil
        for root in roots {
            root.displayIfNeeded()
        }
        return start.map { UInt64($0.duration(to: .now) / .nanoseconds(1)) } ?? 0
    }
}
