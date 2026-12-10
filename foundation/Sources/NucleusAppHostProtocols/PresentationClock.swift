/// The presentation a frame aims at, as the platform that displays it names
/// it.
///
/// Times are nanoseconds on the platform's presentation clock: the monotonic
/// clock on Linux and Android, and the host time base of `CACurrentMediaTime`
/// on macOS. A frame samples its animations at `presentationNanoseconds`.
package struct FrameTarget: Equatable, Sendable {
    /// When the frame is expected to reach the display.
    package var presentationNanoseconds: UInt64
    /// The latest time to submit the frame and still make that presentation.
    package var deadlineNanoseconds: UInt64
    /// The display's refresh interval, or `nil` when it presents without a
    /// fixed rate.
    package var refreshIntervalNanoseconds: UInt64?

    package init(
        presentationNanoseconds: UInt64,
        deadlineNanoseconds: UInt64,
        refreshIntervalNanoseconds: UInt64?
    ) {
        self.presentationNanoseconds = presentationNanoseconds
        self.deadlineNanoseconds = deadlineNanoseconds
        self.refreshIntervalNanoseconds = refreshIntervalNanoseconds
    }

    /// A target for a frame with no presentation history: it presents as soon
    /// as it is ready.
    package static func immediate(_ nanoseconds: UInt64) -> FrameTarget {
        FrameTarget(
            presentationNanoseconds: nanoseconds, deadlineNanoseconds: nanoseconds,
            refreshIntervalNanoseconds: nil)
    }
}

/// One presented surface's frame clock, supplied by the platform that
/// displays it: `wl_surface.frame` with `wp_presentation` feedback on Wayland,
/// the view's display link on macOS, and `Choreographer` on Android.
///
/// `arm()` requests one tick. When the platform grants it, the clock delivers
/// the frame's target to `onTick`. A clock with nothing armed delivers
/// nothing, so a surface without work, or one the platform shows nowhere,
/// renders nothing.
@MainActor
package protocol PresentationClock: AnyObject {
    /// Receives each tick's target.
    var onTick: ((FrameTarget) -> Void)? { get set }

    /// Request the next tick. Requests before it arrives coalesce.
    func arm()
}
