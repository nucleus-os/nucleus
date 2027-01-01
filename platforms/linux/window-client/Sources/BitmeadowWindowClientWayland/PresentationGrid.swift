package import BitmeadowPresentation

/// The refresh grid a surface's `wp_presentation` feedback reports, and the
/// frame target it gives a tick.
///
/// - **Fixed rate.** The output presents on a grid of refreshes anchored at
///   any presentation it reported, so a tick's frame targets the first
///   available refresh on that grid after the tick. Refreshes the compositor skipped,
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
package struct PresentationGrid: Sendable, Equatable {
    /// The latest presentation fed back, in monotonic nanoseconds.
    package private(set) var lastPresentation: UInt64?
    /// Its refresh interval, or zero when the compositor reported none.
    package private(set) var refreshNanoseconds: UInt64 = 0
    /// Whether it was timed by variable refresh.
    package private(set) var variableRate = false

    package init() {}

    /// Count a miss only on a steady fixed grid. An earliest possible
    /// variable refresh or a first target without feedback has no due slot.
    @discardableResult
    package mutating func presented(
        at nanoseconds: UInt64, refreshNanoseconds refresh: UInt64, variableRate: Bool,
        target: FrameTarget? = nil
    ) -> Bool {
        // Feedback arrives in presentation order; an older one cannot move
        // the grid back.
        if let lastPresentation, nanoseconds < lastPresentation { return false }
        lastPresentation = nanoseconds
        refreshNanoseconds = refresh
        self.variableRate = variableRate
        guard !variableRate, refresh > 0, let target, target.refreshIntervalNanoseconds == refresh,
            nanoseconds > target.presentationNanoseconds
        else { return false }
        return nanoseconds - target.presentationNanoseconds > refresh / 2
    }

    /// The target of a frame started by a tick at `now`.
    package func target(tickedAt now: UInt64, earlyCallback: UInt64? = nil) -> FrameTarget {
        guard let lastPresentation, refreshNanoseconds > 0 else { return .immediate(now) }
        if variableRate {
            return .immediate(max(now, lastPresentation &+ refreshNanoseconds))
        }
        func nextSlot(after instant: UInt64) -> UInt64 {
            instant >= lastPresentation ? (instant - lastPresentation) / refreshNanoseconds + 1 : 1
        }
        // Reserve the flip following an early callback for the outstanding
        // frame. Crossing that flip during drawing must not reserve another.
        var slots = nextSlot(after: now)
        if let earlyCallback {
            slots = max(slots, nextSlot(after: earlyCallback) &+ 1)
        }
        let presentation = lastPresentation &+ slots &* refreshNanoseconds
        // Presentation feedback does not reveal the compositor's latch deadline.
        return FrameTarget(
            presentationNanoseconds: presentation,
            deadlineNanoseconds: nil,
            refreshIntervalNanoseconds: refreshNanoseconds)
    }
}
