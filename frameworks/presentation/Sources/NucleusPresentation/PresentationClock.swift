/// The presentation a frame aims at, as the platform that displays it names
/// it.
///
/// Times are nanoseconds on the platform's presentation clock: the monotonic
/// clock on Linux and Android, and the host time base of `CACurrentMediaTime`
/// on macOS. A frame samples its animations at `presentationNanoseconds`.
package struct FrameTarget: Equatable, Sendable {
    /// Receipt of the callback that started the work. A synthetic target
    /// without a callback cannot measure the cost of a display turn.
    package var callbackNanoseconds: UInt64?

    /// When the frame is expected to reach the display.
    package private(set) var presentationNanoseconds: UInt64
    /// Only a time named by the host can measure error against its target.
    /// A locally predicted slot or earliest possible refresh cannot.
    package private(set) var hostSupplied: Bool
    /// The platform's submission deadline, or `nil` when the host supplies only a target.
    package var deadlineNanoseconds: UInt64?
    /// The host's expected frame interval, or `nil` when unknown or variable.
    /// Use successive targets to measure elapsed time across skipped opportunities.
    package var refreshIntervalNanoseconds: UInt64?

    package init(
        presentationNanoseconds: UInt64,
        deadlineNanoseconds: UInt64?,
        refreshIntervalNanoseconds: UInt64?,
        hostSupplied: Bool = false
    ) {
        self.presentationNanoseconds = presentationNanoseconds
        self.hostSupplied = hostSupplied
        self.deadlineNanoseconds = deadlineNanoseconds
        self.refreshIntervalNanoseconds = refreshIntervalNanoseconds
    }

    /// A target for a frame with no presentation history: it presents as soon
    /// as it is ready.
    package static func immediate(_ nanoseconds: UInt64) -> FrameTarget {
        FrameTarget(
            presentationNanoseconds: nanoseconds, deadlineNanoseconds: nil,
            refreshIntervalNanoseconds: nil)
    }

    /// What a frame begun at `now` aims at when this was the target a tick
    /// named. A surface that rests keeps the target of its last tick, and an
    /// animation begun at one long past would already be over.
    package func reachable(at now: UInt64) -> FrameTarget {
        guard presentationNanoseconds <= now else { return self }
        guard let refresh = refreshIntervalNanoseconds, refresh > 0 else {
            var target = Self.immediate(now)
            target.callbackNanoseconds = callbackNanoseconds
            return target
        }
        let missed = (now - presentationNanoseconds) / refresh + 1
        var target = self
        target.presentationNanoseconds += missed * refresh
        target.hostSupplied = false
        target.deadlineNanoseconds = nil
        return target
    }
}

/// One presented surface's frame clock, supplied by the platform that
/// displays it: `wl_surface.frame` with `wp_presentation` feedback on Wayland,
/// the layer's Metal display link on macOS, and `Choreographer` on Android.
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
