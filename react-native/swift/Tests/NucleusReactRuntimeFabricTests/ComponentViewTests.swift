import NucleusReactRuntimeCxx
internal import NucleusUI
import NucleusUITestSupport
import Synchronization
import Testing

private final class QueuedDrain: Sendable {
    private let pending = Mutex<[MountDrainOperation]>([])

    func schedule(_ operation: @escaping MountDrainOperation) {
        pending.withLock { $0.append(operation) }
    }

    @MainActor
    func run() {
        let operations = pending.withLock {
            let operations = $0
            $0 = []
            return operations
        }
        for operation in operations {
            operation()
        }
    }
}

@MainActor
private final class RecordingInputSink: ReactSurfaceInputSink {
    enum Dispatch: Equatable {
        case touch(ReactTouchPhase, ReactTouchInput)
        case pointer(ReactPointerPhase, ReactPointerInput)
    }

    var dispatches: [Dispatch] = []
    var responder = ReactResponderState()

    func dispatchTouch(_ phase: ReactTouchPhase, _ input: ReactTouchInput) {
        dispatches.append(.touch(phase, input))
    }

    func dispatchPointer(_ phase: ReactPointerPhase, _ input: ReactPointerInput) {
        dispatches.append(.pointer(phase, input))
    }

    func responderState(surfaceID: Int) -> ReactResponderState {
        responder
    }

    var touches: [(ReactTouchPhase, ReactTouchInput)] {
        dispatches.compactMap {
            if case .touch(let phase, let input) = $0 { (phase, input) } else { nil }
        }
    }

    var pointers: [(ReactPointerPhase, ReactPointerInput)] {
        dispatches.compactMap {
            if case .pointer(let phase, let input) = $0 { (phase, input) } else { nil }
        }
    }
}

/// A mounted surface driven through `MountConsumer` exactly as Fabric
/// transactions drive it.
@MainActor
private struct MountedSurface {
    let surfaceID = 900
    let drain: QueuedDrain
    let consumer: MountConsumer
    let context: MountSurfaceContext

    init(sink: (any ReactSurfaceInputSink)? = nil) {
        let drain = QueuedDrain()
        self.drain = drain
        consumer = MountConsumer(scheduleDrain: { drain.schedule($0) })
        context = MountSurfaceContext(
            surfaceID: surfaceID,
            registry: ViewComponentViewRegistry(),
            environment: ReactSurfaceEnvironment(),
            inputSink: sink)
        consumer.registerContext(context)
        context.rootView.frame = Rect(x: 0, y: 0, width: 100, height: 100)
    }

    func create(
        _ tag: Int, frame: Rect, style: MountViewStyle = MountViewStyle(), in parent: Int? = nil
    ) {
        consumer.enqueue(
            .create(
                surfaceID: surfaceID,
                tag: tag,
                componentName: "View",
                component: .view(MountViewSnapshot(nativeID: "", frame: frame, style: style))))
        consumer.enqueue(
            .insert(
                surfaceID: surfaceID,
                parentTag: parent ?? surfaceID,
                childTag: tag,
                index: Int.max))
    }

    func update(_ tag: Int, frame: Rect, style: MountViewStyle) {
        consumer.enqueue(
            .update(
                surfaceID: surfaceID,
                tag: tag,
                component: .view(MountViewSnapshot(nativeID: "", frame: frame, style: style))))
    }

    func commit() {
        consumer.didFinishTransaction(surfaceID: Int32(surfaceID))
        drain.run()
    }

    func view(_ tag: Int) -> View? {
        context.registry.component(for: tag)?.view
    }
}

@MainActor
@Suite(.uiContext) struct ComponentViewTests {
    private static let styled = MountViewStyle(
        opacity: 0.5,
        transform: Transform(
            m00: 2, m01: 0, m02: 0, m03: 0,
            m10: 0, m11: 2, m12: 0, m13: 0,
            m20: 0, m21: 0, m22: 1, m23: 0,
            m30: 4, m31: 6, m32: 0, m33: 1),
        backgroundColor: Color(0.2, 0.4, 0.6, 1),
        cornerRadius: CornerRadius(topLeft: 1, topRight: 2, bottomRight: 3, bottomLeft: 4),
        border: Border(
            top: BorderEdge(width: 1, color: Color(1, 0, 0, 1)),
            right: BorderEdge(width: 2, color: Color(0, 1, 0, 1)),
            bottom: BorderEdge(width: 3, color: Color(0, 0, 1, 1)),
            left: BorderEdge(width: 4, color: Color(0, 0, 0, 1))),
        clipsToBounds: true,
        shadow: Shadow(offsetX: 1, offsetY: 2, blurRadius: 6, cornerRadius: 4, opacity: 0.25),
        pointerEvents: .boxNone,
        hitSlop: EdgeInsets(top: 1, left: 2, bottom: 3, right: 4),
        cursor: .pointingHand)

    @Test func everyViewPropReachesItsNucleusView() throws {
        let surface = MountedSurface()
        let frame = Rect(x: 5, y: 6, width: 40, height: 30)
        surface.create(10, frame: frame, style: Self.styled)
        surface.commit()

        let view = try #require(surface.view(10) as? ReactHostView)
        #expect(view.frame == frame)
        #expect(view.alphaValue == 0.5)
        #expect(view.transform == Self.styled.transform)
        #expect(view.backgroundColor == Color(0.2, 0.4, 0.6, 1))
        #expect(view.cornerRadius == Self.styled.cornerRadius)
        #expect(view.border == Self.styled.border)
        #expect(view.clipsToBounds)
        #expect(view.shadow == Self.styled.shadow)
        #expect(view.pointerEvents == .boxNone)
        #expect(view.hitSlop == EdgeInsets(top: 1, left: 2, bottom: 3, right: 4))
        #expect(view.cursor == .pointingHand)
        #expect(!view.isHidden)
    }

    @Test func anUpdateChangesOnlyTheChangedProp() throws {
        let surface = MountedSurface()
        let frame = Rect(x: 0, y: 0, width: 40, height: 30)
        surface.create(10, frame: frame, style: Self.styled)
        surface.commit()

        var updated = Self.styled
        updated.opacity = 0.75
        surface.update(10, frame: frame, style: updated)
        surface.commit()

        let view = try #require(surface.view(10) as? ReactHostView)
        #expect(view.alphaValue == 0.75)
        #expect(view.transform == Self.styled.transform)
        #expect(view.backgroundColor == Self.styled.backgroundColor)
        #expect(view.cornerRadius == Self.styled.cornerRadius)
        #expect(view.border == Self.styled.border)
        #expect(view.shadow == Self.styled.shadow)
        #expect(view.cursor == .pointingHand)
    }

    @Test func aHiddenBackfaceHidesTheViewOnlyWhileTurnedAway() throws {
        let surface = MountedSurface()
        let frame = Rect(x: 0, y: 0, width: 10, height: 10)
        var style = MountViewStyle(backfaceHidden: true)
        surface.create(10, frame: frame, style: style)
        surface.commit()
        let view = try #require(surface.view(10))
        #expect(!view.isHidden)

        // rotateY(180deg): the plane's normal points away from the viewer.
        style.transform = Transform(
            m00: -1, m01: 0, m02: 0, m03: 0,
            m10: 0, m11: 1, m12: 0, m13: 0,
            m20: 0, m21: 0, m22: -1, m23: 0,
            m30: 0, m31: 0, m32: 0, m33: 1)
        surface.update(10, frame: frame, style: style)
        surface.commit()
        #expect(view.isHidden)
    }

    @Test func aPressBecomesATouchAndAPointerSequenceOnTheViewUnderIt() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        surface.create(10, frame: Rect(x: 10, y: 10, width: 20, height: 20))
        surface.commit()

        let down = Event(
            type: .pointerDown,
            location: Point(x: 15, y: 17),
            timestampNanoseconds: 2_000_000_000,
            button: .left,
            activeButtons: [.left],
            pointerTool: .mouse)
        #expect(surface.context.rootView.dispatchEvent(down) == .capture)
        let target = try #require(surface.view(10))
        target.deliverEvent(
            Event(
                type: .pointerUp,
                location: Point(x: 6, y: 8),
                timestampNanoseconds: 2_500_000_000,
                button: .left,
                pointerTool: .mouse))

        #expect(
            sink.touches.map { $0.0 } == [.start, .end])
        let start = try #require(sink.touches.first?.1)
        #expect(start.target == 10)
        #expect(start.identifier == 0)
        #expect(start.offset == Point(x: 5, y: 7))
        #expect(start.page == Point(x: 15, y: 17))
        #expect(start.timestamp == 2)
        let end = try #require(sink.touches.last?.1)
        #expect(end.target == 10)
        #expect(end.page == Point(x: 16, y: 18))

        #expect(sink.pointers.map { $0.0 } == [.down, .up])
        let pointerDown = try #require(sink.pointers.first?.1)
        #expect(pointerDown.kind == .mouse)
        #expect(pointerDown.button == 0)
        #expect(pointerDown.buttons == 1)
        #expect(pointerDown.client == Point(x: 15, y: 17))
    }

    @Test func pointerEventsNonePassesInputToTheViewBeneath() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        let frame = Rect(x: 0, y: 0, width: 50, height: 50)
        surface.create(10, frame: frame)
        surface.create(11, frame: frame, style: MountViewStyle(pointerEvents: .none))
        surface.commit()

        surface.context.rootView.dispatchEvent(
            Event(type: .pointerDown, location: Point(x: 20, y: 20), pointerTool: .mouse))
        #expect(sink.touches.first?.1.target == 10)
    }

    @Test func boxNoneAndBoxOnlyChooseBetweenAViewAndItsChildren() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        surface.create(
            10, frame: Rect(x: 0, y: 0, width: 50, height: 50),
            style: MountViewStyle(pointerEvents: .boxNone))
        surface.create(11, frame: Rect(x: 0, y: 0, width: 10, height: 10), in: 10)
        surface.create(
            20, frame: Rect(x: 50, y: 50, width: 50, height: 50),
            style: MountViewStyle(pointerEvents: .boxOnly))
        surface.create(21, frame: Rect(x: 0, y: 0, width: 10, height: 10), in: 20)
        surface.commit()

        let root = surface.context.rootView
        // The box-none view's child is a target; the view itself is not, so
        // input beside the child reaches the root.
        root.dispatchEvent(Event(type: .pointerDown, location: Point(x: 5, y: 5)))
        root.dispatchEvent(Event(type: .pointerDown, location: Point(x: 30, y: 30)))
        // The box-only view takes input over its child.
        root.dispatchEvent(Event(type: .pointerDown, location: Point(x: 55, y: 55)))
        #expect(sink.touches.map { $0.1.target } == [11, surface.surfaceID, 20])
    }

    @Test func hitSlopGrowsTheAreaThatTargetsAView() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        surface.create(
            10, frame: Rect(x: 40, y: 40, width: 10, height: 10),
            style: MountViewStyle(hitSlop: EdgeInsets(top: 5, left: 5, bottom: 5, right: 5)))
        surface.commit()

        surface.context.rootView.dispatchEvent(
            Event(type: .pointerDown, location: Point(x: 36, y: 53)))
        #expect(sink.touches.first?.1.target == 10)
        #expect(sink.touches.first?.1.offset == Point(x: -4, y: 13))
    }

    @Test func concurrentTouchesTakeTheSmallestFreeIdentifier() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        surface.create(10, frame: Rect(x: 0, y: 0, width: 100, height: 100))
        surface.commit()
        let root = surface.context.rootView
        let view = try #require(surface.view(10))

        func touch(_ type: EventType, sequence: UInt64) -> Event {
            Event(
                type: type,
                location: Point(x: 10, y: 10),
                sequenceID: InputSequenceID(rawValue: sequence))
        }
        root.dispatchEvent(touch(.touchDown, sequence: 1))
        root.dispatchEvent(touch(.touchDown, sequence: 2))
        view.deliverEvent(touch(.touchUp, sequence: 1))
        root.dispatchEvent(touch(.touchDown, sequence: 3))

        #expect(sink.touches.map { $0.1.identifier } == [0, 1, 0, 0])
        #expect(sink.pointers.map { $0.1.kind }.allSatisfy { $0 == .touch })
        #expect(sink.pointers.map { $0.1.pointerID } == [2, 3, 2, 2])
    }

    @Test func aNativeGestureCancelsJavaScriptTouchesUnlessTheResponderBlocksIt() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        surface.create(10, frame: Rect(x: 0, y: 0, width: 100, height: 100))
        surface.commit()
        let handler = surface.context.touchHandler

        surface.context.rootView.dispatchEvent(
            Event(type: .touchDown, location: Point(x: 10, y: 10)))
        sink.responder = ReactResponderState(isJSResponder: true, blockNativeResponder: true)
        #expect(!handler.nativeGestureWillBegin())
        #expect(sink.touches.map { $0.0 } == [.start])

        sink.responder = ReactResponderState(isJSResponder: true, blockNativeResponder: false)
        #expect(handler.nativeGestureWillBegin())
        #expect(sink.touches.map { $0.0 } == [.start, .cancel])
        #expect(sink.touches.last?.1.target == 10)
    }

    @Test func hoverMovesTargetTheViewUnderThePointer() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        surface.create(10, frame: Rect(x: 0, y: 0, width: 50, height: 50))
        surface.commit()

        let root = surface.context.rootView
        root.dispatchEvent(
            Event(type: .pointerMoved, location: Point(x: 10, y: 10), pointerTool: .mouse))
        root.dispatchEvent(
            Event(type: .pointerMoved, location: Point(x: 70, y: 70), pointerTool: .mouse))
        #expect(sink.touches.isEmpty)
        #expect(sink.pointers.map { $0.0 } == [.move, .move])
        #expect(sink.pointers.map { $0.1.target } == [10, surface.surfaceID])
        #expect(sink.pointers.allSatisfy { $0.1.buttons == 0 && $0.1.button == -1 })
    }
}
