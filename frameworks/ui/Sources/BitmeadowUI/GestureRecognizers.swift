internal import BitmeadowAnimation
public import BitmeadowGeometry

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif arch(wasm32)
import WasmLibc
#elseif os(Windows)
import CRT
#endif

private func distance(_ a: Point, _ b: Point) -> Double {
    ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
}

extension GestureRecognizer {
    /// How far a touch or a press may wander and still be held in place.
    static var slop: Double { 10 }

    /// `point` where moving ``view`` does not move it: in its superview.
    final func steady(_ point: Point) -> Point {
        guard let view, let parent = view.parentView else { return point }
        return view.convert(point, to: parent)
    }
}

/// The pointer or the touches a recognizer follows, in the order they landed.
struct GestureTouches {
    private(set) var points: [(key: InputSequenceKey, start: Point, point: Point)] = []

    var count: Int { points.count }
    var isEmpty: Bool { points.isEmpty }

    mutating func add(_ key: InputSequenceKey, at point: Point) {
        points.append((key, point, point))
    }

    /// Returns where the touch was before.
    @discardableResult
    mutating func move(_ key: InputSequenceKey, to point: Point) -> Point? {
        guard let index = points.firstIndex(where: { $0.key == key }) else { return nil }
        let previous = points[index].point
        points[index].point = point
        return previous
    }

    mutating func remove(_ key: InputSequenceKey) { points.removeAll { $0.key == key } }

    func hasWandered(beyond limit: Double) -> Bool {
        points.contains { distance($0.start, $0.point) > limit }
    }

    /// How far their middle moved since they landed.
    var travel: Point {
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(into: Point.zero) {
            $0.x += $1.point.x - $1.start.x
            $0.y += $1.point.y - $1.start.y
        }
        return Point(x: sum.x / Double(count), y: sum.y / Double(count))
    }
}

/// Recognizes one or more taps or clicks. Discrete: ``GestureRecognizer/action``
/// is called once, with the state ``GestureRecognizer/State/ended``.
/// Corresponds to `UITapGestureRecognizer`.
@MainActor
open class TapGestureRecognizer: GestureRecognizer, ~Sendable {
    /// How many taps in a row make the gesture.
    public final var numberOfTapsRequired = 1
    /// How many fingers tap together. A pointer counts as one.
    public final var numberOfTouchesRequired = 1
    /// The pointer buttons that count. Empty recognizes touches only.
    public final var buttonMask: PointerButtonMask = .left

    private var touches = GestureTouches()
    private var mostTouches = 0
    private var taps = 0
    private var firstTap: Point?

    /// The longest pause between two taps of one gesture, and how far apart
    /// they may land.
    private static let pause = 0.35
    private static let reach = 45.0

    isolated deinit {}

    open override func shouldReceive(_ event: Event) -> Bool {
        event.type == .touchDown
            || event.type == .pointerDown && buttonMask.contains(.button(event.button))
    }

    open override func handleEvent(_ event: Event) {
        guard state == .possible, pendingState == nil, let key = event.sequenceKey else { return }
        let point = steady(event.location)
        switch event.type {
        case .pointerDown, .touchDown:
            clearDeadline()
            touches.add(key, at: point)
            mostTouches = max(mostTouches, touches.count)
            if let firstTap {
                if distance(firstTap, point) > Self.reach { state = .failed }
            } else {
                firstTap = point
            }
            if mostTouches > numberOfTouchesRequired { state = .failed }
        case .pointerDragged, .touchMoved:
            touches.move(key, to: point)
            if touches.hasWandered(beyond: Self.slop) { state = .failed }
        case .pointerUp, .touchUp:
            touches.remove(key)
            guard touches.isEmpty else { return }
            guard mostTouches == numberOfTouchesRequired else {
                state = .failed
                return
            }
            mostTouches = 0
            taps += 1
            if taps == numberOfTapsRequired {
                state = .ended
            } else {
                setDeadline(after: Self.pause, from: event.timestampNanoseconds)
            }
        case .pointerCancelled, .touchCancelled:
            state = .failed
        default:
            break
        }
    }

    override func deadlinePassed() { state = .failed }

    open override func reset() {
        super.reset()
        touches = GestureTouches()
        mostTouches = 0
        taps = 0
        firstTap = nil
    }

    /// A tap leaves a recognizer that needs more taps its chance.
    open override func canPrevent(_ other: GestureRecognizer) -> Bool {
        guard let other = other as? TapGestureRecognizer else { return true }
        return other.numberOfTapsRequired <= numberOfTapsRequired
    }
}

extension View {
    /// Call `action` with where one finger taps this view `taps` times.
    /// Pointers press instead.
    final func addTouchTap(taps: Int = 1, action: @escaping @MainActor (Point) -> Void) {
        let recognizer = TapGestureRecognizer { action($0.location) }
        recognizer.numberOfTapsRequired = taps
        recognizer.buttonMask = []
        addGestureRecognizer(recognizer)
    }
}

/// Recognizes a press that stays in place. Continuous: it begins once the
/// press has lasted, changes as the press then moves, and ends when it lifts.
/// Corresponds to `UILongPressGestureRecognizer`.
@MainActor
open class LongPressGestureRecognizer: GestureRecognizer, ~Sendable {
    /// How long the press must last, in seconds.
    public final var minimumPressDuration = 0.5
    /// How far the press may move before it has lasted long enough, in points.
    public final var allowableMovement = 10.0
    /// How many fingers press together. A pointer counts as one.
    public final var numberOfTouchesRequired = 1
    /// The pointer buttons that count. Empty recognizes touches only.
    public final var buttonMask: PointerButtonMask = .left

    private var touches = GestureTouches()

    isolated deinit {}

    open override func shouldReceive(_ event: Event) -> Bool {
        event.type == .touchDown
            || event.type == .pointerDown && buttonMask.contains(.button(event.button))
    }

    open override func handleEvent(_ event: Event) {
        guard let key = event.sequenceKey else { return }
        let point = steady(event.location)
        switch event.type {
        case .pointerDown, .touchDown:
            touches.add(key, at: point)
            guard state == .possible else { return }
            if touches.count == numberOfTouchesRequired {
                setDeadline(after: minimumPressDuration, from: event.timestampNanoseconds)
            } else if touches.count > numberOfTouchesRequired {
                state = .failed
            }
        case .pointerDragged, .touchMoved:
            touches.move(key, to: point)
            if isActive {
                state = .changed
            } else if touches.hasWandered(beyond: allowableMovement) {
                state = .failed
            }
        case .pointerUp, .touchUp:
            state = isActive ? .ended : .failed
        case .pointerCancelled, .touchCancelled:
            state = .cancelled
        default:
            break
        }
    }

    override func deadlinePassed() { state = .began }

    open override func reset() {
        super.reset()
        touches = GestureTouches()
    }
}

/// Recognizes a drag. Continuous: it begins once the pointer or the fingers
/// have moved 10 points. Corresponds to `UIPanGestureRecognizer`.
@MainActor
open class PanGestureRecognizer: GestureRecognizer, ~Sendable {
    /// The fewest fingers that pan. A pointer counts as one.
    public final var minimumNumberOfTouches = 1
    /// The most fingers that pan.
    public final var maximumNumberOfTouches = Int.max
    /// The pointer buttons that pan. Empty recognizes touches only.
    public final var buttonMask: PointerButtonMask = .left
    /// Whether scrolling with two fingers on a trackpad also pans.
    public final var allowsScrolling = false

    /// How far the gesture has moved since it began, in the coordinates of
    /// the superview of ``GestureRecognizer/view``. The movement that made it
    /// begin does not count. Set it to `.zero` to read each change by itself.
    public final var translation: Point = .zero

    /// How fast the gesture moves, in points per second. At the end, the
    /// speed the fingers left with, or zero when they had come to rest.
    public private(set) final var velocity: Point = .zero

    private var touches = GestureTouches()
    private var travel: Point = .zero
    private var hasStarted = false
    private var horizontalSpeed = ScrollVelocityTracker()
    private var verticalSpeed = ScrollVelocityTracker()

    isolated deinit {}

    open override func shouldReceive(_ event: Event) -> Bool {
        switch event.type {
        case .touchDown: true
        case .pointerDown: buttonMask.contains(.button(event.button))
        case .scrollWheel: allowsScrolling && event.hasPreciseScrollingDeltas
        default: false
        }
    }

    open override func handleEvent(_ event: Event) {
        guard let key = event.sequenceKey else { return }
        switch event.type {
        case .pointerDown, .touchDown:
            touches.add(key, at: trackingPoint(event.location))
            if touches.count == 1 {
                track(.zero, at: event.timestampNanoseconds)
                pressed(event)
            } else if touches.count > maximumNumberOfTouches, state == .possible {
                state = .failed
            }
        case .pointerDragged, .touchMoved:
            var moved = false
            for sample in event.coalescedEvents + [event] {
                let point = trackingPoint(sample.location)
                guard let last = touches.move(key, to: point) else { return }
                let count = Double(touches.count)
                if move(
                    by: Point(x: (point.x - last.x) / count, y: (point.y - last.y) / count),
                    at: sample.timestampNanoseconds)
                {
                    moved = true
                }
            }
            if moved { finishMoving() }
        case .pointerUp, .touchUp:
            touches.remove(key)
            if touches.isEmpty { end(event, isCancelled: false) }
        case .pointerCancelled, .touchCancelled:
            end(event, isCancelled: true)
        case .scrollWheel:
            scroll(event)
        default:
            break
        }
    }

    private func scroll(_ event: Event) {
        switch event.scrollPhase {
        case .ended, .cancelled:
            end(event, isCancelled: event.scrollPhase == .cancelled)
        default:
            if event.scrollPhase == .began { track(.zero, at: event.timestampNanoseconds) }
            // Content follows the fingers, against the direction it scrolls.
            let distance = event.scrollDistance(lineHeight: 16)
            if move(
                by: Point(x: -distance.x, y: -distance.y), at: event.timestampNanoseconds)
            {
                finishMoving()
            }
        }
    }

    /// The one finger that pans, if one does.
    final var onlyTouch: InputSequenceKey? {
        guard touches.count == 1, let key = touches.points.first?.key, key.kind == .touch
        else { return nil }
        return key
    }

    /// The finger moved by `delta` while something else followed it.
    final func catchUp(by delta: Point) {
        guard let touch = touches.points.first else { return }
        touches.move(
            touch.key, to: Point(x: touch.point.x + delta.x, y: touch.point.y + delta.y))
        translation.x += delta.x
        translation.y += delta.y
    }

    private func finishMoving() {
        state = .changed
        finishedMoving()
    }

    /// Returns whether the gesture, once begun, moved.
    private func move(by delta: Point, at time: UInt64) -> Bool {
        track(delta, at: time)
        guard hasStarted else {
            travel.x += delta.x
            travel.y += delta.y
            guard max(1, touches.count) >= minimumNumberOfTouches, begins(after: travel) else {
                return false
            }
            hasStarted = true
            if state == .possible { state = .began }
            if isActive { started(after: travel, at: time) }
            return false
        }
        guard isActive else {
            // It may still be waiting for another gesture to fail.
            return false
        }
        translation.x += delta.x
        translation.y += delta.y
        moved(by: delta, at: time)
        return true
    }

    private func end(_ event: Event, isCancelled: Bool) {
        if isCancelled || verticalSpeed.rested(until: event.timestampNanoseconds) {
            velocity = .zero
        }
        lifted(at: event.timestampNanoseconds, isCancelled: isCancelled)
        state = isActive ? (isCancelled ? .cancelled : .ended) : .failed
    }

    private func track(_ delta: Point, at time: UInt64) {
        horizontalSpeed.move(by: delta.x, at: time)
        verticalSpeed.move(by: delta.y, at: time)
        velocity = Point(x: horizontalSpeed.velocity, y: verticalSpeed.velocity)
    }

    open override func reset() {
        super.reset()
        touches = GestureTouches()
        travel = .zero
        hasStarted = false
        translation = .zero
        velocity = .zero
        horizontalSpeed.reset()
        verticalSpeed.reset()
    }

    // MARK: What a scroll view adds

    func trackingPoint(_ point: Point) -> Point { steady(point) }
    func begins(after travel: Point) -> Bool { distance(.zero, travel) > Self.slop }
    func pressed(_ event: Event) {}
    func started(after travel: Point, at time: UInt64) {}
    func moved(by delta: Point, at time: UInt64) {}
    func finishedMoving() {}
    func lifted(at time: UInt64, isCancelled: Bool) {}
}

/// Recognizes a quick stroke in one direction. Discrete. Corresponds to
/// `UISwipeGestureRecognizer`.
@MainActor
open class SwipeGestureRecognizer: GestureRecognizer, ~Sendable {
    /// Where a swipe goes.
    public enum Direction: Sendable, Hashable { case left, right, up, down }

    /// The direction that counts.
    public final var direction = Direction.right
    /// How many fingers swipe together. A pointer counts as one.
    public final var numberOfTouchesRequired = 1
    /// The pointer buttons that count. Empty recognizes touches only, the
    /// default.
    public final var buttonMask: PointerButtonMask = []

    private var touches = GestureTouches()

    private static let length = 50.0
    private static let drift = 30.0
    private static let duration = 0.5

    isolated deinit {}

    open override func shouldReceive(_ event: Event) -> Bool {
        event.type == .touchDown
            || event.type == .pointerDown && buttonMask.contains(.button(event.button))
    }

    open override func handleEvent(_ event: Event) {
        guard state == .possible, pendingState == nil, let key = event.sequenceKey else { return }
        let point = steady(event.location)
        switch event.type {
        case .pointerDown, .touchDown:
            touches.add(key, at: point)
            if touches.count == 1 {
                setDeadline(after: Self.duration, from: event.timestampNanoseconds)
            } else if touches.count > numberOfTouchesRequired {
                state = .failed
            }
        case .pointerDragged, .touchMoved:
            touches.move(key, to: point)
            let travel = touches.travel
            let (along, across) =
                switch direction {
                case .left: (-travel.x, travel.y)
                case .right: (travel.x, travel.y)
                case .up: (-travel.y, travel.x)
                case .down: (travel.y, travel.x)
                }
            if abs(across) > Self.drift || along < -Self.slop {
                state = .failed
            } else if along > Self.length, touches.count == numberOfTouchesRequired {
                state = .ended
            }
        default:
            state = .failed
        }
    }

    override func deadlinePassed() { state = .failed }

    open override func reset() {
        super.reset()
        touches = GestureTouches()
    }
}

/// Recognizes two fingers moving apart or together, on a touch screen or a
/// trackpad. Continuous. Corresponds to `UIPinchGestureRecognizer`.
@MainActor
open class PinchGestureRecognizer: GestureRecognizer, ~Sendable {
    /// The scale since the gesture began: `2` is twice as far apart. Set it
    /// to `1` to read each change by itself.
    public final var scale = 1.0

    private var touches = GestureTouches()
    private var span: Double?

    isolated deinit {}

    open override func shouldReceive(_ event: Event) -> Bool {
        event.type == .touchDown || event.type == .magnify
    }

    open override func handleEvent(_ event: Event) {
        if event.type == .magnify {
            followTrackpad(event) { scale *= max(0, 1 + event.magnification) }
            return
        }
        followTouches(event, &touches) { first, second in
            let distance = distance(first, second)
            guard let span, span > 0 else {
                self.span = distance
                return
            }
            if isActive {
                scale *= distance / span
                self.span = distance
                state = .changed
            } else if abs(distance - span) > Self.slop {
                self.span = distance
                state = .began
            }
        }
    }

    open override func reset() {
        super.reset()
        touches = GestureTouches()
        span = nil
        scale = 1
    }
}

/// Recognizes two fingers turning, on a touch screen or a trackpad.
/// Continuous. Corresponds to `UIRotationGestureRecognizer`.
@MainActor
open class RotationGestureRecognizer: GestureRecognizer, ~Sendable {
    /// The angle since the gesture began, in degrees, counterclockwise
    /// positive as in ``Event/rotation``. Set it to `0` to read each change
    /// by itself.
    public final var rotation = 0.0

    private var touches = GestureTouches()
    private var angle: Double?

    isolated deinit {}

    open override func shouldReceive(_ event: Event) -> Bool {
        event.type == .touchDown || event.type == .rotate
    }

    open override func handleEvent(_ event: Event) {
        if event.type == .rotate {
            followTrackpad(event) { rotation += event.rotation }
            return
        }
        followTouches(event, &touches) { first, second in
            // Y points down, so a counterclockwise turn lowers the angle.
            let current = -atan2(second.y - first.y, second.x - first.x) * 180 / .pi
            guard let angle else {
                self.angle = current
                return
            }
            let turn = (current - angle).remainder(dividingBy: 360)
            if isActive {
                rotation += turn
                self.angle = current
                state = .changed
            } else if abs(turn) * .pi / 180 * distance(first, second) / 2 > Self.slop {
                self.angle = current
                state = .began
            }
        }
    }

    open override func reset() {
        super.reset()
        touches = GestureTouches()
        angle = nil
        rotation = 0
    }
}

extension GestureRecognizer {
    /// One event of a trackpad gesture, whose change `apply` adds.
    fileprivate final func followTrackpad(_ event: Event, apply: () -> Void) {
        switch event.scrollPhase {
        case .ended: state = isActive ? .ended : .failed
        case .cancelled: state = .cancelled
        default:
            apply()
            state = isActive ? .changed : .began
            if event.scrollPhase == .none, isActive { state = .ended }
        }
    }

    /// Follow the first two touches, calling `update` with both.
    fileprivate final func followTouches(
        _ event: Event, _ touches: inout GestureTouches, update: (Point, Point) -> Void
    ) {
        guard let key = event.sequenceKey else { return }
        let point = steady(event.location)
        let isFollowed = touches.points.prefix(2).contains { $0.key == key }
        switch event.type {
        case .touchDown:
            touches.add(key, at: point)
            guard touches.count == 2 else { return }
        case .touchMoved:
            touches.move(key, to: point)
        case .touchUp:
            touches.remove(key)
            if isFollowed, isActive { state = .ended }
            return
        default:
            state = .cancelled
            return
        }
        guard touches.count >= 2, isOpen else { return }
        let (first, second) = (touches.points[0].point, touches.points[1].point)
        if let view, let parent = view.parentView {
            location = view.convert(
                Point(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2), from: parent)
        } else {
            location = Point(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
        }
        update(first, second)
    }
}

/// Follows the pointer over a view while no button is down. Continuous: it
/// begins as the pointer arrives and ends as it leaves. It neither prevents
/// other gestures nor is prevented. Corresponds to
/// `UIHoverGestureRecognizer`.
@MainActor
open class HoverGestureRecognizer: GestureRecognizer, ~Sendable {
    isolated deinit {}

    /// Hovering is not a press, so there is none to receive.
    open override func shouldReceive(_ event: Event) -> Bool { false }
}
