package import NucleusUI

// Native input on a mounted React Native surface. React Native's iOS surface
// touch handler is the model: every mounted component view is a
// `ReactHostView`, which hit-tests with `pointerEvents` and `hitSlop` and
// hands the input the scene delivers to it to its surface's one
// `ReactSurfaceTouchHandler`. The handler tracks the surface's touches and
// sends React Native touch events and W3C pointer events, addressed to the
// component view's tag, to the runtime.

package enum ReactTouchPhase: Sendable, Equatable {
    case start, move, end, cancel
}

package enum ReactPointerPhase: Sendable, Equatable {
    case down, move, up, cancel
    /// The pointer left the surface.
    case leave
}

package enum ReactPointerKind: Sendable, Equatable {
    case mouse, pen, touch
}

package struct ReactTouchInput: Sendable, Equatable {
    package var surfaceID: Int
    package var target: Int
    package var identifier: Int
    /// Surface coordinates.
    package var page: Point
    /// Coordinates in the target view.
    package var offset: Point
    package var force: Double
    /// Monotonic seconds.
    package var timestamp: Double
}

package struct ReactPointerInput: Sendable, Equatable {
    package var surfaceID: Int
    package var target: Int
    package var pointerID: Int
    package var kind: ReactPointerKind
    /// Surface coordinates.
    package var client: Point
    /// Coordinates in the target view.
    package var offset: Point
    package var pressure: Double
    /// The W3C `button` that changed: 0 primary, 1 auxiliary, 2 secondary,
    /// -1 for none.
    package var button: Int
    /// The W3C `buttons` mask held: 1 primary, 2 secondary, 4 auxiliary.
    package var buttons: Int
    package var modifiers: EventModifierFlags
    /// Monotonic seconds.
    package var timestamp: Double
}

/// Whether JavaScript holds a surface's touch responder, and whether it
/// refuses to let a native gesture take the touch from it.
package struct ReactResponderState: Sendable, Equatable {
    package var isJSResponder: Bool
    package var blockNativeResponder: Bool

    package init(isJSResponder: Bool = false, blockNativeResponder: Bool = false) {
        self.isJSResponder = isJSResponder
        self.blockNativeResponder = blockNativeResponder
    }
}

/// A mounted scroll view's events, as React Native's `ScrollViewEventEmitter`
/// names them.
package enum ReactScrollEventType: Sendable, Equatable {
    case scroll, beginDrag, endDrag, momentumBegin, momentumEnd
}

/// React Native's scroll event payload.
package struct ReactScrollMetrics: Sendable, Equatable {
    package var contentOffset: Point
    package var contentSize: Size
    package var containerSize: Size
    package var contentInset: EdgeInsets
    /// Points per millisecond, as UIKit reports a drag's release; `endDrag`
    /// alone carries it.
    package var velocity: Point = .zero
    /// Where the content comes to rest; `endDrag` alone carries it.
    package var targetContentOffset: Point = .zero
    /// Monotonic seconds.
    package var timestamp: Double
}

/// A mounted text input's events, as React Native's `TextInputEventEmitter`
/// names them.
package enum ReactTextInputEventType: Sendable, Equatable {
    case focus, blur, change, selectionChange, submitEditing, endEditing, contentSizeChange
}

/// React Native's text input event payload.
package struct ReactTextInputMetrics: Sendable, Equatable {
    package var text: String
    /// In UTF-16 offsets.
    package var selection: Range<Int>
    package var eventCount: Int
    package var contentSize: Size
    package var containerSize: Size
}

/// An `<Image>`'s load event.
package enum ReactImageEvent: Sendable, Equatable {
    case loadStart
    /// The source loaded; its size in pixels.
    case load(Size)
    case error(String)
    case loadEnd
}

/// Where a surface's input goes: the runtime that renders it.
@MainActor
package protocol ReactSurfaceInputSink: AnyObject {
    func dispatchTouch(_ phase: ReactTouchPhase, _ input: ReactTouchInput)
    func dispatchPointer(_ phase: ReactPointerPhase, _ input: ReactPointerInput)
    func dispatchScrollEvent(_ type: ReactScrollEventType, tag: Int, metrics: ReactScrollMetrics)
    /// Records where a scroll view's content is in its Fabric state.
    func updateScrollContentOffset(tag: Int, offset: Point)
    func dispatchTextInputEvent(
        _ type: ReactTextInputEventType, tag: Int, metrics: ReactTextInputMetrics)
    func dispatchTextInputKeyPress(tag: Int, key: String, eventCount: Int)
    func dispatchImageEvent(_ event: ReactImageEvent, tag: Int, uri: String)
    /// Records a text input's text and event count in its Fabric state.
    func updateTextInputState(tag: Int, text: String, eventCount: Int)
    func responderState(surfaceID: Int) -> ReactResponderState
}

/// How a view takes part in hit testing: React Native's `pointerEvents`.
package enum ReactPointerEvents: Sendable, Equatable {
    /// The view and its subviews are targets.
    case auto
    /// Neither the view nor its subviews are targets.
    case none
    /// Only the subviews are targets.
    case boxNone
    /// Only the view is a target.
    case boxOnly
}

/// The NucleusUI view of a mounted React Native component.
///
/// Hit testing follows React Native's iOS views: `pointerEvents` decides
/// whether the view and its subviews are targets, `hitSlop` grows the area
/// that counts as the view, and a subview outside the view's bounds is still a
/// target unless the view clips. Input that reaches the view goes to its
/// surface's touch handler with the view as the target.
@MainActor
package class ReactHostView: View {
    package let reactTag: Int
    /// The component's `nativeID` prop, which React Native defines so that
    /// native code can find the view it names.
    package internal(set) var nativeID = ""
    weak var touchHandler: ReactSurfaceTouchHandler?
    package var pointerEvents: ReactPointerEvents = .auto
    package var hitSlop: EdgeInsets = .zero
    private var cursorArea: TrackingArea?

    package init(reactTag: Int) {
        self.reactTag = reactTag
        super.init()
    }

    /// The component a press at `location`, in this view's coordinates,
    /// reaches. A paragraph answers the nested `Text` under the point.
    package func reactTag(at location: Point) -> Int { reactTag }

    /// The pointer shape over this view, inherited from beneath when `nil`.
    package var cursor: Cursor? {
        get { cursorArea?.cursor }
        set {
            guard newValue != cursorArea?.cursor else { return }
            if let cursorArea {
                removeTrackingArea(cursorArea)
                self.cursorArea = nil
            }
            if let newValue {
                cursorArea = addTracking(cursor: newValue)
            }
        }
    }

    package override func hitTest(_ point: Point) -> View? {
        guard !isHidden, isHitTestingEnabled, alphaValue >= 0.01,
            pointerEvents != .none
        else { return nil }
        if let transform = transformAboutAnchor(), transform.inverted() == nil {
            return nil
        }
        let local = convertFromParent(point)
        let inside = hitArea.contains(local)
        if clipsToBounds, !inside { return nil }
        if pointerEvents != .boxOnly {
            for child in subviews.reversed() {
                if let hit = child.hitTest(local) {
                    return hit
                }
            }
        }
        return inside && pointerEvents != .boxNone ? self : nil
    }

    package override func handleEvent(_ event: Event) -> EventHandling {
        touchHandler?.handle(event, target: self) ?? .notHandled
    }

    /// Hover is the surface's alone to track; it never redraws a view.
    package override func hoverStateDidChange() {}

    private var hitArea: Rect {
        Rect(
            x: bounds.origin.x - hitSlop.left,
            y: bounds.origin.y - hitSlop.top,
            width: bounds.size.width + hitSlop.left + hitSlop.right,
            height: bounds.size.height + hitSlop.top + hitSlop.bottom)
    }
}

/// The root of a surface: the view its component tree mounts under. It tracks
/// whether the pointer is over the surface, so leaving it ends hover in
/// JavaScript.
@MainActor
package final class ReactRootView: ReactHostView {
    package override init(reactTag: Int) {
        super.init(reactTag: reactTag)
        addTracking()
    }

    package override func hoverStateDidChange() {
        if !isHovered {
            touchHandler?.pointerLeftSurface()
        }
    }
}

/// One surface's input: React Native's iOS surface touch handler. A press
/// becomes a touch, numbered with the smallest identifier no active touch
/// holds, and a pointer sequence; a mouse moving without a press becomes
/// pointer moves, from which Fabric derives enter, leave, over, and out.
@MainActor
package final class ReactSurfaceTouchHandler {
    private struct SequenceKey: Hashable {
        var deviceID: InputDeviceID
        var sequenceID: InputSequenceID
        var isTouch: Bool
    }

    private struct ActiveTouch {
        var target: ReactHostView
        /// The component the touch began on, which it targets throughout.
        var targetTag: Int
        var identifier: Int
        var pointerID: Int
        var kind: ReactPointerKind
    }

    /// W3C reserves no pointer ID, but a mouse conventionally takes 1; touches
    /// number from 2 so the two never collide.
    private static let mousePointerID = 1
    private static let firstTouchPointerID = 2

    package let surfaceID: Int
    package weak var sink: (any ReactSurfaceInputSink)?
    weak var rootView: ReactRootView?
    private var activeTouches: [SequenceKey: ActiveTouch] = [:]
    private var hoverTarget: Int?

    package init(surfaceID: Int, sink: (any ReactSurfaceInputSink)?) {
        self.surfaceID = surfaceID
        self.sink = sink
    }

    func handle(_ event: Event, target: ReactHostView) -> EventHandling {
        switch event.type {
        case .pointerDown, .touchDown:
            begin(event, target: target)
            return .capture
        case .pointerDragged, .touchMoved:
            continueSequence(event, phase: .move)
            return .handled
        case .pointerUp, .touchUp:
            continueSequence(event, phase: .end)
            return .handled
        case .pointerCancelled, .touchCancelled:
            continueSequence(event, phase: .cancel)
            return .handled
        case .pointerMoved:
            let tag = target.reactTag(at: event.location)
            hoverTarget = tag
            sink?.dispatchPointer(
                .move, pointerInput(event, target: target, tag: tag, kind: kind(of: event)))
            return .handled
        case .pointerEntered, .pointerExited:
            return .handled
        default:
            return .notHandled
        }
    }

    /// Whether a native gesture (a scroll) may take the surface's touches:
    /// not while JavaScript holds the responder and blocks native responders.
    /// A gesture that takes a touch cancels it through the scene, which sends
    /// the view that held it a cancellation and JavaScript a touch cancel.
    package func allowsNativeGesture() -> Bool {
        guard let sink else { return true }
        return !sink.responderState(surfaceID: surfaceID).blockNativeResponder
    }

    func pointerLeftSurface() {
        guard let hoverTarget else { return }
        self.hoverTarget = nil
        sink?.dispatchPointer(
            .leave,
            ReactPointerInput(
                surfaceID: surfaceID,
                target: hoverTarget,
                pointerID: Self.mousePointerID,
                kind: .mouse,
                client: .zero,
                offset: .zero,
                pressure: 0,
                button: -1,
                buttons: 0,
                modifiers: [],
                timestamp: 0))
    }

    private func begin(_ event: Event, target: ReactHostView) {
        let key = sequenceKey(event)
        let kind = kind(of: event)
        let identifier = smallestFreeIdentifier()
        let tag = target.reactTag(at: event.location)
        let touch = ActiveTouch(
            target: target,
            targetTag: tag,
            identifier: identifier,
            pointerID: kind == .touch ? Self.firstTouchPointerID + identifier : Self.mousePointerID,
            kind: kind)
        activeTouches[key] = touch
        sink?.dispatchTouch(
            .start,
            touchInput(
                identifier: identifier,
                target: target,
                tag: tag,
                location: event.location,
                force: event.pressure,
                timestamp: seconds(event)))
        var pointer = pointerInput(event, target: target, tag: tag, kind: kind)
        pointer.pointerID = touch.pointerID
        sink?.dispatchPointer(.down, pointer)
    }

    private func continueSequence(_ event: Event, phase: ReactTouchPhase) {
        let key = sequenceKey(event)
        guard let touch = activeTouches[key] else { return }
        if phase == .end || phase == .cancel {
            activeTouches[key] = nil
        }
        sink?.dispatchTouch(
            phase,
            touchInput(
                identifier: touch.identifier,
                target: touch.target,
                tag: touch.targetTag,
                location: event.location,
                force: event.pressure,
                timestamp: seconds(event)))
        var pointer = pointerInput(
            event, target: touch.target, tag: touch.targetTag, kind: touch.kind)
        pointer.pointerID = touch.pointerID
        let pointerPhase: ReactPointerPhase =
            switch phase {
            case .start: .down
            case .move: .move
            case .end: .up
            case .cancel: .cancel
            }
        sink?.dispatchPointer(pointerPhase, pointer)
    }

    private func touchInput(
        identifier: Int,
        target: ReactHostView,
        tag: Int,
        location: Point,
        force: Double,
        timestamp: Double
    ) -> ReactTouchInput {
        ReactTouchInput(
            surfaceID: surfaceID,
            target: tag,
            identifier: identifier,
            page: pagePoint(location, in: target),
            offset: location,
            force: force,
            timestamp: timestamp)
    }

    private func pointerInput(
        _ event: Event,
        target: ReactHostView,
        tag: Int,
        kind: ReactPointerKind
    ) -> ReactPointerInput {
        ReactPointerInput(
            surfaceID: surfaceID,
            target: tag,
            pointerID: Self.mousePointerID,
            kind: kind,
            client: pagePoint(event.location, in: target),
            offset: event.location,
            pressure: event.pressure,
            button: changedButton(event),
            buttons: heldButtons(event.activeButtons),
            modifiers: event.modifierFlags,
            timestamp: seconds(event))
    }

    private func pagePoint(_ location: Point, in target: ReactHostView) -> Point {
        guard let rootView else { return location }
        return rootView.convert(location, from: target)
    }

    private func sequenceKey(_ event: Event) -> SequenceKey {
        SequenceKey(
            deviceID: event.deviceID,
            sequenceID: event.sequenceID,
            isTouch: isTouchEvent(event))
    }

    private func kind(of event: Event) -> ReactPointerKind {
        if isTouchEvent(event) { return .touch }
        switch event.pointerTool {
        case .finger: return .touch
        case .stylus, .eraser: return .pen
        case .mouse, .unknown: return .mouse
        @unknown default: return .mouse
        }
    }

    private func isTouchEvent(_ event: Event) -> Bool {
        switch event.type {
        case .touchDown, .touchMoved, .touchUp, .touchCancelled: true
        default: false
        }
    }

    private func smallestFreeIdentifier() -> Int {
        let used = Set(activeTouches.values.map(\.identifier))
        var identifier = 0
        while used.contains(identifier) { identifier += 1 }
        return identifier
    }

    private func seconds(_ event: Event) -> Double {
        Double(event.timestampNanoseconds) / 1_000_000_000
    }

    /// W3C numbers the secondary button 2 and the auxiliary (middle) button 1;
    /// only presses and releases change a button.
    private func changedButton(_ event: Event) -> Int {
        switch event.type {
        case .pointerDown, .pointerUp, .touchDown, .touchUp:
            switch event.button {
            case .left: return 0
            case .middle: return 1
            case .right: return 2
            default: return Int(event.button.rawValue)
            }
        default:
            return -1
        }
    }

    private func heldButtons(_ mask: PointerButtonMask) -> Int {
        var buttons = 0
        if mask.contains(.left) { buttons |= 1 }
        if mask.contains(.right) { buttons |= 2 }
        if mask.contains(.middle) { buttons |= 4 }
        if mask.contains(.back) { buttons |= 8 }
        if mask.contains(.forward) { buttons |= 16 }
        return buttons
    }
}
