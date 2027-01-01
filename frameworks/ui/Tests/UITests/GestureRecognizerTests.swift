import Testing
import UITestSupport

@testable import BitmeadowUI

/// Gestures, driven through a scene with the event values hosts send.
@MainActor
@Suite(.uiContext) struct GestureRecognizerTests {
    @MainActor private final class Log {
        var entries: [String] = []

        func record(_ name: String, _ recognizer: GestureRecognizer) {
            recognizer.action = { [weak self] in self?.entries.append("\(name) \($0.state)") }
        }
    }

    @MainActor private final class Together: GestureRecognizerDelegate {
        func gestureRecognizer(
            _ recognizer: GestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: GestureRecognizer
        ) -> Bool { true }
    }

    private final class PressView: View {
        var events: [EventType] = []
        override func handleEvent(_ event: Event) -> EventHandling {
            events.append(event.type)
            return .handled
        }
    }

    private func makeScene(_ root: View) -> WindowScene {
        root.frame = Rect(x: 0, y: 0, width: 200, height: 200)
        let window = Window(title: "Gestures", frame: root.frame)
        window.setContentView(root)
        window.orderFront()
        let scene = WindowScene(inMemoryWindows: [window])
        scene.displayBounds = root.frame
        root.layoutIfNeeded()
        return scene
    }

    @discardableResult
    private func send(
        _ scene: WindowScene, _ type: EventType, _ x: Double, _ y: Double, at milliseconds: UInt64,
        touch: UInt64 = 0
    ) -> EventHandling {
        scene.dispatchEvent(
            Event(
                type: type, location: Point(x: x, y: y),
                timestampNanoseconds: milliseconds * 1_000_000,
                sequenceID: InputSequenceID(rawValue: touch), button: .left))
    }

    private func frame(_ scene: WindowScene, at milliseconds: UInt64) {
        _ = scene.uiContext.advanceFrame(
            FrameTime(targetPresentationNanoseconds: milliseconds * 1_000_000))
    }

    // MARK: - Taps

    private func tapScene() -> (WindowScene, Log) {
        let root = View()
        let log = Log()
        let single = TapGestureRecognizer()
        let double = TapGestureRecognizer()
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        log.record("single", single)
        log.record("double", double)
        root.addGestureRecognizer(single)
        root.addGestureRecognizer(double)
        return (makeScene(root), log)
    }

    @Test(arguments: [(EventType.pointerDown, EventType.pointerUp), (.touchDown, .touchUp)])
    func aSingleTapWaitsForTheDoubleTapToFail(down: EventType, up: EventType) {
        let (scene, log) = tapScene()
        send(scene, down, 50, 50, at: 100)
        send(scene, up, 50, 50, at: 150)
        send(scene, down, 52, 50, at: 300)
        send(scene, up, 52, 50, at: 350)
        #expect(log.entries == ["double ended"])
        frame(scene, at: 1_000)
        #expect(log.entries == ["double ended"])
        #expect(scene.uiContext.timedGestures.isEmpty)

        send(scene, down, 50, 50, at: 2_000)
        send(scene, up, 50, 50, at: 2_050)
        #expect(scene.uiContext.needsAnotherFrame)
        frame(scene, at: 2_300)
        #expect(log.entries == ["double ended"])
        frame(scene, at: 2_400)
        #expect(log.entries == ["double ended", "single ended"])
        #expect(!scene.uiContext.needsAnotherFrame)
    }

    @Test func aLateSecondTapIsANewTap() {
        let (scene, log) = tapScene()
        send(scene, .pointerDown, 50, 50, at: 100)
        send(scene, .pointerUp, 50, 50, at: 150)
        // No frame ran in between.
        send(scene, .pointerDown, 50, 50, at: 900)
        #expect(log.entries == ["single ended"])
    }

    @Test func movingAwayIsNoTap() {
        let (scene, log) = tapScene()
        send(scene, .touchDown, 50, 50, at: 100)
        send(scene, .touchMoved, 50, 70, at: 120)
        send(scene, .touchUp, 50, 70, at: 150)
        frame(scene, at: 1_000)
        #expect(log.entries.isEmpty)
    }

    @Test func aControlKeepsItsTapsFromTheViewsAroundIt() {
        let root = View()
        let control = Control()
        control.frame = Rect(x: 20, y: 20, width: 60, height: 30)
        var pressed = 0
        control.onPrimaryAction { _ in pressed += 1 }
        root.addSubview(control)
        let log = Log()
        let tap = TapGestureRecognizer()
        log.record("tap", tap)
        root.addGestureRecognizer(tap)
        let scene = makeScene(root)

        send(scene, .touchDown, 40, 30, at: 100)
        send(scene, .touchUp, 40, 30, at: 150)
        #expect(pressed == 1 && log.entries.isEmpty)
        send(scene, .touchDown, 150, 150, at: 1_100)
        send(scene, .touchUp, 150, 150, at: 1_150)
        #expect(pressed == 1 && log.entries == ["tap ended"])
    }

    // MARK: - Two fingers

    @Test func aTrackpadPinchesAndTurnsAtOnce() {
        let root = View()
        let log = Log()
        let (pinch, rotation) = (PinchGestureRecognizer(), RotationGestureRecognizer())
        let together = Together()
        pinch.delegate = together
        log.record("pinch", pinch)
        log.record("rotation", rotation)
        root.addGestureRecognizer(pinch)
        root.addGestureRecognizer(rotation)
        let scene = makeScene(root)
        func gesture(_ type: EventType, _ phase: ScrollPhase, _ amount: Double) {
            _ = scene.dispatchEvent(
                Event(
                    type: type, location: Point(x: 50, y: 50), scrollPhase: phase,
                    magnification: type == .magnify ? amount : 0,
                    rotation: type == .rotate ? amount : 0))
        }
        gesture(.magnify, .began, 0.5)
        gesture(.rotate, .began, 10)
        gesture(.magnify, .changed, 1)
        gesture(.rotate, .changed, 5)
        #expect(pinch.scale == 3 && rotation.rotation == 15)
        gesture(.magnify, .ended, 0)
        gesture(.rotate, .ended, 0)
        #expect(
            log.entries == [
                "pinch began", "rotation began", "pinch changed", "rotation changed",
                "pinch ended", "rotation ended",
            ])
        #expect(pinch.scale == 1 && pinch.state == .possible)
    }

    @Test func twoTouchesPinchAndTurnAtOnce() {
        let root = View()
        let (pinch, rotation) = (PinchGestureRecognizer(), RotationGestureRecognizer())
        let together = Together()
        pinch.delegate = together
        root.addGestureRecognizer(pinch)
        root.addGestureRecognizer(rotation)
        let scene = makeScene(root)
        send(scene, .touchDown, 50, 100, at: 0, touch: 1)
        send(scene, .touchDown, 100, 100, at: 10, touch: 2)
        // Apart to 100 points, which counts from here.
        send(scene, .touchMoved, 150, 100, at: 20, touch: 2)
        #expect(pinch.state == .began && pinch.scale == 1)
        #expect(pinch.location == Point(x: 100, y: 100))
        // Up the screen is counterclockwise.
        send(scene, .touchMoved, 120, 30, at: 30, touch: 2)
        #expect(rotation.state == .began && rotation.rotation == 0)
        send(scene, .touchMoved, 50, 0, at: 40, touch: 2)
        #expect(abs(rotation.rotation - 45) < 0.001)
        #expect(abs(pinch.scale - 1) < 0.001)
        var last: GestureRecognizer.State?
        pinch.action = { last = $0.state }
        send(scene, .touchUp, 50, 0, at: 50, touch: 2)
        #expect(last == .ended)
        send(scene, .touchUp, 50, 100, at: 60, touch: 1)
        #expect(pinch.state == .possible && rotation.state == .possible)
    }

    @Test func oneOfTwoGesturesWinsByDefault() {
        let root = View()
        let (pinch, rotation) = (PinchGestureRecognizer(), RotationGestureRecognizer())
        let log = Log()
        log.record("pinch", pinch)
        log.record("rotation", rotation)
        root.addGestureRecognizer(pinch)
        root.addGestureRecognizer(rotation)
        let scene = makeScene(root)
        send(scene, .touchDown, 50, 100, at: 0, touch: 1)
        send(scene, .touchDown, 100, 100, at: 10, touch: 2)
        send(scene, .touchMoved, 150, 100, at: 20, touch: 2)
        send(scene, .touchMoved, 50, 0, at: 30, touch: 2)
        #expect(log.entries == ["pinch began", "pinch changed"])
        #expect(rotation.state == .failed)
    }

    // MARK: - Presses and pans

    private func scrollingContent(_ view: View) -> ScrollView {
        let scroll = ScrollView()
        scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
        let document = View()
        document.frame = Rect(x: 0, y: 0, width: 200, height: 1_000)
        view.frame = Rect(x: 0, y: 40, width: 200, height: 60)
        document.addSubview(view)
        scroll.documentView = document
        return scroll
    }

    @Test func aScrollCancelsTheButtonUnderTheFinger() {
        let control = Control()
        var pressed = 0
        control.onPrimaryAction { _ in pressed += 1 }
        let scroll = scrollingContent(control)
        let scene = makeScene(scroll)
        send(scene, .touchDown, 50, 60, at: 0)
        #expect(control.isPressed)
        send(scene, .touchMoved, 50, 45, at: 16)
        #expect(!control.isPressed && scroll.interactionPhase == .dragging)
        send(scene, .touchMoved, 50, 25, at: 32)
        send(scene, .touchUp, 50, 25, at: 48)
        #expect(scroll.contentOffset.y == 20 && pressed == 0)
    }

    @Test func aFingerThatStopsAGlidePressesNothing() {
        let view = PressView()
        let scroll = scrollingContent(view)
        view.frame = Rect(x: 0, y: 0, width: 200, height: 1_000)
        let scene = makeScene(scroll)
        send(scene, .touchDown, 50, 150, at: 1_000)
        for step in 1...5 as ClosedRange<UInt64> {
            send(scene, .touchMoved, 50, 150 - Double(step) * 20, at: 1_000 + step * 16)
        }
        send(scene, .touchUp, 50, 50, at: 1_090)
        #expect(scroll.interactionPhase == .decelerating)
        view.events = []
        send(scene, .touchDown, 50, 100, at: 1_150)
        #expect(scroll.interactionPhase == .dragging)
        send(scene, .touchUp, 50, 100, at: 1_200)
        #expect(scroll.interactionPhase == .idle)
        #expect(view.events.isEmpty)
    }

    @Test func aPanFollowsAViewItMoves() {
        let root = View()
        let card = View()
        card.frame = Rect(x: 20, y: 20, width: 50, height: 50)
        root.addSubview(card)
        let pan = PanGestureRecognizer { recognizer in
            guard let pan = recognizer as? PanGestureRecognizer else { return }
            card.frame.origin.x += pan.translation.x
            card.frame.origin.y += pan.translation.y
            pan.translation = .zero
        }
        card.addGestureRecognizer(pan)
        let scene = makeScene(root)
        send(scene, .pointerDown, 40, 40, at: 0)
        send(scene, .pointerDragged, 60, 40, at: 16)
        for x in [70.0, 90, 120] { send(scene, .pointerDragged, x, 50, at: UInt64(x)) }
        #expect(card.frame.origin == Point(x: 80, y: 30))
    }

    @Test func aPanCanFollowATrackpadScroll() {
        let root = PressView()
        let pan = PanGestureRecognizer()
        pan.allowsScrolling = true
        root.addGestureRecognizer(pan)
        let scene = makeScene(root)
        func scroll(_ phase: ScrollPhase, _ y: Double) {
            _ = scene.dispatchEvent(
                Event(
                    type: .scrollWheel, location: Point(x: 50, y: 50), scrollDeltaY: y,
                    scrollSource: .finger, scrollPhase: phase))
        }
        scroll(.began, 12)
        scroll(.changed, 8)
        #expect(pan.state == .changed && pan.translation == Point(x: 0, y: -8))
        scroll(.ended, 0)
        #expect(pan.state == .possible)
        #expect(!root.events.contains(.scrollWheel))
    }

    @Test func fingersOnViewsApartMakeGesturesApart() {
        let root = View()
        let log = Log()
        for (name, x) in [("left", 0.0), ("right", 100)] {
            let view = View()
            view.frame = Rect(x: x, y: 0, width: 100, height: 200)
            let pan = PanGestureRecognizer()
            log.record(name, pan)
            view.addGestureRecognizer(pan)
            root.addSubview(view)
        }
        let scene = makeScene(root)
        send(scene, .touchDown, 50, 50, at: 0, touch: 1)
        send(scene, .touchDown, 150, 50, at: 0, touch: 2)
        send(scene, .touchMoved, 50, 80, at: 16, touch: 1)
        send(scene, .touchMoved, 150, 80, at: 16, touch: 2)
        #expect(log.entries == ["left began", "right began"])
    }

    @Test func aSwipeIsQuickAndStraight() {
        let root = View()
        let log = Log()
        let swipe = SwipeGestureRecognizer()
        swipe.direction = .left
        log.record("swipe", swipe)
        root.addGestureRecognizer(swipe)
        let scene = makeScene(root)
        func stroke(from start: UInt64, over duration: UInt64, dy: Double) {
            send(scene, .touchDown, 150, 50, at: start)
            send(scene, .touchMoved, 120, 50 + dy / 2, at: start + duration / 2)
            send(scene, .touchMoved, 80, 50 + dy, at: start + duration)
            send(scene, .touchUp, 80, 50 + dy, at: start + duration)
        }
        stroke(from: 1_000, over: 800, dy: 0)
        stroke(from: 3_000, over: 100, dy: 60)
        #expect(log.entries.isEmpty)
        stroke(from: 5_000, over: 100, dy: 10)
        #expect(log.entries == ["swipe ended"])
    }

    // MARK: - Fingers on BitmeadowUI's own views

    @Test func aFingerSelectsTheRowItTapsAndNotTheOneItDrags() {
        let (scene, list) = reorderableList()
        var opened: [Int] = []
        list.onActivateItem = { _, index in opened.append(index) }
        send(scene, .touchDown, 50, 150, at: 100)
        send(scene, .touchMoved, 50, 130, at: 116)
        send(scene, .touchUp, 50, 130, at: 132)
        #expect(list.selectedItemIDs.isEmpty)
        list.contentOffset = .zero
        send(scene, .touchDown, 50, 50, at: 2_000)
        #expect(list.selectedItemIDs.isEmpty)
        send(scene, .touchUp, 50, 50, at: 2_050)
        #expect(list.selectedItemIDs == [CollectionItemID(1)])
        #expect(opened == [1])

        list.selectionMode = .multiple
        send(scene, .touchDown, 50, 90, at: 3_000)
        send(scene, .touchUp, 50, 90, at: 3_050)
        #expect(list.selectedItemIDs == [CollectionItemID(1), CollectionItemID(2)])
        #expect(opened == [1])
    }

    @Test func aFingerPlacesTheCaretAndSelectsAWord() {
        let root = View()
        let field = TextField()
        field.stringValue = "hello world"
        field.frame = Rect(x: 0, y: 0, width: 200, height: 30)
        root.addSubview(field)
        let scene = makeScene(root)
        send(scene, .touchDown, 12, 15, at: 1_000)
        #expect(!field.isFocused)
        send(scene, .touchUp, 12, 15, at: 1_050)
        #expect(field.isFocused && field.model.selection.anchor == field.model.selection.head)
        #expect(field.model.selection.head < 11)
        send(scene, .touchDown, 12, 15, at: 1_200)
        send(scene, .touchUp, 12, 15, at: 1_250)
        #expect(field.model.selection.anchor != field.model.selection.head)
    }

    // MARK: - Hovering, interruption and subclasses

    @Test func hoveringFollowsThePointerWithNoButtonDown() {
        let root = View()
        let view = View()
        view.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        root.addSubview(view)
        let log = Log()
        let hover = HoverGestureRecognizer()
        log.record("hover", hover)
        view.addGestureRecognizer(hover)
        let scene = makeScene(root)
        send(scene, .pointerMoved, 10, 10, at: 0)
        send(scene, .pointerMoved, 20, 30, at: 16)
        #expect(hover.location == Point(x: 20, y: 30))
        send(scene, .pointerMoved, 150, 30, at: 32)
        send(scene, .pointerMoved, 20, 30, at: 48)
        send(scene, .pointerExited, 0, 0, at: 64)
        #expect(
            log.entries == [
                "hover began", "hover changed", "hover ended", "hover began", "hover ended",
            ])
    }

    @Test func removingTheViewCancelsItsGesture() {
        let root = View()
        let view = View()
        view.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        root.addSubview(view)
        let log = Log()
        let pan = PanGestureRecognizer()
        log.record("pan", pan)
        view.addGestureRecognizer(pan)
        let scene = makeScene(root)
        send(scene, .touchDown, 10, 10, at: 0)
        send(scene, .touchMoved, 10, 40, at: 16)
        view.removeFromSuperview()
        #expect(log.entries == ["pan began", "pan cancelled"])
        #expect(pan.state == .possible)
        send(scene, .touchMoved, 10, 60, at: 32)
        #expect(log.entries.count == 2)
    }

    /// Recognizes a press of the pointer's right button at once.
    private final class RightPress: GestureRecognizer {
        var resets = 0
        override func handleEvent(_ event: Event) {
            state = event.type == .pointerDown && event.button == .right ? .ended : .failed
        }
        override func reset() {
            super.reset()
            resets += 1
        }
    }

    @Test func aSubclassRecognizesItsOwnGesture() {
        let root = PressView()
        let press = RightPress()
        let log = Log()
        log.record("press", press)
        root.addGestureRecognizer(press)
        let scene = makeScene(root)
        _ = scene.dispatchEvent(
            Event(type: .pointerDown, location: Point(x: 10, y: 10), button: .right))
        _ = scene.dispatchEvent(
            Event(type: .pointerUp, location: Point(x: 10, y: 10), button: .right))
        #expect(log.entries == ["press ended"])
        #expect(!root.events.contains(.pointerDown) && press.resets == 1)
        send(scene, .pointerDown, 10, 10, at: 0)
        #expect(root.events.contains(.pointerDown))
    }

    // MARK: - Reordering

    private func reorderableList() -> (WindowScene, ListView) {
        let list = ListView()
        list.rowHeight = 40
        list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<50)))
        list.reordering = CollectionReorderingConfiguration()
        let scene = makeScene(list)
        return (scene, list)
    }

    @Test func aFingerScrollsAReorderableList() {
        let (scene, list) = reorderableList()
        send(scene, .touchDown, 50, 150, at: 100)
        send(scene, .touchMoved, 50, 130, at: 116)
        send(scene, .touchMoved, 50, 100, at: 132)
        frame(scene, at: 1_000)
        #expect(scene.activeDragSession == nil)
        #expect(list.contentOffset.y == 30)
    }

    @Test func aLongPressPicksUpARow() {
        let (scene, list) = reorderableList()
        send(scene, .touchDown, 50, 100, at: 100)
        frame(scene, at: 400)
        #expect(scene.activeDragSession == nil)
        frame(scene, at: 700)
        #expect(scene.activeDragSession != nil)
        send(scene, .touchMoved, 50, 20, at: 716)
        #expect(list.contentOffset == .zero)
        send(scene, .touchCancelled, 50, 20, at: 732)
        #expect(scene.activeDragSession == nil)
        // The list scrolls again.
        send(scene, .touchDown, 50, 150, at: 1_100, touch: 3)
        send(scene, .touchMoved, 50, 130, at: 1_116, touch: 3)
        send(scene, .touchMoved, 50, 100, at: 1_132, touch: 3)
        #expect(list.contentOffset.y == 30)
    }

    @Test func aPointerPicksUpTheRowItMovesFrom() {
        let (scene, list) = reorderableList()
        send(scene, .pointerDown, 50, 100, at: 100)
        #expect(scene.activeDragSession == nil)
        send(scene, .pointerDragged, 50, 105, at: 116)
        #expect(scene.activeDragSession != nil)
        #expect(list.contentOffset == .zero)
    }
}
