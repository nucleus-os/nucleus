import BitmeadowGeometry

/// One press, touch, or trackpad gesture from its beginning to its end.
struct InputSequenceKey: Hashable {
    enum Kind: Hashable { case pointer, touch, scroll, magnify, rotate }
    var kind: Kind
    var deviceID: InputDeviceID
    var sequenceID: InputSequenceID
}

extension Event {
    /// The sequence this event belongs to. Hovering, wheels and platform
    /// momentum belong to none.
    var sequenceKey: InputSequenceKey? {
        let kind: InputSequenceKey.Kind
        switch type {
        case .pointerDown, .pointerDragged, .pointerUp, .pointerCancelled: kind = .pointer
        case .touchDown, .touchMoved, .touchUp, .touchCancelled: kind = .touch
        case .scrollWheel:
            guard scrollPhase != .none, scrollPhase != .mayBegin, scrollMomentumPhase == .none
            else { return nil }
            kind = .scroll
        case .magnify where scrollPhase != .mayBegin: kind = .magnify
        case .rotate where scrollPhase != .mayBegin: kind = .rotate
        default: return nil
        }
        return InputSequenceKey(kind: kind, deviceID: deviceID, sequenceID: sequenceID)
    }

    var beginsPress: Bool { type == .pointerDown || type == .touchDown }

    var endsPress: Bool {
        switch type {
        case .pointerUp, .pointerCancelled, .touchUp, .touchCancelled: true
        default: false
        }
    }

    private var isTrackpadGesture: Bool {
        type == .scrollWheel || type == .magnify || type == .rotate
    }

    /// A magnify or rotate event without a phase is a gesture by itself.
    var beginsSequence: Bool {
        beginsPress || isTrackpadGesture && (scrollPhase == .began || scrollPhase == .none)
    }

    var endsSequence: Bool {
        endsPress
            || isTrackpadGesture
                && (scrollPhase == .ended || scrollPhase == .cancelled || scrollPhase == .none)
    }
}

/// Delivers a scene's input to gesture recognizers and decides which of them
/// recognizes.
///
/// Every sequence has a route: the recognizers on the views from the one it
/// landed on outward, in that order. A recognizer takes part from the first
/// sequence it accepts until it is finished and its sequences have ended, so
/// taps that follow one another and touches that overlap are one gesture.
@MainActor
final class GestureArena {
    private final class Route {
        var recognizers: [GestureRecognizer]
        /// Whether a gesture took the sequence from the view handling it.
        var isClaimed = false
        init(_ recognizers: [GestureRecognizer]) { self.recognizers = recognizers }
    }

    private unowned let scene: WindowScene
    private var routes: [InputSequenceKey: Route] = [:]
    private var participants: [GestureRecognizer] = []
    private var hovering: [HoverGestureRecognizer] = []

    init(scene: WindowScene) { self.scene = scene }

    // MARK: Input

    /// Deliver `event`. Returns whether a gesture has its sequence, which
    /// then reaches no view.
    func receive(_ event: Event, hitTest: () -> WindowHitTestResult?) -> Bool {
        guard let key = event.sequenceKey else { return false }
        // Time comes first: a tap this late is a new one.
        checkDeadlines(at: event.timestampNanoseconds)
        if event.beginsSequence {
            interrupt(key)
            guard let hit = hitTest() else { return false }
            let recognizers = recognizers(for: event, landingOn: hit)
            guard !recognizers.isEmpty else { return false }
            routes[key] = Route(recognizers)
        }
        guard let route = routes[key] else { return false }
        for recognizer in route.recognizers where recognizer.isOpen {
            guard let view = recognizer.view, let window = view.window,
                window.windowScene === scene
            else {
                remove(recognizer)
                continue
            }
            let hit = WindowHitTestResult(window: window, view: view)
            recognizer.sceneLocation = event.location
            let local = event.relocated { scene.convert($0, toViewIn: hit) }
            recognizer.location = local.location
            recognizer.handleEvent(local)
        }
        if event.endsSequence { routes[key] = nil }
        settle()
        return route.isClaimed
    }

    private func recognizers(
        for event: Event, landingOn hit: WindowHitTestResult
    ) -> [GestureRecognizer] {
        var result: [GestureRecognizer] = []
        var node: View? = hit.view
        while let view = node {
            node = view.parentView
            let attached = view.gestureRecognizers
            guard !attached.isEmpty else { continue }
            let local = event.relocated {
                scene.convert($0, toViewIn: WindowHitTestResult(window: hit.window, view: view))
            }
            for recognizer in attached
            where recognizer.isEnabled && recognizer.isOpen
                && recognizer.shouldReceive(local)
                && recognizer.delegate?.gestureRecognizer(recognizer, shouldReceive: local)
                    != false
            {
                if !participants.contains(where: { $0 === recognizer }) {
                    participants.append(recognizer)
                    recognizer.arena = self
                    recognizer.hitView = hit.view
                }
                result.append(recognizer)
            }
        }
        return result
    }

    /// Let recognizers hear what the pointer hovers over. `nil` is nothing.
    func hover(over hit: WindowHitTestResult?, event: Event) {
        var entered: [HoverGestureRecognizer] = []
        var node = hit?.view
        while let view = node {
            for case let recognizer as HoverGestureRecognizer in view.gestureRecognizers
            where recognizer.isEnabled {
                entered.append(recognizer)
            }
            node = view.parentView
        }
        let left = hovering.filter { old in !entered.contains { $0 === old } }
        hovering = entered
        for recognizer in left {
            recognizer.state = .ended
            recognizer.finishGesture()
            recognizer.arena = nil
        }
        guard let window = hit?.window else { return }
        for recognizer in entered {
            guard let view = recognizer.view else { continue }
            recognizer.arena = self
            recognizer.location = scene.convert(
                event.location, toViewIn: WindowHitTestResult(window: window, view: view))
            recognizer.state = recognizer.isActive ? .changed : .began
        }
    }

    // MARK: Resolution

    /// `recognizer` matched its gesture and wants to become `state`.
    func recognize(_ recognizer: GestureRecognizer, as state: GestureRecognizer.State) {
        if recognizer is HoverGestureRecognizer {
            recognizer.commit(state)
            return
        }
        guard mayBegin(recognizer) else {
            recognizer.state = .failed
            return
        }
        for other in participants where other !== recognizer {
            if other.hasRecognized, excludes(other, recognizer) {
                recognizer.state = .failed
                return
            }
        }
        if participants.contains(where: {
            $0 !== recognizer && $0.state == .possible && recognizer.requiresFailure(of: $0)
        }) {
            recognizer.pendingState = state
            return
        }
        // The others hear first, so the action finds everything decided.
        for other in participants where other !== recognizer && other.state == .possible {
            if excludes(recognizer, other) || other.requiresFailure(of: recognizer) {
                other.state = .failed
            }
        }
        if recognizer.cancelsInputInView {
            for (key, route) in routes
            where !route.isClaimed && route.recognizers.contains(where: { $0 === recognizer }) {
                route.isClaimed = true
                scene.gestureDidTake(key)
            }
        }
        recognizer.commit(state)
    }

    /// Those that waited for `recognizer` may go on.
    func didFail(_ recognizer: GestureRecognizer) {
        for other in participants where other.requiresFailure(of: recognizer) {
            if other.state == .possible, let pending = other.pendingState {
                recognize(other, as: pending)
            }
        }
    }

    private func excludes(_ winner: GestureRecognizer, _ other: GestureRecognizer) -> Bool {
        // Fingers on two views apart make two gestures.
        guard let view = winner.view, let otherView = other.view,
            view === otherView || view.isDescendant(of: otherView)
                || otherView.isDescendant(of: view),
            winner.canPrevent(other), other.canBePrevented(by: winner)
        else { return false }
        func allows(_ one: GestureRecognizer, _ two: GestureRecognizer) -> Bool {
            one.delegate?.gestureRecognizer(one, shouldRecognizeSimultaneouslyWith: two) == true
        }
        return !allows(winner, other) && !allows(other, winner)
    }

    private func mayBegin(_ recognizer: GestureRecognizer) -> Bool {
        if recognizer.delegate?.gestureRecognizerShouldBegin(recognizer) == false { return false }
        var node = recognizer.hitView
        while let view = node {
            guard view.gestureRecognizerShouldBegin(recognizer) else { return false }
            if view === recognizer.view { break }
            node = view.parentView
        }
        return true
    }

    /// Finish the recognizers that have nothing left to follow.
    private func settle() {
        var index = 0
        while index < participants.count {
            let recognizer = participants[index]
            let isRouted = routes.values.contains { route in
                route.recognizers.contains { $0 === recognizer }
            }
            let isWaiting =
                recognizer.state == .possible
                && (recognizer.deadline != nil || recognizer.pendingState != nil)
            if isRouted || isWaiting {
                index += 1
                continue
            }
            remove(recognizer)
            // Failing may have decided another that came before.
            index = 0
        }
    }

    // MARK: Time

    func checkDeadlines(at now: UInt64) {
        guard now != 0, !participants.isEmpty else { return }
        for recognizer in participants { recognizer.checkDeadline(at: now) }
        settle()
    }

    /// Whether `recognizer` alone still follows `key`, so that nothing else
    /// misses the rest of it.
    func isAlone(_ recognizer: GestureRecognizer, with key: InputSequenceKey) -> Bool {
        guard let route = routes[key], route.isClaimed else { return false }
        return !route.recognizers.contains { $0 !== recognizer && $0.isOpen }
    }

    // MARK: Interruption

    /// Take `recognizer` out, ending what it was doing.
    func remove(_ recognizer: GestureRecognizer) {
        hovering.removeAll { $0 === recognizer }
        for route in routes.values { route.recognizers.removeAll { $0 === recognizer } }
        if recognizer.isOpen { recognizer.state = .cancelled }
        participants.removeAll { $0 === recognizer }
        recognizer.finishGesture()
        recognizer.arena = nil
    }

    /// End a sequence whose rest will not arrive.
    func interrupt(_ key: InputSequenceKey) {
        guard let route = routes[key] else { return }
        for recognizer in route.recognizers where recognizer.isOpen {
            recognizer.state = .cancelled
        }
        routes[key] = nil
        settle()
    }

    func interrupt(where shouldInterrupt: (InputSequenceKey) -> Bool) {
        for key in routes.keys where shouldInterrupt(key) { interrupt(key) }
    }

    /// Cancel the gestures on `subtree`, which leaves the scene or stops
    /// taking input.
    func cancel(in subtree: View) {
        for recognizer in participants + (hovering as [GestureRecognizer]) {
            guard let view = recognizer.view else {
                remove(recognizer)
                continue
            }
            if view === subtree || view.isDescendant(of: subtree) { remove(recognizer) }
        }
    }

    func cancelAll() {
        for recognizer in participants + (hovering as [GestureRecognizer]) { remove(recognizer) }
        routes.removeAll()
    }

    func cancel(in window: Window) {
        for recognizer in participants + (hovering as [GestureRecognizer])
        where recognizer.view?.window === window {
            remove(recognizer)
        }
    }
}

extension UIContext {
    /// Run frames until `recognizer`'s deadline passes or is cleared.
    func waitForDeadline(of recognizer: GestureRecognizer) {
        if !timedGestures.contains(where: { $0 === recognizer }) {
            timedGestures.append(recognizer)
        }
        requestFrame()
    }

    func checkGestureDeadlines(at now: UInt64) {
        guard !timedGestures.isEmpty else { return }
        var arenas: [GestureArena] = []
        for recognizer in timedGestures {
            if let arena = recognizer.arena {
                if !arenas.contains(where: { $0 === arena }) { arenas.append(arena) }
            } else {
                recognizer.checkDeadline(at: now)
            }
        }
        for arena in arenas { arena.checkDeadlines(at: now) }
        timedGestures.removeAll { $0.deadline == nil }
    }
}
