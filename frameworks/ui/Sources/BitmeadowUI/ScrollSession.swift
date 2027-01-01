internal import BitmeadowAnimation
internal import BitmeadowSynchronization

/// A scroll that input moves without the UI.
///
/// The UI makes one when a scroll view's gesture begins and grants it the rest
/// of that gesture. From then on whoever receives input feeds it, the renderer
/// asks where the content is at the time it draws, and the UI takes in what
/// happened whenever it runs. The grant lasts until the content rests or the
/// UI takes the gesture back. After that nothing feeds it, and scenes that
/// still name it keep showing where it ended.
///
/// Its lock stays inside this module. Input reaches it as a `ScrollInput` and
/// the renderer as a `ScrollOffsetSource`.
final class ScrollSession: ScrollInput, ScrollOffsetSource {
    private struct Storage {
        var scroll: ScrollState
        /// How far the document moved under the content since the session
        /// began, as when rows above are measured.
        var shift = (x: 0.0, y: 0.0)
        /// The offsets with content to show.
        var prepared = (x: anywhere, y: anywhere)
        /// The offsets that are no news to the UI, or nil when each one is.
        var quiet: (x: ClosedRange<Double>, y: ClosedRange<Double>)?
        /// Whether a release needs nothing from the UI.
        var releases: Bool
        var isHeld = true
        var isAnnounced = false
        /// The latest time anyone showed the content at.
        var shownTime: UInt64 = 0
        /// What was shown lately, without the shift, so that everything in one
        /// frame sees one offset while input goes on.
        var shown: [(time: UInt64, x: Double, y: Double)] = []
        /// How far the fingers moved the content.
        var travel = (x: 0.0, y: 0.0)
        /// Whether input came since the newest entry in `shown`.
        var isNews = false
        /// Whoever waits for the next input to draw it.
        var moved: (@Sendable () -> Void)?

        /// Input changed what a frame shows.
        mutating func takeMoved() -> (@Sendable () -> Void)? {
            isNews = true
            defer { moved = nil }
            return moved
        }

        static let anywhere = -Double.infinity...Double.infinity
    }

    private let storage: Lock<Storage>
    private let wake: @Sendable () -> Void

    /// Take over `scroll`, which fingers hold. `wake` asks the UI to take in
    /// what the session did.
    init(
        _ scroll: ScrollState, releases: Bool = true, wake: @escaping @Sendable () -> Void = {}
    ) {
        storage = Lock(Storage(scroll: scroll, releases: releases))
        self.wake = wake
    }

    // MARK: Input

    func drag(x: Double, y: Double, at time: UInt64) {
        let (announces, moved) = storage.withLock { state -> (Bool, (@Sendable () -> Void)?) in
            guard state.isHeld else { return (false, nil) }
            let moved = state.takeMoved()
            state.scroll.horizontal.drag(by: x)
            state.scroll.vertical.drag(by: y)
            state.scroll.track(x: x, y: y, at: time)
            state.travel.x += x
            state.travel.y += y
            if let quiet = state.quiet,
                quiet.x.contains(state.scroll.horizontal.offset(at: time)),
                quiet.y.contains(state.scroll.vertical.offset(at: time))
            {
                return (false, moved)
            }
            return (Self.announce(&state), moved)
        }
        moved?()
        if announces { wake() }
    }

    func lift(at time: UInt64, isCancelled: Bool) {
        let (announces, moved) = storage.withLock { state -> (Bool, (@Sendable () -> Void)?) in
            guard state.isHeld else { return (false, nil) }
            state.isHeld = false
            let moved = state.takeMoved()
            guard state.releases else { return (Self.announce(&state), moved) }
            let glides = state.scroll.lift(at: time, isCancelled: isCancelled)
            // The last frame showed the content as the fingers had it then, so
            // the motion goes on from that frame.
            let began = max(time, state.shownTime)
            let velocity = (
                x: state.scroll.horizontalSpeed.velocity, y: state.scroll.verticalSpeed.velocity
            )
            state.scroll.horizontal.release(
                at: began, from: state.scroll.horizontal.offset(at: began), velocity: velocity.x,
                glides: glides)
            state.scroll.vertical.release(
                at: began, from: state.scroll.vertical.offset(at: began), velocity: velocity.y,
                glides: glides)
            return (Self.announce(&state), moved)
        }
        moved?()
        if announces { wake() }
    }

    func grab(x: Double, y: Double, at time: UInt64) -> Bool {
        let announces = storage.withLock { state -> Bool? in
            let time = max(time, state.shownTime)
            guard !state.isHeld, state.releases, state.scroll.isMoving,
                !state.scroll.hasEnded(by: time)
            else { return nil }
            let limits =
                abs(y) >= abs(x) ? state.scroll.vertical.limits : state.scroll.horizontal.limits
            guard limits.high > limits.low else { return nil }
            Self.hold(&state, at: time)
            return Self.announce(&state)
        }
        guard let announces else { return false }
        if announces { wake() }
        return true
    }

    func rest(at time: UInt64) {
        storage.withLock { state in
            let time = max(time, state.shownTime)
            guard !state.isHeld, state.scroll.isMoving else { return }
            Self.resume(&state, until: time)
            let x = state.scroll.horizontal.offset(at: time)
            let y = state.scroll.vertical.offset(at: time)
            guard state.scroll.horizontal.limits.overscroll(x) == 0,
                state.scroll.vertical.limits.overscroll(y) == 0
            else { return }
            state.scroll.horizontal.rest(at: x)
            state.scroll.vertical.rest(at: y)
        }
    }

    private static func hold(_ state: inout Storage, at time: UInt64) {
        resume(&state, until: time)
        let x = state.scroll.horizontal.offset(at: time)
        let y = state.scroll.vertical.offset(at: time)
        state.scroll.horizontal.hold(at: x, feel: state.scroll.horizontal.feel)
        state.scroll.vertical.hold(at: y, feel: state.scroll.vertical.feel)
        state.scroll.forgetSpeed()
        state.isHeld = true
    }

    /// Content that ran out of prepared rows is where it was held.
    private static func resume(_ state: inout Storage, until time: UInt64) {
        state.scroll.horizontal.resume(holding: state.prepared.x, until: time)
        state.scroll.vertical.resume(holding: state.prepared.y, until: time)
    }

    private static func announce(_ state: inout Storage) -> Bool {
        defer { state.isAnnounced = true }
        return !state.isAnnounced
    }

    // MARK: Presentation

    func offset(vertical: Bool, at time: UInt64, shift: Double) -> Double {
        storage.withLock { state in
            let shown: (time: UInt64, x: Double, y: Double)
            if let known = state.shown.first(where: { $0.time == time }) {
                shown = known
            } else {
                shown = (
                    time, state.scroll.horizontal.offset(at: time) - state.shift.x,
                    state.scroll.vertical.offset(at: time) - state.shift.y
                )
                state.shownTime = max(state.shownTime, time)
                if state.shown.count == 4 { state.shown.removeFirst() }
                state.shown.append(shown)
                state.isNews = false
            }
            return (vertical ? shown.y : shown.x) + shift
        }
    }

    var end: UInt64? {
        storage.withLock { state in
            guard !state.scroll.isTracking else { return nil }
            return [state.scroll.horizontal, state.scroll.vertical].compactMap { engine in
                engine.path.map { path, began in
                    began + UInt64((path.duration * 1_000_000_000).rounded(.up))
                }
            }.max() ?? 0
        }
    }

    func awaitMove(_ moved: @escaping @Sendable () -> Void) -> Bool {
        storage.withLock { state in
            guard !state.isNews else { return false }
            state.moved = moved
            return true
        }
    }

    // MARK: The UI

    /// Whether fingers hold the content.
    var isHeld: Bool { storage.withLock { $0.isHeld } }

    /// How far the fingers moved the content.
    var travel: (x: Double, y: Double) { storage.withLock { $0.travel } }

    var shift: (x: Double, y: Double) { storage.withLock { $0.shift } }

    /// The scroll as it is now. The next change is news again.
    func take() -> ScrollState {
        storage.withLock { state in
            state.isAnnounced = false
            return state.scroll
        }
    }

    /// Change the scroll between two events. `x` and `y` are how far the
    /// document moves with it.
    func update(
        x: Double = 0, y: Double = 0, _ body: (inout ScrollState) -> Void
    ) -> ScrollState {
        storage.withLock { state in
            body(&state.scroll)
            state.shift.x += x
            state.shift.y += y
            return state.scroll
        }
    }

    /// What the UI has ready, which of it is no news, and whether a release
    /// needs nothing from the UI.
    func expect(
        prepared: (x: ClosedRange<Double>, y: ClosedRange<Double>),
        quiet: (x: ClosedRange<Double>, y: ClosedRange<Double>)?, releases: Bool
    ) {
        storage.withLock { state in
            state.prepared = prepared
            state.quiet = quiet
            state.releases = releases
        }
    }
}
