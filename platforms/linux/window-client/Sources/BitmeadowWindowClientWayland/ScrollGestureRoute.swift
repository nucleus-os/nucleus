#if os(Linux)
package import BitmeadowAnimation
package import BitmeadowGeometry
internal import BitmeadowSynchronization
package import WaylandClientDispatch
import WindowClientRuntime

/// Sends the rest of a gesture to the scroll session the UI granted it to.
///
/// The connection's thread asks it about every message of the seat's pointer
/// and touches. While a session has a gesture, its movement goes there and the
/// UI hears only how it ends. Messages the UI has not reached when it grants a
/// session are kept in order here too, so the session starts right after the
/// last one the UI handled: none is lost and none is applied twice.
package final class ScrollGestureRoute: WaylandInputGate {
    package enum Gesture: Sendable {
        case trackpad
        /// The touch `id`, and what a step to the right and one down on the
        /// surface are in the scroll view.
        case touch(id: Int32, right: Point, down: Point)
    }

    private struct Grant {
        let session: any ScrollInput
        var gesture: Gesture
        var isHeld = true
        /// Whether something came between, so the next gesture is the UI's.
        var isInterrupted = false
        var touch = Point()
    }

    private struct Message {
        let serial: UInt64
        let events: [WaylandInputEvent]
        var delivery = WaylandInputDelivery.all
    }

    private struct State {
        var clock = SeatEventClock()
        var nextSerial: UInt64 = 0
        /// The messages on their way to the UI, oldest first.
        var pending: [Message] = []
        /// The last one the UI got.
        var latest: [WaylandInputEvent] = []
        /// Where the UI has each touch.
        var touches: [Int32: Point] = [:]
        var grant: Grant?
    }

    private let state = Lock(State())
    private let now: @Sendable () -> UInt64

    package init(
        now: @escaping @Sendable () -> UInt64 = {
            BitmeadowWindowClientMonotonicClock.nowNanoseconds()
        }
    ) {
        self.now = now
    }

    /// The monotonic time of an event the compositor stamped `time`.
    package func nanoseconds(of time: UInt32) -> UInt64 {
        state.withLock { $0.clock.nanoseconds(of: time, readAt: now()) }
    }

    // MARK: The UI

    /// Give `session` what follows the last message the UI got. Returns false
    /// when that gesture is over already.
    package func handOver(_ gesture: Gesture, to session: any ScrollInput) -> Bool {
        let now = now()
        return state.withLock { state in
            guard state.grant?.isHeld != true else { return false }
            var grant = Grant(session: session, gesture: gesture)
            switch gesture {
            case .trackpad:
                let isOver = state.latest.contains {
                    if case .axisStop = $0 { true } else { $0 == .pointerLeft }
                }
                guard !isOver else { return false }
            case .touch(let id, _, _):
                guard let point = state.touches[id] else { return false }
                grant.touch = point
            }
            state.grant = grant
            // What an earlier session had stays with it.
            for index in state.pending.indices where state.pending[index].delivery == .all {
                state.pending[index].delivery = Self.route(
                    state.pending[index].events, in: &state, at: now)
            }
            return true
        }
    }

    /// Send what follows to the UI again. Nothing moves `session` afterward.
    package func takeBack(_ session: any ScrollInput) {
        state.withLock { if $0.grant?.session === session { $0.grant = nil } }
    }

    /// The seat lost its devices.
    package func cancel() {
        let now = now()
        state.withLock { state in
            state.grant?.session.lift(at: now, isCancelled: true)
            state.grant = nil
        }
    }

    // MARK: WaylandInputGate

    package func admit(_ events: [WaylandInputEvent]) -> UInt64? {
        let now = now()
        return state.withLock { state in
            // The first event sets the clock, whoever asks for its time.
            for event in events {
                switch event {
                case .axis(let time, _, _), .axisStop(let time), .touchMotion(let time, _, _, _),
                    .touchUp(let time, _), .hold(let time):
                    _ = state.clock.nanoseconds(of: time, readAt: now)
                default: break
                }
            }
            let delivery = Self.route(events, in: &state, at: now)
            guard delivery != .none else { return nil }
            state.nextSerial += 1
            state.pending.append(
                Message(serial: state.nextSerial, events: events, delivery: delivery))
            return state.nextSerial
        }
    }

    package func deliver(_ serial: UInt64) -> WaylandInputDelivery {
        state.withLock { state in
            guard let index = state.pending.firstIndex(where: { $0.serial == serial }) else {
                return .none
            }
            let message = state.pending[index]
            state.pending.removeSubrange(...index)
            guard message.delivery != .none else { return .none }
            state.latest = message.events
            for event in message.events {
                switch event {
                case .touchDown(let id, let x, let y), .touchMotion(_, let id, let x, let y):
                    state.touches[id] = Point(x: x, y: y)
                case .touchUp(_, let id): state.touches[id] = nil
                case .touchCancel: state.touches.removeAll()
                default: break
                }
            }
            return message.delivery
        }
    }

    // MARK: Routing

    private static func route(
        _ events: [WaylandInputEvent], in state: inout State, at now: UInt64
    ) -> WaylandInputDelivery {
        switch state.grant?.gesture {
        case nil: .all
        case .trackpad: routeTrackpad(events, in: &state, at: now)
        case .touch: routeTouch(events, in: &state, at: now)
        }
    }

    private static func routeTrackpad(
        _ events: [WaylandInputEvent], in state: inout State, at now: UInt64
    ) -> WaylandInputDelivery {
        guard var grant = state.grant else { return .all }
        defer { state.grant = grant.isInterrupted && !grant.isHeld ? nil : grant }
        var moved: (time: UInt32, x: Double, y: Double)?
        var stopped: UInt32?
        var isFinger = false
        for event in events {
            switch event {
            case .axisSource(let source): isFinger = source == 1
            case .axis(let time, let vertical, let value):
                var sum = moved ?? (time, 0, 0)
                sum.time = time
                if vertical { sum.y += value } else { sum.x += value }
                moved = sum
            case .axisStop(let time): stopped = time
            case .pointerEntered, .pointerLeft:
                // The content under the pointer changed, as when the screen
                // locks.
                if grant.isHeld { grant.session.lift(at: now, isCancelled: true) }
                grant.isHeld = false
                grant.isInterrupted = true
                return .all
            case .pointerChanged, .touchDown: grant.isInterrupted = true
            case .hold(let time):
                guard !grant.isHeld else { return .all }
                grant.session.rest(at: state.clock.nanoseconds(of: time, readAt: now))
                return .all
            case .axisDetail, .pointerFrame, .touchMotion, .touchUp, .touchCancel: break
            }
        }
        if let moved {
            let time = state.clock.nanoseconds(of: moved.time, readAt: now)
            if !grant.isHeld {
                guard isFinger, !grant.isInterrupted,
                    grant.session.grab(x: moved.x, y: moved.y, at: time)
                else {
                    grant.isInterrupted = true
                    return .all
                }
                grant.isHeld = true
            }
            guard isFinger else { return .all }
            grant.session.drag(x: moved.x, y: moved.y, at: time)
        }
        if let stopped, grant.isHeld {
            grant.session.lift(
                at: state.clock.nanoseconds(of: stopped, readAt: now), isCancelled: false)
            grant.isHeld = false
            // Moving the pointer during the gesture says nothing about the
            // next one until it moves again.
            grant.isInterrupted = false
            return .withoutAxes
        }
        // What came with the movement still belongs to the UI.
        guard moved != nil else { return .all }
        return events.contains(.pointerChanged) ? .withoutAxes : .none
    }

    private static func routeTouch(
        _ events: [WaylandInputEvent], in state: inout State, at now: UInt64
    ) -> WaylandInputDelivery {
        guard var grant = state.grant, case .touch(let id, let right, let down) = grant.gesture
        else { return .all }
        // A touch event is a message of its own.
        switch events.first {
        case .touchMotion(let time, id, let x, let y):
            let step = Point(x: x - grant.touch.x, y: y - grant.touch.y)
            grant.touch = Point(x: x, y: y)
            state.grant = grant
            // The content follows the finger, against the direction it
            // scrolls.
            grant.session.drag(
                x: -(right.x * step.x + down.x * step.y),
                y: -(right.y * step.x + down.y * step.y),
                at: state.clock.nanoseconds(of: time, readAt: now))
            return .none
        case .touchUp(let time, id):
            grant.session.lift(
                at: state.clock.nanoseconds(of: time, readAt: now), isCancelled: false)
            state.grant = nil
        case .touchCancel:
            grant.session.lift(at: now, isCancelled: true)
            state.grant = nil
        case .touchDown:
            // The UI follows two fingers.
            state.grant = nil
        default: break
        }
        return .all
    }
}
#endif
