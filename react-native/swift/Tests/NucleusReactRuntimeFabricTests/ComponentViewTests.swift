import Foundation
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
        case scroll(ReactScrollEventType, tag: Int, ReactScrollMetrics)
        case scrollState(tag: Int, Point)
        case textInput(ReactTextInputEventType, tag: Int, ReactTextInputMetrics)
        case keyPress(tag: Int, key: String, eventCount: Int)
        case textInputState(tag: Int, text: String, eventCount: Int)
        case image(ReactImageEvent, tag: Int, uri: String)
    }

    var dispatches: [Dispatch] = []
    var responder = ReactResponderState()

    func dispatchTouch(_ phase: ReactTouchPhase, _ input: ReactTouchInput) {
        dispatches.append(.touch(phase, input))
    }

    func dispatchPointer(_ phase: ReactPointerPhase, _ input: ReactPointerInput) {
        dispatches.append(.pointer(phase, input))
    }

    func dispatchScrollEvent(
        _ type: ReactScrollEventType, tag: Int, metrics: ReactScrollMetrics
    ) {
        dispatches.append(.scroll(type, tag: tag, metrics))
    }

    func updateScrollContentOffset(tag: Int, offset: Point) {
        dispatches.append(.scrollState(tag: tag, offset))
    }

    func dispatchTextInputEvent(
        _ type: ReactTextInputEventType, tag: Int, metrics: ReactTextInputMetrics
    ) {
        dispatches.append(.textInput(type, tag: tag, metrics))
    }

    func dispatchTextInputKeyPress(tag: Int, key: String, eventCount: Int) {
        dispatches.append(.keyPress(tag: tag, key: key, eventCount: eventCount))
    }

    func updateTextInputState(tag: Int, text: String, eventCount: Int) {
        dispatches.append(.textInputState(tag: tag, text: text, eventCount: eventCount))
    }

    func dispatchImageEvent(_ event: ReactImageEvent, tag: Int, uri: String) {
        dispatches.append(.image(event, tag: tag, uri: uri))
    }

    func responderState(surfaceID: Int) -> ReactResponderState {
        responder
    }

    var imageEvents: [ReactImageEvent] {
        dispatches.compactMap { if case .image(let event, _, _) = $0 { event } else { nil } }
    }

    /// The scroll events other than `scroll`, in order.
    var scrollTransitions: [ReactScrollEventType] {
        dispatches.compactMap {
            if case .scroll(let type, _, _) = $0, type != .scroll { type } else { nil }
        }
    }

    var scrollEvents: [(ReactScrollEventType, ReactScrollMetrics)] {
        dispatches.compactMap {
            if case .scroll(let type, _, let metrics) = $0 { (type, metrics) } else { nil }
        }
    }

    var recordedOffsets: [Point] {
        dispatches.compactMap {
            if case .scrollState(_, let offset) = $0 { offset } else { nil }
        }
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
        _ tag: Int, frame: Rect, style: MountViewStyle = MountViewStyle(), in parent: Int? = nil,
        componentName: String = "View"
    ) {
        consumer.enqueue(
            .create(
                surfaceID: surfaceID,
                tag: tag,
                componentName: componentName,
                component: .view(MountViewSnapshot(nativeID: "", frame: frame, style: style))))
        consumer.enqueue(
            .insert(
                surfaceID: surfaceID,
                parentTag: parent ?? surfaceID,
                childTag: tag,
                index: Int.max))
    }

    func createScrollView(_ tag: Int, frame: Rect, props: ReactScrollViewProps) {
        consumer.enqueue(
            .create(
                surfaceID: surfaceID,
                tag: tag,
                componentName: "ScrollView",
                component: .scrollView(
                    MountViewSnapshot(nativeID: "", frame: frame, style: MountViewStyle()),
                    props)))
        consumer.enqueue(
            .insert(surfaceID: surfaceID, parentTag: surfaceID, childTag: tag, index: Int.max))
    }

    func createImage(_ tag: Int, frame: Rect, props: ReactImageProps) {
        consumer.enqueue(
            .create(
                surfaceID: surfaceID,
                tag: tag,
                componentName: "Image",
                component: .image(
                    MountViewSnapshot(nativeID: "", frame: frame, style: MountViewStyle()), props)))
        consumer.enqueue(
            .insert(surfaceID: surfaceID, parentTag: surfaceID, childTag: tag, index: Int.max))
    }

    func updateImage(_ tag: Int, frame: Rect, props: ReactImageProps) {
        consumer.enqueue(
            .update(
                surfaceID: surfaceID,
                tag: tag,
                component: .image(
                    MountViewSnapshot(nativeID: "", frame: frame, style: MountViewStyle()), props)))
    }

    func command(_ tag: Int, _ name: String, _ argumentsJSON: String) {
        consumer.didDispatchCommand(
            surfaceID: Int32(surfaceID), tag: Int32(tag), name: name,
            argumentsJSON: argumentsJSON)
    }

    /// Places the surface in a window scene, so input routes as it does in an
    /// app: captured sequences, and the scroll view taking them over.
    func presentInScene() -> WindowScene {
        let window = Window(title: "Surface")
        window.setContentView(context.rootView)
        window.orderFront()
        let scene = WindowScene(inMemoryWindows: [window])
        scene.displayBounds = Rect(x: 0, y: 0, width: 400, height: 400)
        context.rootView.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        context.rootView.layoutIfNeeded()
        return scene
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

    // MARK: - ScrollView

    private static func listProps(contentHeight: Double = 1_000) -> ReactScrollViewProps {
        var props = ReactScrollViewProps()
        props.contentSize = Size(width: 100, height: contentHeight)
        return props
    }

    /// A scroll view of a 100-point row list, presented in a scene: the
    /// content container (tag 11) holds rows 12 and 13.
    /// Runs the context's animations to their end, from the last frame it
    /// presented.
    private static func finishAnimations(_ view: View) {
        let start = view.uiContext.valueAnimationLastPresentationNanoseconds ?? 0
        _ = view.uiContext.advanceAnimations(predictedPresentationNanoseconds: start)
        _ = view.uiContext.advanceAnimations(
            predictedPresentationNanoseconds: start + 10_000_000_000)
    }

    private static func presentList(
        sink: RecordingInputSink, props: ReactScrollViewProps = listProps()
    ) -> (MountedSurface, WindowScene) {
        let surface = MountedSurface(sink: sink)
        surface.createScrollView(10, frame: Rect(x: 0, y: 0, width: 100, height: 100), props: props)
        surface.create(11, frame: Rect(x: 0, y: 0, width: 100, height: 1_000), in: 10)
        surface.create(12, frame: Rect(x: 0, y: 0, width: 100, height: 100), in: 11)
        surface.create(13, frame: Rect(x: 0, y: 100, width: 100, height: 100), in: 11)
        surface.commit()
        return (surface, surface.presentInScene())
    }

    private static func scrollView(_ surface: MountedSurface) throws -> ReactScrollView {
        let component = try #require(
            surface.context.registry.component(for: 10) as? ReactScrollComponentView)
        return component.scrollView
    }

    @Test func theScrollViewsChildrenMountIntoItsContentSizedByFabric() throws {
        let sink = RecordingInputSink()
        let (surface, _) = Self.presentList(sink: sink)
        let scroll = try Self.scrollView(surface)
        #expect(scroll.contentSize == Size(width: 100, height: 1_000))
        #expect(surface.view(11)?.superview === scroll.documentView)
        #expect(scroll.maximumOffset == Point(x: 0, y: 900))
        #expect(scroll.scrollableAxes == .vertical)
    }

    /// A drag that begins on a row is a press until it travels; then the
    /// scroll view takes it, JavaScript sees the touch cancelled, and the
    /// scroll reports its drag and where it came to rest.
    @Test func aDragFromARowBecomesAScrollAndCancelsTheTouch() throws {
        let sink = RecordingInputSink()
        let (surface, scene) = Self.presentList(sink: sink)
        let scroll = try Self.scrollView(surface)

        _ = scene.dispatchEvent(Event(type: .pointerDown, location: Point(x: 50, y: 50)))
        _ = scene.dispatchEvent(Event(type: .pointerDragged, location: Point(x: 50, y: 48)))
        #expect(sink.touches.map(\.0) == [.start, .move])
        #expect(sink.touches.first?.1.target == 12)

        _ = scene.dispatchEvent(
            Event(type: .pointerDragged, location: Point(x: 50, y: 20), timestampNanoseconds: 1))
        #expect(sink.touches.map(\.0) == [.start, .move, .cancel])
        #expect(scroll.contentOffset.y == 30)

        _ = scene.dispatchEvent(
            Event(
                type: .pointerUp, location: Point(x: 50, y: 20),
                timestampNanoseconds: 2_000_000_000))
        #expect(sink.touches.map(\.0) == [.start, .move, .cancel], "nothing after the cancel")
        #expect(sink.scrollTransitions == [.beginDrag, .endDrag])
        let scrolls = sink.scrollEvents.filter { $0.0 == .scroll }
        #expect(scrolls.last?.1.contentOffset == Point(x: 0, y: 30))
        #expect(scrolls.last?.1.contentSize == Size(width: 100, height: 1_000))
        #expect(scrolls.last?.1.containerSize == Size(width: 100, height: 100))
        #expect(sink.recordedOffsets == [Point(x: 0, y: 30)])
    }

    @Test func aResponderThatBlocksNativeGesturesKeepsTheDrag() throws {
        let sink = RecordingInputSink()
        let (surface, scene) = Self.presentList(sink: sink)
        let scroll = try Self.scrollView(surface)
        sink.responder = ReactResponderState(isJSResponder: true, blockNativeResponder: true)

        _ = scene.dispatchEvent(Event(type: .pointerDown, location: Point(x: 50, y: 50)))
        _ = scene.dispatchEvent(Event(type: .pointerDragged, location: Point(x: 50, y: 10)))
        _ = scene.dispatchEvent(Event(type: .pointerUp, location: Point(x: 50, y: 10)))
        #expect(sink.touches.map(\.0) == [.start, .move, .end])
        #expect(scroll.contentOffset == .zero)
        #expect(sink.scrollTransitions.isEmpty)
    }

    @Test func theWheelScrollsTheList() throws {
        let sink = RecordingInputSink()
        let (surface, scene) = Self.presentList(sink: sink)
        let scroll = try Self.scrollView(surface)
        _ = scene.dispatchEvent(
            Event(
                type: .scrollWheel, location: Point(x: 50, y: 50), scrollDeltaY: 40,
                scrollSource: .finger, scrollPhase: .changed))
        #expect(scroll.contentOffset.y == 40)
        #expect(sink.scrollEvents.last?.0 == .scroll)
        #expect(sink.touches.isEmpty)
    }

    /// A command reaches the view the transactions before it mounted, in
    /// order, even when they drain together.
    @Test func aDebuggingOverlayDrawsTheHighlightsItsCommandsAskFor() throws {
        let surface = MountedSurface()
        surface.create(
            20, frame: Rect(x: 0, y: 0, width: 100, height: 100),
            componentName: "DebuggingOverlay")
        surface.commit()
        let overlay = try #require(
            surface.context.registry.component(for: 20) as? ReactDebuggingOverlayComponentView)
        #expect(!overlay.view.isHitTestingEnabled)

        surface.command(
            20, "highlightElements",
            #"[[{"x":10,"y":20,"width":30,"height":40},{"x":1,"y":2,"width":3,"height":4}]]"#)
        surface.drain.run()
        #expect(
            overlay.elementHighlights == [
                Rect(x: 10, y: 20, width: 30, height: 40), Rect(x: 1, y: 2, width: 3, height: 4),
            ])
        surface.command(20, "clearElementsHighlights", "[]")
        surface.drain.run()
        #expect(overlay.elementHighlights.isEmpty)

        // A trace update outlines its element in its processed (ARGB) color.
        surface.command(
            20, "highlightTraceUpdates",
            #"[[{"id":1,"rectangle":{"x":5,"y":6,"width":7,"height":8},"color":4294901760}]]"#)
        surface.drain.run()
        #expect(overlay.traceUpdates.map(\.rect) == [Rect(x: 5, y: 6, width: 7, height: 8)])
        #expect(overlay.traceUpdates.first?.color == Color(1, 0, 0, 1))
    }

    @Test func commandsApplyAfterTheTransactionsBeforeThem() throws {
        let sink = RecordingInputSink()
        let surface = MountedSurface(sink: sink)
        surface.createScrollView(
            10, frame: Rect(x: 0, y: 0, width: 100, height: 100), props: Self.listProps())
        surface.consumer.didFinishTransaction(surfaceID: Int32(surface.surfaceID))
        surface.drain.run()
        let scene = surface.presentInScene()
        defer { withExtendedLifetime(scene) {} }
        surface.command(10, "scrollTo", "[0,250,false]")
        surface.drain.run()
        let scroll = try Self.scrollView(surface)
        #expect(scroll.contentOffset.y == 250)
        #expect(sink.recordedOffsets == [Point(x: 0, y: 250)])

        surface.command(10, "scrollToEnd", "[false]")
        surface.drain.run()
        #expect(scroll.contentOffset.y == 900)

        surface.command(10, "scrollTo", "[0,100,true]")
        surface.drain.run()
        #expect(scroll.interactionPhase == .animating)
        Self.finishAnimations(scroll)
        #expect(scroll.contentOffset.y == 100)
        #expect(sink.scrollTransitions.last == .momentumEnd)
        #expect(sink.recordedOffsets.last == Point(x: 0, y: 100))
    }

    @Test func theContentOffsetPropAppliesOnCreation() throws {
        let sink = RecordingInputSink()
        var props = Self.listProps()
        props.initialContentOffset = Point(x: 0, y: 120)
        let surface = MountedSurface(sink: sink)
        surface.createScrollView(10, frame: Rect(x: 0, y: 0, width: 100, height: 100), props: props)
        surface.commit()
        #expect(try Self.scrollView(surface).contentOffset.y == 120)
    }

    @Test func snapToIntervalSettlesADragOnTheNextInterval() throws {
        let sink = RecordingInputSink()
        var props = Self.listProps()
        props.snapToInterval = 100
        let (surface, scene) = Self.presentList(sink: sink, props: props)
        let scroll = try Self.scrollView(surface)

        _ = scene.dispatchEvent(
            Event(type: .pointerDown, location: Point(x: 50, y: 90), timestampNanoseconds: 0))
        _ = scene.dispatchEvent(
            Event(
                type: .pointerDragged, location: Point(x: 50, y: 60),
                timestampNanoseconds: 1_000_000_000))
        _ = scene.dispatchEvent(
            Event(
                type: .pointerUp, location: Point(x: 50, y: 60),
                timestampNanoseconds: 2_000_000_000))
        #expect(scroll.contentOffset.y == 30)
        #expect(scroll.restingTarget == Point(x: 0, y: 0), "a slow release rounds to the nearest")
        Self.finishAnimations(scroll)
        #expect(scroll.contentOffset.y == 0)
        #expect(sink.scrollTransitions == [.beginDrag, .endDrag, .momentumBegin, .momentumEnd])
    }

    @Test func pagingMovesOnePageInTheWheelsDirection() throws {
        let sink = RecordingInputSink()
        var props = Self.listProps()
        props.pagingEnabled = true
        let (surface, scene) = Self.presentList(sink: sink, props: props)
        let scroll = try Self.scrollView(surface)
        _ = scene.dispatchEvent(
            Event(
                type: .scrollWheel, location: Point(x: 50, y: 50), scrollDeltaY: 1,
                scrollSource: .wheel, scrollDetentsY: 1))
        #expect(scroll.restingTarget == Point(x: 0, y: 100))
    }

    /// An image loads through the image pipeline and reports its load with
    /// the size its header states; its props style the view, and a source
    /// this host cannot load reports an error.
    @Test func anImageReportsItsLoadAndAppliesItsProps() async throws {
        let sink = RecordingInputSink()
        // Registration needs a resource host, which the suite's context lacks.
        let context = UIContext(
            services: UIHostServices(
                textSystem: testTextSystem(),
                pasteboard: Pasteboard(adapter: InMemoryPasteboardAdapter()),
                imageSourceResolver: .directResourcesOnly,
                requiresTextBackend: false,
                diagnosticSink: { _ in }),
            resourceHostHandle: 7,
            runtimeHost: .inMemory())
        func bigEndian(_ value: Int) -> [UInt8] {
            [
                UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF),
                UInt8(value & 0xFF),
            ]
        }
        let png: [UInt8] =
            [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + bigEndian(13)
            + Array("IHDR".utf8) + bigEndian(40) + bigEndian(20) + [8, 6, 0, 0, 0, 0, 0, 0, 0]
        var props = ReactImageProps()
        props.uri = "data:image/png;base64," + Data(png).base64EncodedString()
        props.contentMode = .contain
        props.tintColor = Color(1, 0, 0, 1)
        props.blurRadius = 4
        let frame = Rect(x: 0, y: 0, width: 20, height: 20)
        let surface = context.construct {
            let surface = MountedSurface(sink: sink)
            surface.createImage(5, frame: frame, props: props)
            surface.commit()
            return surface
        }
        let image = try #require(
            surface.context.registry.component(for: 5) as? ReactImageComponentView)
        while image.imageView.loadState == .loading {
            await Task.yield()
        }
        #expect(sink.imageEvents == [.loadStart, .load(Size(width: 40, height: 20)), .loadEnd])
        #expect(image.imageView.intrinsicContentSize == Size(width: 40, height: 20))
        #expect(image.imageView.contentMode == .contain)
        #expect(image.imageView.tint == .fixed(Color(1, 0, 0, 1)))
        #expect(image.imageView.blurRadius == 4)

        props.uri = "asset:/missing.png"
        context.construct {
            surface.updateImage(5, frame: frame, props: props)
            surface.commit()
        }
        #expect(
            sink.imageEvents.suffix(2)
                == [.error("Unsupported image source asset:/missing.png"), .loadEnd])

        // A remote source's headers and cache policy reach its request.
        let token = RemoteImageRequest.Header(name: "Authorization", value: "Bearer a")
        props.uri = "https://images.test/avatar.png"
        props.headers = [token]
        props.cachePolicy = .reload
        context.construct {
            surface.updateImage(5, frame: frame, props: props)
            surface.commit()
        }
        #expect(
            image.imageView.source
                == .remote(
                    RemoteImageRequest(
                        url: "https://images.test/avatar.png", headers: [token],
                        cachePolicy: .reload)))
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
