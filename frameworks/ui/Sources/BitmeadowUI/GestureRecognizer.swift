public import BitmeadowGeometry

/// Decides whether the pointer, touch and trackpad input over a view is one
/// particular gesture. Corresponds to `UIGestureRecognizer`.
///
/// Attach a recognizer with ``View/addGestureRecognizer(_:)``. It sees the
/// input that begins on its view or on a view inside it, before those views
/// do, and calls ``action`` as its ``state`` changes.
///
/// One recognizer wins by default: when it recognizes, the others following
/// the same input fail, and the view that was handling the press receives a
/// cancellation. A ``delegate`` can let two recognize together, and
/// ``require(toFail:)`` makes one wait for another.
///
/// Subclass it for a gesture of your own: override ``handleEvent(_:)``, set
/// ``state`` as the gesture develops, and clear your own properties in
/// ``reset()``.
@MainActor
open class GestureRecognizer: ~Sendable {
    /// Where a recognizer stands with the gesture it looks for.
    public enum State: Sendable, Hashable {
        /// Nothing recognized yet. Every gesture starts here.
        case possible
        /// A continuous gesture, such as a pan, was recognized.
        case began
        /// A continuous gesture moved on.
        case changed
        /// A continuous gesture finished, or a discrete one, such as a tap,
        /// was recognized.
        case ended
        /// A gesture that had begun was interrupted.
        case cancelled
        /// The input is not this gesture.
        case failed
    }

    /// The view this recognizer is attached to.
    public internal(set) final weak var view: View?

    /// Called each time the gesture begins, changes, ends or is cancelled.
    public final var action: (@MainActor (GestureRecognizer) -> Void)?

    /// Refines what this recognizer accepts and which others it works with.
    public final weak var delegate: (any GestureRecognizerDelegate)?

    /// Whether recognizing takes the input away from the view that handles
    /// it: the view receives a cancellation and nothing after it.
    public final var cancelsInputInView = true

    /// Whether the recognizer sees input. Turning it off cancels a gesture
    /// in progress.
    public final var isEnabled = true {
        didSet {
            if !isEnabled, oldValue { arena?.remove(self) }
        }
    }

    /// Where the gesture is, in ``view``'s coordinates: the middle of its
    /// touches, or the pointer.
    public final var location: Point = .zero

    private var storedState = State.possible
    /// What the recognizer recognized while it waits for others to fail.
    final var pendingState: State?
    final weak var arena: GestureArena?
    /// The view the input landed on, inside ``view`` or ``view`` itself.
    final weak var hitView: View?
    final var sceneLocation: Point = .zero
    private var requirements: [WeakGestureRecognizer] = []

    struct Deadline {
        /// `nil` until the first frame, for input that carries no time.
        var start: UInt64?
        let duration: UInt64
    }
    private(set) final var deadline: Deadline?

    /// Creates a recognizer that calls `action` as its gesture develops.
    public init(action: (@MainActor (GestureRecognizer) -> Void)? = nil) {
        self.action = action
    }

    isolated deinit {}

    /// Where the gesture stands. A subclass sets it.
    ///
    /// Set ``State/began`` for a continuous gesture or ``State/ended`` for a
    /// discrete one to recognize. The state stays ``State/possible`` when the
    /// recognizer has to wait for another to fail, and becomes
    /// ``State/failed`` when another gesture has the input. Then set
    /// ``State/changed`` and ``State/ended``, or ``State/failed`` when the
    /// input is not the gesture. A finished state holds until ``reset()``.
    public final var state: State {
        get { storedState }
        set {
            switch (storedState, newValue) {
            case (.possible, .possible):
                break
            case (.possible, .began), (.possible, .changed), (.possible, .ended):
                let recognized: State = newValue == .ended ? .ended : .began
                if let arena { arena.recognize(self, as: recognized) } else { commit(recognized) }
            case (.possible, .failed), (.possible, .cancelled):
                storedState = .failed
                pendingState = nil
                clearDeadline()
                arena?.didFail(self)
            case (.began, .changed), (.changed, .changed), (.began, .ended), (.changed, .ended):
                commit(newValue)
            case (.began, .cancelled), (.changed, .cancelled), (.began, .failed),
                (.changed, .failed):
                commit(.cancelled)
            default:
                break
            }
        }
    }

    /// Whether a continuous gesture is in progress.
    final var isActive: Bool { storedState == .began || storedState == .changed }
    /// Whether the recognizer still has something to decide or follow.
    final var isOpen: Bool { storedState == .possible || isActive }
    /// Whether the gesture was recognized.
    final var hasRecognized: Bool { isActive || storedState == .ended }

    final func commit(_ state: State) {
        storedState = state
        pendingState = nil
        if state != .changed { clearDeadline() }
        action?(self)
    }

    /// The gesture's location in `other`'s coordinates, or in the window's
    /// for `nil`.
    public final func location(in other: View?) -> Point {
        view?.convert(location, to: other) ?? location
    }

    /// Makes this recognizer wait: it recognizes only once `other` has failed
    /// on the same input. A single tap requires a double tap to fail so that
    /// two quick taps are not also taken for one.
    public final func require(toFail other: GestureRecognizer) {
        requirements.removeAll { $0.recognizer == nil }
        requirements.append(WeakGestureRecognizer(other))
    }

    final func requiresFailure(of other: GestureRecognizer) -> Bool {
        requirements.contains { $0.recognizer === other }
            || delegate?.gestureRecognizer(self, shouldRequireFailureOf: other) == true
    }

    // MARK: Subclassing

    /// Whether to follow the input that begins with `event`. Asked once for
    /// each press, touch and trackpad gesture. The default accepts presses of
    /// any button and touches.
    open func shouldReceive(_ event: Event) -> Bool {
        event.type == .pointerDown || event.type == .touchDown
    }

    /// Follow one event of the input this recognizer accepted, in ``view``'s
    /// coordinates. Each touch has its own ``Event/deviceID`` and
    /// ``Event/sequenceID``. The default does nothing.
    open func handleEvent(_ event: Event) {}

    /// Forget the last gesture. Called once it is over and all its input has
    /// ended, before the next. An override calls `super`.
    open func reset() {}

    /// Whether recognizing makes `other` fail. Asked of a recognizer that
    /// recognizes while `other` follows the same input. The default is `true`.
    open func canPrevent(_ other: GestureRecognizer) -> Bool { true }

    /// Whether `other` recognizing makes this recognizer fail. The default is
    /// `true`.
    open func canBePrevented(by other: GestureRecognizer) -> Bool { true }

    // MARK: Time

    /// Call ``deadlinePassed()`` once `seconds` have gone by since `time`.
    final func setDeadline(after seconds: Double, from time: UInt64) {
        deadline = Deadline(
            start: time == 0 ? nil : time, duration: UInt64(seconds * 1_000_000_000))
        view?.uiContext.waitForDeadline(of: self)
    }

    final func clearDeadline() { deadline = nil }

    final func checkDeadline(at now: UInt64) {
        guard let deadline else { return }
        guard let start = deadline.start else {
            self.deadline?.start = now
            return
        }
        guard now >= start, now - start >= deadline.duration else { return }
        clearDeadline()
        deadlinePassed()
    }

    func deadlinePassed() {}

    final func finishGesture() {
        clearDeadline()
        reset()
        storedState = .possible
        pendingState = nil
        hitView = nil
    }
}

private struct WeakGestureRecognizer {
    weak var recognizer: GestureRecognizer?
    init(_ recognizer: GestureRecognizer) { self.recognizer = recognizer }
}

/// Decides how a ``GestureRecognizer`` works with its view and with other
/// recognizers. Corresponds to `UIGestureRecognizerDelegate`. Every method has
/// a default.
@MainActor
public protocol GestureRecognizerDelegate: AnyObject {
    /// Whether `recognizer` may recognize now. Returning `false` makes it
    /// fail. The default is `true`.
    func gestureRecognizerShouldBegin(_ recognizer: GestureRecognizer) -> Bool

    /// Whether `recognizer` follows the input that begins with `event`, in
    /// its view's coordinates. The default is `true`.
    func gestureRecognizer(_ recognizer: GestureRecognizer, shouldReceive event: Event) -> Bool

    /// Whether `recognizer` and `other` may both recognize. Either one's
    /// delegate can allow it. The default is `false`.
    func gestureRecognizer(
        _ recognizer: GestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: GestureRecognizer
    ) -> Bool

    /// Whether `recognizer` waits for `other` to fail, as
    /// ``GestureRecognizer/require(toFail:)`` does. The default is `false`.
    func gestureRecognizer(
        _ recognizer: GestureRecognizer, shouldRequireFailureOf other: GestureRecognizer
    ) -> Bool
}

extension GestureRecognizerDelegate {
    public func gestureRecognizerShouldBegin(_ recognizer: GestureRecognizer) -> Bool { true }

    public func gestureRecognizer(
        _ recognizer: GestureRecognizer, shouldReceive event: Event
    ) -> Bool { true }

    public func gestureRecognizer(
        _ recognizer: GestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: GestureRecognizer
    ) -> Bool { false }

    public func gestureRecognizer(
        _ recognizer: GestureRecognizer, shouldRequireFailureOf other: GestureRecognizer
    ) -> Bool { false }
}

extension View {
    /// The recognizers attached to this view, including those the view
    /// attached itself, such as a scroll view's pan.
    public final var gestureRecognizers: [GestureRecognizer] { storedGestureRecognizers }

    /// Attach `recognizer`, taking it from the view it was attached to.
    public final func addGestureRecognizer(_ recognizer: GestureRecognizer) {
        guard recognizer.view !== self else { return }
        recognizer.view?.removeGestureRecognizer(recognizer)
        recognizer.view = self
        storedGestureRecognizers.append(recognizer)
    }

    /// Detach `recognizer`, cancelling a gesture in progress.
    public final func removeGestureRecognizer(_ recognizer: GestureRecognizer) {
        guard recognizer.view === self else { return }
        recognizer.arena?.remove(recognizer)
        storedGestureRecognizers.removeAll { $0 === recognizer }
        recognizer.view = nil
    }
}
