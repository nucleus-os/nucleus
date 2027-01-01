/// Both axes of a scroll: where the content is, what moves it, and how fast
/// the fingers go.
package struct ScrollState: Equatable, Sendable {
    package var horizontal: ScrollEngine
    package var vertical: ScrollEngine
    package var horizontalSpeed = ScrollVelocityTracker()
    package var verticalSpeed = ScrollVelocityTracker()

    package init(horizontal: ScrollEngine, vertical: ScrollEngine) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    package var isTracking: Bool {
        if case .tracking = vertical.phase { true } else { false }
    }

    package var isMoving: Bool { horizontal.isMoving || vertical.isMoving }

    package func hasEnded(by time: UInt64) -> Bool {
        horizontal.hasEnded(by: time) && vertical.hasEnded(by: time)
    }

    package mutating func track(x: Double, y: Double, at time: UInt64) {
        horizontalSpeed.move(by: x, at: time)
        verticalSpeed.move(by: y, at: time)
    }

    package mutating func forgetSpeed() {
        horizontalSpeed.reset()
        verticalSpeed.reset()
    }

    /// The fingers lift. Returns whether the content may glide on.
    package mutating func lift(at time: UInt64, isCancelled: Bool) -> Bool {
        let rested = verticalSpeed.rested(until: time)
        guard vertical.feel == .trackpad else { return !isCancelled && !rested }
        // NSScrollView forgets the speed of fingers that then rested.
        // UIScrollView keeps it for content past an edge, and so do touches.
        if isCancelled || rested { forgetSpeed() }
        return !isCancelled
    }
}

/// Where a scroll is that input moves without the UI, for whoever draws it.
package protocol ScrollOffsetSource: AnyObject, Sendable {
    /// The offset to show at `time` along one axis, for a scene whose document
    /// had moved by `shift` when it was published. Every caller asking for one
    /// time gets one answer.
    func offset(vertical: Bool, at time: UInt64, shift: Double) -> Double
    /// When the content comes to rest, in nanoseconds, or nil while fingers
    /// hold it.
    var end: UInt64? { get }
    /// Call `moved` once, from any thread, when input next changes what a frame
    /// shows. Returns false when it already did since the last offset asked
    /// for, and then calls nothing.
    func awaitMove(_ moved: @escaping @Sendable () -> Void) -> Bool
}

/// A scroll that a gesture moves, for whoever receives its events. Times are
/// monotonic nanoseconds. Each call returns without waiting for the UI.
package protocol ScrollInput: AnyObject, Sendable {
    /// The fingers moved the content by `x` and `y` at `time`.
    func drag(x: Double, y: Double, at time: UInt64)
    /// The fingers left the content, or the gesture was taken from them.
    func lift(at time: UInt64, isCancelled: Bool)
    /// Fingers came back to content that still moves, and moved it by `x` and
    /// `y`. Returns false for a gesture that is not this scroll's.
    func grab(x: Double, y: Double, at time: UInt64) -> Bool
    /// Fingers rest on the trackpad, which stops a glide but not content on
    /// its way back from past an edge.
    func rest(at time: UInt64)
}
