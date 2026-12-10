package import NucleusAppHostProtocols

/// The refresh grid a surface's `wp_presentation` feedback reports, and the
/// frame target it gives a tick.
///
/// - **Fixed rate.** The output presents on a grid of refreshes anchored at
///   any presentation it reported, so a tick's frame targets the first
///   refresh on that grid after the tick. Refreshes the compositor skipped,
///   frames it discarded, and ticks no presentation fed back fall on the same
///   grid. A version 2 compositor's nonzero refresh is taken as fixed.
/// - **Variable rate.** The output showed the frame as soon as it was ready,
///   no sooner than the reported fastest refresh after the previous one, so
///   a tick's frame targets that earliest time or the tick, whichever is
///   later.
/// - **No refresh.** The frame presents as soon as it is ready: its target is
///   the tick.
///
/// Each feedback carries its output's refresh, so a surface that moves to an
/// output with another rate re-anchors with its first feedback there.
package struct PresentationGrid: Equatable {
    /// The latest presentation fed back, in monotonic nanoseconds.
    package private(set) var lastPresentation: UInt64?
    /// Its refresh interval, or zero when the compositor reported none.
    package private(set) var refreshNanoseconds: UInt64 = 0
    /// Whether it was timed by variable refresh.
    package private(set) var variableRate = false

    package init() {}

    /// Record a frame's presentation.
    package mutating func presented(
        at nanoseconds: UInt64, refreshNanoseconds refresh: UInt64, variableRate: Bool
    ) {
        // Feedback arrives in presentation order; an older one cannot move
        // the grid back.
        if let lastPresentation, nanoseconds < lastPresentation { return }
        lastPresentation = nanoseconds
        refreshNanoseconds = refresh
        self.variableRate = variableRate
    }

    /// The target of a frame started by a tick at `now`.
    package func target(tickedAt now: UInt64) -> FrameTarget {
        guard let lastPresentation, refreshNanoseconds > 0 else { return .immediate(now) }
        if variableRate {
            return .immediate(max(now, lastPresentation &+ refreshNanoseconds))
        }
        let refreshes =
            now >= lastPresentation ? (now - lastPresentation) / refreshNanoseconds + 1 : 1
        let presentation = lastPresentation &+ refreshes &* refreshNanoseconds
        // A Wayland client cannot learn when the compositor latches commits,
        // so the frame has until one refresh before its presentation.
        return FrameTarget(
            presentationNanoseconds: presentation,
            deadlineNanoseconds: presentation &- refreshNanoseconds,
            refreshIntervalNanoseconds: refreshNanoseconds)
    }
}
