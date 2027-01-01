import UITestSupport
import Testing

@testable import Layers
@testable import BitmeadowUI

/// A scene's frame: the order its work runs in, the input it holds and
/// coalesces between frames, and the one publication it makes.
@MainActor
@Suite(.uiContext) struct SceneFrameTests {
    final class FrameView: View {
        var log: [String] = []
        var received: [Event] = []

        override func handleEvent(_ event: Event) -> EventHandling {
            // Hover tracking's enter and exit are the scene's own events.
            guard event.type != .pointerEntered, event.type != .pointerExited else {
                return .notHandled
            }
            received.append(event)
            log.append("input")
            return .handled
        }

        override func layout() {
            log.append("layout")
        }
    }

    private struct Harness {
        let scene: WindowScene
        let view: FrameView
        let sink: InMemoryCommitSink
        var requests: Int { requestCount.value }
        let requestCount: Counter
    }

    final class Counter {
        var value = 0
    }

    private func makeHarness() -> Harness {
        let view = FrameView()
        view.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        let window = Window(title: "Frame")
        window.setContentView(view)
        window.orderFront()
        let scene = WindowScene(inMemoryWindows: [window])
        let counter = Counter()
        scene.setFrameRequestHandler { counter.value += 1 }
        let sink = scene.visualContext.commitSink as! InMemoryCommitSink
        return Harness(scene: scene, view: view, sink: sink, requestCount: counter)
    }

    private func frame(_ nanoseconds: UInt64) -> FrameTime {
        FrameTime(targetPresentationNanoseconds: nanoseconds)
    }

    private func motion(_ x: Double, at timestamp: UInt64) -> Event {
        Event(type: .pointerMoved, location: Point(x: x, y: 10), timestampNanoseconds: timestamp)
    }

    @Test func sceneInsetsInvalidateLayoutOnlyWhenChanged() throws {
        let h = makeHarness()
        _ = try h.scene.runFrame(frame(10))
        #expect(h.scene.insets.unobscured == .zero)
        h.view.log.removeAll()
        let insets = SceneInsets(
            systemBars: EdgeInsets(top: 24, bottom: 20),
            displayCutout: EdgeInsets(top: 40, left: 8),
            keyboard: EdgeInsets(bottom: 300))
        h.scene.insets = insets
        _ = try h.scene.runFrame(frame(20))
        #expect(h.view.log == ["layout"])
        #expect(
            h.view.window?.windowScene?.insets.safeArea == EdgeInsets(top: 40, left: 8, bottom: 20))
        #expect(insets.unobscured == EdgeInsets(top: 40, left: 8, bottom: 300))
        h.scene.insets = insets
        _ = try h.scene.runFrame(frame(30))
        #expect(h.view.log == ["layout"])
    }

    // MARK: - Order

    @Test func callbacksDistinguishAnUnknownDeadlineFromThePresentationTarget() throws {
        let harness = makeHarness()
        var deadlines: [UInt64?] = []
        let request = harness.view.requestFrames { deadlines.append($0.deadlineNanoseconds) }
        defer { request.cancel() }
        _ = try harness.scene.runFrame(frame(10))
        _ = try harness.scene.runFrame(
            FrameTime(targetPresentationNanoseconds: 20, deadlineNanoseconds: 18))
        #expect(deadlines == [nil, 18])
    }

    @Test func lateFramesCannotReachDetachedContent() throws {
        let harness = makeHarness()
        let request = harness.view.requestFrames { _ in Issue.record("late callback") }
        defer { request.cancel() }
        harness.scene.receiveInput(motion(10, at: 1))
        let requests = harness.requests
        try harness.scene.disconnect()
        harness.view.setNeedsLayout()
        #expect(harness.requests == requests)
        #expect(throws: UIError.self) { try harness.scene.runFrame(frame(2)) }
        #expect(harness.view.received.isEmpty)
    }

    @Test func callbackCannotRecursivelyAdvanceTheSameFrame() throws {
        let harness = makeHarness()
        var callbacks = 0
        let request = harness.view.requestFrames { _ in
            callbacks += 1
            if callbacks == 1 {
                #expect(throws: UIError.self) { try harness.scene.runFrame(self.frame(2)) }
            }
        }
        defer { request.cancel() }
        _ = try harness.scene.runFrame(frame(1))
        #expect(callbacks == 1)
        _ = try harness.scene.runFrame(frame(3))
        #expect(callbacks == 2)
    }

    @Test func aFrameRunsInputCallbacksAnimationsLayoutThenOnePublication() throws {
        let harness = makeHarness()
        let view = harness.view
        _ = try harness.scene.runFrame(frame(1))
        view.log.removeAll()
        let committedBefore = harness.sink.transactions.count

        let registration = view.requestFrames { [weak view] _ in view?.log.append("callback") }
        harness.scene.uiContext.animateValue(
            owner: view, property: AnimationPropertyKey(rawValue: "test.order"), from: 0, to: 1,
            options: ValueAnimationOptions()
        ) { [weak view] _ in view?.log.append("animation") }
        // Input arrives while a frame is requested, so it is held for it.
        view.setNeedsLayout()
        view.log.removeAll()
        harness.scene.receiveInput(motion(5, at: 2))
        #expect(view.log.isEmpty, "motion waits for the frame")
        // A commit made between frames waits for the frame's publication.
        let layer = harness.scene.visualContext.makeLayer(
            LayerDescriptor(frame: .init(x: 0, y: 0, width: 1, height: 1)))
        try harness.scene.visualContext.transaction { try $0.createExisting(layer) }
        #expect(harness.sink.transactions.count == committedBefore)

        _ = try harness.scene.runFrame(frame(16_000_000))
        #expect(Array(view.log.prefix(4)) == ["input", "callback", "animation", "layout"])
        #expect(harness.sink.transactions.count > committedBefore)
        registration.cancel()
    }

    // MARK: - One publication

    @Test func commitsBetweenFramesAskForOneFrameAndPublishAtIt() throws {
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        let requestsBefore = harness.requests
        let committedBefore = harness.sink.transactions.count
        let context = harness.scene.visualContext
        for index in 0..<3 {
            let layer = context.makeLayer(
                LayerDescriptor(frame: .init(x: Double(index), y: 0, width: 1, height: 1)))
            try context.transaction { try $0.createExisting(layer) }
        }
        #expect(harness.requests == requestsBefore + 1)
        #expect(harness.sink.transactions.count == committedBefore)
        _ = try harness.scene.runFrame(frame(2))
        #expect(harness.sink.transactions.count == committedBefore + 3)
        #expect(!context.hasPendingFrameCommits)
    }

    @Test func aViewChangeAsksForAFrameOnceAndTheFrameItselfAsksForNone() throws {
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        let requestsBefore = harness.requests
        harness.view.alphaValue = 0.5
        harness.view.setNeedsDisplay()
        harness.view.setNeedsLayout()
        #expect(harness.requests == requestsBefore + 1)
        _ = try harness.scene.runFrame(frame(2))
        #expect(harness.requests == requestsBefore + 1, "a frame's own work asks for no frame")
    }

    @Test func aFrameThatLeavesAnimationAsksForTheNext() throws {
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        harness.scene.uiContext.animateValue(
            owner: harness.view, property: AnimationPropertyKey(rawValue: "test.next"), from: 0,
            to: 1,
            options: ValueAnimationOptions()
        ) { _ in }
        let requestsBefore = harness.requests
        _ = try harness.scene.runFrame(frame(16_000_000))
        #expect(harness.requests == requestsBefore + 1)
    }

    @Test func frameCallbacksRequestedDuringLayoutAskForTheNextFrame() throws {
        final class LayoutStarter: View {
            var delivered = 0
            private var request: FrameRequest?
            override func layout() {
                request = request ?? requestFrames { [weak self] _ in self?.delivered += 1 }
            }
        }
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        let starter = LayoutStarter()
        starter.frame = Rect(x: 0, y: 0, width: 10, height: 10)
        harness.view.addSubview(starter)
        let requestsBefore = harness.requests
        _ = try harness.scene.runFrame(frame(2))
        #expect(harness.requests == requestsBefore + 1)
        _ = try harness.scene.runFrame(frame(3))
        #expect(starter.delivered == 1)
    }

    @Test func aViewShownDuringLayoutResumesItsPausedFrames() throws {
        final class Revealer: View {
            let child = View()
            override func layout() { child.isHidden = false }
        }
        let harness = makeHarness()
        let revealer = Revealer()
        revealer.child.isHidden = true
        revealer.addSubview(revealer.child)
        var resumes: [Bool] = []
        let request = revealer.child.requestFramesWhileVisible { resumes.append($1) }
        _ = try harness.scene.runFrame(frame(1))
        #expect(resumes.isEmpty)

        revealer.frame = Rect(x: 0, y: 0, width: 10, height: 10)
        harness.view.addSubview(revealer)
        let requestsBefore = harness.requests
        _ = try harness.scene.runFrame(frame(2))
        #expect(harness.requests == requestsBefore + 1)
        _ = try harness.scene.runFrame(frame(3))
        _ = try harness.scene.runFrame(frame(4))
        #expect(resumes == [true, false])

        harness.scene.windows[0].orderOut()
        let requestsHidden = harness.requests
        _ = try harness.scene.runFrame(frame(5))
        #expect(harness.requests == requestsHidden, "a hidden window produces no frames")
        request.cancel()
    }

    // MARK: - Input

    @Test func cancelledInputCannotReachTheNextAttachment() throws {
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        harness.view.setNeedsLayout()
        harness.scene.receiveInput(motion(12, at: 1_000))
        harness.scene.cancelInputSequences()
        _ = try harness.scene.runFrame(frame(2))
        #expect(harness.view.received.isEmpty)
    }

    @Test func motionBetweenFramesArrivesAsOneEventWithItsHistory() throws {
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        harness.view.setNeedsLayout()
        for (index, x) in [10.0, 20, 30].enumerated() {
            harness.scene.receiveInput(motion(x, at: UInt64(index + 1) * 1_000))
        }
        #expect(harness.view.received.isEmpty)
        let shown = try harness.scene.runFrame(frame(2))
        #expect(harness.view.received.count == 1)
        let event = try #require(harness.view.received.first)
        #expect(event.location.x == 30)
        #expect(event.coalescedEvents.map(\.location.x) == [10, 20])
        #expect(event.coalescedEvents.allSatisfy { $0.coalescedEvents.isEmpty })
        // The frame shows the motion from its earliest sample.
        #expect(shown.inputTimestampsNanoseconds == [1_000])
    }

    @Test func aButtonBetweenMotionsSplitsThemAndArrivesAtOnceInOrder() throws {
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        harness.view.setNeedsLayout()
        harness.scene.receiveInput(motion(10, at: 1))
        harness.scene.receiveInput(motion(20, at: 2))
        harness.scene.receiveInput(
            Event(type: .pointerDown, location: Point(x: 20, y: 10), timestampNanoseconds: 3))
        #expect(harness.view.received.map(\.type) == [.pointerMoved, .pointerDown])
        harness.scene.receiveInput(
            Event(type: .pointerDragged, location: Point(x: 30, y: 10), timestampNanoseconds: 4))
        harness.scene.receiveInput(
            Event(type: .pointerDragged, location: Point(x: 40, y: 10), timestampNanoseconds: 5))
        #expect(harness.view.received.count == 2)
        _ = try harness.scene.runFrame(frame(2))
        #expect(
            harness.view.received.map(\.type) == [.pointerMoved, .pointerDown, .pointerDragged])
        #expect(harness.view.received[2].coalescedEvents.map(\.location.x) == [30])
    }

    @Test func motionOverAnIdleSceneArrivesWithoutWaitingForAFrame() throws {
        let harness = makeHarness()
        _ = try harness.scene.runFrame(frame(1))
        harness.scene.receiveInput(motion(10, at: 1))
        #expect(harness.view.received.map(\.location.x) == [10])
    }

    @Test func scrollChangesBetweenFramesSumIntoOneScroll() throws {
        let first = Event(
            type: .scrollWheel, scrollDeltaX: 1, scrollDeltaY: 2, scrollSource: .finger,
            scrollPhase: .changed)
        let second = Event(
            type: .scrollWheel, scrollDeltaX: 3, scrollDeltaY: 4, scrollSource: .finger,
            scrollPhase: .changed)
        let merged = try #require(first.coalescing(second))
        #expect(merged.scrollDeltaX == 4 && merged.scrollDeltaY == 6)
        #expect(merged.coalescedEvents.count == 1)
        let all = try #require(merged.coalescing(second))
        #expect(all.scrollDeltaY == 10)
        #expect(all.coalescedEvents.map(\.scrollDeltaY) == [2, 4], "a sample keeps its own change")
        let ended = Event(type: .scrollWheel, scrollSource: .finger, scrollPhase: .ended)
        #expect(first.coalescing(ended) == nil, "a phase ending is discrete")
    }

    @Test func relocatingAnEventConvertsItsHistoryWithIt() {
        var event = motion(30, at: 3)
        event.coalescedEvents = [motion(10, at: 1), motion(20, at: 2)]
        let local = event.relocated { Point(x: $0.x * 2, y: $0.y - 10) }
        #expect(local.location == Point(x: 60, y: 0))
        #expect(local.coalescedEvents.map(\.location) == [Point(x: 20, y: 0), Point(x: 40, y: 0)])
    }
}
