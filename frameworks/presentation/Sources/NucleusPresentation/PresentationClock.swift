/// The presentation a frame aims at, as the platform that displays it names
/// it.
///
/// Times are nanoseconds on the platform's presentation clock: the monotonic
/// clock on Linux and Android, and the host time base of `CACurrentMediaTime`
/// on macOS. A frame samples its animations at `presentationNanoseconds`.
package struct FrameTarget: Equatable, Sendable {
    /// When the frame is expected to reach the display.
    package var presentationNanoseconds: UInt64
    /// The platform's submission deadline, or `nil` when the host supplies only a target.
    package var deadlineNanoseconds: UInt64?
    /// The host's expected frame interval, or `nil` when unknown or variable.
    /// Use successive targets to measure elapsed time across skipped opportunities.
    package var refreshIntervalNanoseconds: UInt64?

    package init(
        presentationNanoseconds: UInt64,
        deadlineNanoseconds: UInt64?,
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
            presentationNanoseconds: nanoseconds, deadlineNanoseconds: nil,
            refreshIntervalNanoseconds: nil)
    }

    /// What a frame begun at `now` aims at when this was the target a tick
    /// named. A surface that rests keeps the target of its last tick, and an
    /// animation begun at one long past would already be over.
    package func reachable(at now: UInt64) -> FrameTarget {
        guard presentationNanoseconds <= now else { return self }
        guard let refresh = refreshIntervalNanoseconds, refresh > 0 else { return .immediate(now) }
        let missed = (now - presentationNanoseconds) / refresh + 1
        return FrameTarget(
            presentationNanoseconds: presentationNanoseconds + missed * refresh,
            deadlineNanoseconds: nil, refreshIntervalNanoseconds: refresh)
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

/// Input-to-presentation latency, measured per surface: from when an input
/// event occurred to the presentation of the first frame that shows it.
///
/// A scene's frame hands the timestamps of the input it dispatched to its
/// surface; the surface's next present carries them, and that present's
/// feedback closes them. A frame that presents nothing drops them, since the
/// input changed nothing shown.
package struct InputLatencyLog: Equatable, Sendable {
    /// How many recent latencies the log keeps.
    package static let capacity = 256

    /// Recent latencies in nanoseconds, oldest first.
    package private(set) var recentNanoseconds: [UInt64] = []
    /// Every latency closed since the surface appeared.
    package private(set) var count: UInt64 = 0

    package init() {}

    /// Close the latency of input that occurred at each of `occurred` and
    /// was shown by the presentation at `presentedNanoseconds`.
    package mutating func presented(_ occurred: [UInt64], atNanoseconds presented: UInt64) {
        for timestamp in occurred where timestamp <= presented {
            if recentNanoseconds.count == Self.capacity { recentNanoseconds.removeFirst() }
            recentNanoseconds.append(presented - timestamp)
            count &+= 1
        }
    }
}
