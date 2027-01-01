import BitmeadowAnimation
import BitmeadowGeometry
@testable import RenderModel
import Testing

@testable import BitmeadowUI

/// A scroll in motion belongs to the renderer once a UI frame has published
/// it: while the UI is busy the content and its indicator keep moving, no
/// further than what the UI has prepared.
@MainActor
@Suite struct ScrollMotionTests {
    /// The offset of the scrolled layer, and where the thumb that follows it
    /// lies.
    private func shown(_ scene: RenderSnapshot, at time: UInt64) throws -> (
        offset: Float, thumb: Float?
    ) {
        let sample = scene.samplingAnimations(at: time) ?? scene
        let layers = sample.tree.layers.keys.compactMap { sample.tree.get($0) }
        // Past the top it is negative, while layers that never scroll have 0.
        let offset = layers.map { $0.effectiveScrollOffset().y }.max { abs($0) < abs($1) } ?? 0
        let thumb = layers.first { $0.presentation.linked[.positionY] != nil }
        return (offset, thumb?.effectivePosition().y)
    }

    @Test func aScrollKeepsMovingWhileTheUIIsBusy() throws {
        var scroll: ScrollView!
        let stage = try ScrollStage {
            scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 4000)
            scroll.documentView = document
            return scroll
        }
        _ = try stage.frame(at: ScrollStage.ms(0))
        scroll.setContentOffset(Point(x: 0, y: 2000), animated: true)
        let begun = try stage.frame(at: ScrollStage.ms(16))
        #expect(scroll.interactionPhase == .animating)

        // The renderer alone, for the rest of the motion.
        var last: Float = 0
        var lastThumb: Float = 0
        for step in 2...45 as ClosedRange<UInt64> {
            let now = try shown(begun, at: ScrollStage.ms(step * 16))
            #expect(now.offset >= last)
            let thumb = try #require(now.thumb)
            #expect(thumb >= lastThumb)
            lastThumb = thumb
            last = now.offset
        }
        #expect(last == 2000)
        #expect(lastThumb > 50)

        // A UI that returns finds the content where the renderer shows it.
        let shownThen = try shown(begun, at: ScrollStage.ms(100)).offset
        let resumed = try stage.frame(at: ScrollStage.ms(100))
        #expect(abs(Float(scroll.contentOffset.y) - shownThen) < 0.5)
        #expect(abs(try shown(resumed, at: ScrollStage.ms(100)).offset - shownThen) < 0.01)
        let ended = try stage.frame(at: ScrollStage.ms(800))
        #expect(scroll.contentOffset.y == 2000)
        #expect(scroll.interactionPhase == .idle)
        #expect(try shown(ended, at: ScrollStage.ms(800)).offset == 2000)
    }

    @Test func aScrollHoldsAtTheLastPreparedRow() throws {
        var list: ListView!
        let stage = try ScrollStage {
            list = ListView()
            list.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            list.rowHeight = 20
            let context = list.uiContext
            list.makeRow = { context.construct { View() } }
            list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<1000)))
            return list
        }
        _ = try stage.frame(at: ScrollStage.ms(0))
        list.setContentOffset(Point(x: 0, y: 4000), animated: true)
        let begun = try stage.frame(at: ScrollStage.ms(16))
        let prepared = Float(list.preparedCoverage.verticalSpan.high - 200)
        #expect(try shown(begun, at: ScrollStage.ms(200)).offset <= prepared + 0.01)
        #expect(abs(try shown(begun, at: ScrollStage.ms(200)).offset - prepared) < 0.01)

        // The next UI frame prepares where the motion is by then.
        let resumed = try stage.frame(at: ScrollStage.ms(200))
        #expect(try shown(resumed, at: ScrollStage.ms(200)).offset > prepared)
    }

    @Test func aTouchStopsTheContentWhereItIsShown() throws {
        var scroll: ScrollView!
        let stage = try ScrollStage {
            scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 40_000)
            scroll.documentView = document
            return scroll
        }
        _ = try stage.frame(at: ScrollStage.ms(0))
        for step in 1...4 as ClosedRange<UInt64> {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(step * 8),
                    scrollDeltaY: 30,
                    scrollSource: .finger,
                    scrollPhase: step == 1 ? .began : .changed))
        }
        _ = scroll.handleEvent(
            Event(type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(33), scrollPhase: .ended)
        )
        #expect(scroll.interactionPhase == .decelerating)
        let begun = try stage.frame(at: ScrollStage.ms(48))
        let stalled = try shown(begun, at: ScrollStage.ms(300)).offset
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(300),
                scrollPhase: .mayBegin))
        #expect(scroll.interactionPhase == .idle)
        #expect(abs(Float(scroll.contentOffset.y) - stalled) < 0.5)
        let stopped = try stage.frame(at: ScrollStage.ms(316))
        #expect(abs(try shown(stopped, at: ScrollStage.ms(400)).offset - stalled) < 0.5)
    }

    // MARK: - Input without the UI

    /// A host that receives input elsewhere, driven by hand.
    private final class Owner: ScrollGestureOwner {
        var session: ScrollSession?
        var taken = 0
        func handOver(_ gesture: ScrollGesture, to session: any ScrollInput) -> Bool {
            self.session = session as? ScrollSession
            return true
        }
        func takeBack(_ session: any ScrollInput) {
            if self.session === session { self.session = nil }
            taken += 1
        }
    }

    /// A list whose trackpad gesture has begun and gone to a session.
    private func handedOver() async throws -> (ScrollStage, ListView, UInt64, Owner, ScrollSession)
    {
        let (stage, list, time) = try await idleList()
        let owner = Owner()
        stage.scene.scrollGestureOwner = owner
        for step in 0..<2 as Range<UInt64> {
            stage.scene.receiveInput(trackpad(10, .changed, at: time + step * 8))
        }
        _ = try stage.frame(at: ScrollStage.ms(time + 16))
        let session = try #require(owner.session)
        #expect(list.contentOffset.y == 20)
        #expect(list.interactionPhase == .dragging)
        return (stage, list, time + 16, owner, session)
    }

    private func trackpad(_ distance: Double, _ phase: ScrollPhase, at time: UInt64) -> Event {
        Event(
            type: .scrollWheel, location: Point(x: 50, y: 50),
            timestampNanoseconds: ScrollStage.ms(time), scrollDeltaY: distance,
            scrollSource: .finger, scrollPhase: phase)
    }

    private func flick(_ session: ScrollSession, _ distance: Double, from time: UInt64) {
        for step in 1...8 as ClosedRange<UInt64> {
            session.drag(x: 0, y: distance, at: ScrollStage.ms(time + step * 8))
        }
    }

    @Test func inputCanChangeAtTheSamePresentationTime() async throws {
        let (stage, _, time, _, session) = try await handedOver()
        let instant = ScrollStage.ms(time + 1)
        let scene = try stage.frame(at: instant)
        let first = try shown(scene, at: instant)
        session.drag(x: 0, y: 20, at: instant)
        // Within one frame the axes and followers must agree. Once other
        // frames displace that reading, resampling can see newer input.
        #expect(try shown(scene, at: instant).offset == first.offset)
        for step in UInt64(1)...4 { _ = try shown(scene, at: instant + step * 1_000_000) }
        let second = try shown(scene, at: instant)
        #expect(first.offset == 20 && second.offset == 40)
        #expect(try #require(second.thumb) > #require(first.thumb))
    }

    @Test func fingersMoveContentWhileTheUIIsBusy() async throws {
        let (stage, list, time, _, session) = try await handedOver()
        let scene = try stage.frame(at: ScrollStage.ms(time + 1))
        // No UI frame from here. Down, back up, and a fling past the top.
        flick(session, 20, from: time)
        let down = try shown(scene, at: ScrollStage.ms(time + 65))
        #expect(down.offset == 180)
        flick(session, -10, from: time + 70)
        let up = try shown(scene, at: ScrollStage.ms(time + 140))
        #expect(up.offset == 100)
        #expect(try #require(up.thumb) < #require(down.thumb))
        flick(session, -10, from: time + 140)
        session.lift(at: ScrollStage.ms(time + 206), isCancelled: false)
        let offsets = try (0..<30).map {
            try shown(scene, at: ScrollStage.ms(time + 210 + $0 * 10)).offset
        }
        #expect(offsets.contains { $0 < -1 })

        // The UI comes back and finds the content where the display has it.
        let caught = try stage.frame(at: ScrollStage.ms(time + 520))
        #expect(
            abs(
                try shown(caught, at: ScrollStage.ms(time + 520)).offset
                    - shown(scene, at: ScrollStage.ms(time + 520)).offset) < 0.01)
        #expect(list.interactionPhase == .decelerating)
        stage.scene.receiveInput(trackpad(0, .ended, at: time + 206))
        _ = try await stage.run(from: time + 520, to: time + 2_000)
        #expect(list.contentOffset.y == 0)
        #expect(list.interactionPhase == .idle)
    }

    @Test func contentHoldsWhereItsRowsEndAndCatchesUpWithTheFingers() async throws {
        let (stage, list, time, _, session) = try await handedOver()
        let scene = try stage.frame(at: ScrollStage.ms(time + 1))
        flick(session, 1_000, from: time)
        let held = try shown(scene, at: ScrollStage.ms(time + 70)).offset
        #expect(held < 4_000)
        #expect(stage.uiContext.movingScrollViews.count == 1)
        for _ in 0..<8 { await Task.yield() }
        #expect(stage.uiContext.frameRequestPending)
        let next = try stage.frame(at: ScrollStage.ms(time + 80))
        #expect(try shown(next, at: ScrollStage.ms(time + 80)).offset == 8_020)
        #expect(list.contentOffset.y == 8_020)
    }

    @Test func aFingerOverReadyRowsWakesNoUI() async throws {
        let (stage, _, time, _, session) = try await handedOver()
        _ = try await stage.run(from: time, to: time + 200)
        flick(session, 5, from: time + 200)
        for _ in 0..<8 { await Task.yield() }
        #expect(!stage.uiContext.frameRequestPending)
    }

    @Test func aSecondFlickDuringAStallIsOneInteraction() async throws {
        let (stage, list, time, _, session) = try await handedOver()
        var phases: [ScrollInteractionPhase] = []
        list.onInteractionPhaseChange = { [unowned list] _ in
            phases.append(list.interactionPhase)
        }
        _ = try stage.frame(at: ScrollStage.ms(time + 1))
        flick(session, 10, from: time)
        session.lift(at: ScrollStage.ms(time + 66), isCancelled: false)
        #expect(session.grab(x: 0, y: 10, at: ScrollStage.ms(time + 100)))
        flick(session, 10, from: time + 100)
        // The end of the first is old news.
        stage.scene.receiveInput(trackpad(0, .ended, at: time + 66))
        #expect(list.interactionPhase == .dragging)
        session.lift(at: ScrollStage.ms(time + 166), isCancelled: false)
        stage.scene.receiveInput(trackpad(0, .ended, at: time + 166))
        #expect(list.interactionPhase == .decelerating)
        _ = try await stage.run(from: time + 166, to: time + 4_000)
        #expect(phases == [.decelerating, .idle])
        #expect(list.contentOffset.y > 180)
    }

    @Test func whatTheApplicationDoesTakesTheGestureBack() async throws {
        for change in 0..<3 {
            let (stage, list, time, owner, session) = try await handedOver()
            _ = try stage.frame(at: ScrollStage.ms(time + 1))
            flick(session, 10, from: time)
            switch change {
            case 0: list.contentOffset = Point(x: 0, y: 500)
            case 1: list.isScrollEnabled = false
            default: list.removeFromSuperview()
            }
            #expect(owner.session == nil)
            let expected = change == 0 ? 500.0 : list.contentOffset.y
            _ = try stage.frame(at: ScrollStage.ms(time + 80))
            #expect(list.contentOffset.y == expected)
            // The gesture goes on from there only while the view scrolls.
            stage.scene.receiveInput(trackpad(10, .changed, at: time + 90))
            _ = try stage.frame(at: ScrollStage.ms(time + 96))
            #expect(list.contentOffset.y == expected + (change == 0 ? 10 : 0))
        }
    }

    @Test func anApplicationThatPicksTheRestingOffsetIsAsked() async throws {
        let (stage, list, time) = try await idleList()
        let owner = Owner()
        stage.scene.scrollGestureOwner = owner
        list.restingOffset = { _, _ in Point(x: 0, y: 300) }
        stage.scene.receiveInput(trackpad(10, .changed, at: time))
        let session = try #require(owner.session)
        _ = try stage.frame(at: ScrollStage.ms(time + 16))
        flick(session, 10, from: time)
        session.lift(at: ScrollStage.ms(time + 66), isCancelled: false)
        stage.scene.receiveInput(trackpad(0, .ended, at: time + 66))
        #expect(list.restingTarget?.y == 300)
        _ = try await stage.run(from: time + 66, to: time + 2_000)
        #expect(list.contentOffset.y == 300)
    }

    @Test func aViewAtItsLimitLetsTheOneAroundItHaveTheGesture() throws {
        var outer: ScrollView!
        var inner: ScrollView!
        let stage = try ScrollStage {
            outer = ScrollView()
            inner = ScrollView()
            outer.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 4000)
            inner.frame = Rect(x: 0, y: 0, width: 200, height: 150)
            let rows = View()
            rows.frame = Rect(x: 0, y: 0, width: 200, height: 600)
            inner.documentView = rows
            document.addSubview(inner)
            outer.documentView = document
            return outer
        }
        let owner = Owner()
        stage.scene.scrollGestureOwner = owner
        _ = try stage.frame(at: ScrollStage.ms(0))
        inner.contentOffset = inner.maximumOffset
        _ = try stage.frame(at: ScrollStage.ms(16))
        stage.scene.receiveInput(trackpad(10, .changed, at: 20))
        _ = try stage.frame(at: ScrollStage.ms(32))
        let session = try #require(owner.session)
        // The rest of the gesture is the outer view's, whichever way it goes.
        session.drag(x: 0, y: 30, at: ScrollStage.ms(40))
        #expect(outer.contentOffset.y == 40)
        session.drag(x: 0, y: -20, at: ScrollStage.ms(48))
        #expect(outer.contentOffset.y == 20)
        #expect(inner.contentOffset == inner.maximumOffset)
        #expect(inner.interactionPhase == .idle)
    }

    @Test func aFingerIsHandedOverAndASecondOneTakesItBack() async throws {
        let (stage, list, time) = try await idleList()
        let owner = Owner()
        stage.scene.scrollGestureOwner = owner
        func touch(_ type: EventType, _ y: Double, _ finger: UInt64, at after: UInt64) {
            stage.scene.receiveInput(
                Event(
                    type: type, location: Point(x: 50, y: y),
                    timestampNanoseconds: ScrollStage.ms(time + after),
                    sequenceID: InputSequenceID(rawValue: finger), pointerTool: .finger))
        }
        touch(.touchDown, 180, 7, at: 0)
        touch(.touchMoved, 160, 7, at: 8)
        touch(.touchMoved, 150, 7, at: 16)
        _ = try stage.frame(at: ScrollStage.ms(time + 24))
        let session = try #require(owner.session)
        let start = list.contentOffset.y
        // The finger moves up another 40 points without the UI.
        session.drag(x: 0, y: 40, at: ScrollStage.ms(time + 32))
        #expect(list.contentOffset.y == start + 40)
        owner.session = nil
        touch(.touchDown, 100, 8, at: 40)
        // Then 10 more that the UI sees, shared between two fingers.
        touch(.touchMoved, 100, 7, at: 48)
        _ = try stage.frame(at: ScrollStage.ms(time + 56))
        #expect(list.contentOffset.y == start + 45)
        #expect(list.interactionPhase == .dragging)
    }

    // MARK: - The UI asleep

    /// 1,000 rows of 20 points in a view of 200, prepared all around.
    private func idleList() async throws -> (ScrollStage, ListView, UInt64) {
        var list: ListView!
        let stage = try ScrollStage {
            list = ListView()
            list.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            list.rowHeight = 20
            let context = list.uiContext
            list.makeRow = { context.construct { View() } }
            list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<1000)))
            return list
        }
        _ = try stage.frame(at: ScrollStage.ms(0))
        _ = try await stage.run(from: 0, to: 320)
        #expect(!stage.uiContext.frameRequestPending)
        return (stage, list, 320)
    }

    @Test func aGlideOverPreparedRowsRunsNoUIFrame() async throws {
        let (stage, list, time) = try await idleList()
        // Within what lies ready below, so nothing needs preparing on the way.
        list.setContentOffset(Point(x: 0, y: 60), animated: true)
        let frames = try await stage.run(from: time, to: time + 700)
        // One begins it, a few prepare as much below the new place, and one
        // ends it and fades the indicator out.
        let quiet = try await stage.run(from: time + 700, to: time + 1_500)
        #expect(quiet == 0)
        #expect(frames < 30, "\(frames) frames for 700 ms")
        #expect(list.contentOffset.y == 60)
        #expect(list.interactionPhase == .idle)
    }

    @Test func aLongGlideWakesTheUIOnlyToPrepareRows() async throws {
        var scroll: ScrollView!
        let stage = try ScrollStage {
            scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 40_000)
            scroll.documentView = document
            return scroll
        }
        _ = try stage.frame(at: ScrollStage.ms(0))
        fling(scroll, from: 0)
        #expect(scroll.interactionPhase == .decelerating)
        let began = try await stage.run(from: 32, to: 64)
        #expect(began == 1)
        #expect(stage.uiContext.scheduledFrame != nil)
        // The whole document exists, so only the end is worth waking for.
        #expect(try await stage.run(from: 64, to: 500) == 0)
        #expect(scroll.interactionPhase == .decelerating)
        // Asking says where the display has it.
        let shown = scroll.contentOffset.y
        #expect(shown > 200)
        var time: UInt64 = 500
        while scroll.interactionPhase != .idle, time < 5_000 {
            _ = try await stage.run(from: time, to: time + 16)
            time += 16
        }
        #expect(scroll.interactionPhase == .idle)
        #expect(scroll.contentOffset.y > shown)
    }

    @Test func anObservedGlideIsReportedEachFrameAndWhereItEnds() async throws {
        let (stage, list, time) = try await idleList()
        var offsets: [Double] = []
        list.onScroll = { offsets.append($0.y) }
        list.setContentOffset(Point(x: 0, y: 60), animated: true)
        let frames = try await stage.run(from: time, to: time + 700)
        #expect(offsets.count > 15 && offsets.count <= frames)
        #expect(offsets == offsets.sorted())
        #expect(offsets.last == 60)
    }

    @Test func aClickDuringAStallHitsTheRowOnScreen() async throws {
        let (stage, list, time) = try await idleList()
        list.setContentOffset(Point(x: 0, y: 400), animated: true)
        let begun = try stage.frame(at: ScrollStage.ms(time + 16))
        // No UI frame since, and the click is told when it happened.
        let then = ScrollStage.ms(time + 200)
        let offset = try shown(begun, at: then).offset
        #expect(offset > 100)
        _ = stage.scene.dispatchEvent(
            Event(
                type: .pointerDown, location: Point(x: 50, y: 30), timestampNanoseconds: then,
                button: .left))
        #expect(list.selectedItemIDs == [CollectionItemID(Int((offset + 30) / 20))])
        // The display shows whole pixels.
        #expect(abs(Float(list.contentOffset.y) - offset) <= 0.5)
    }

    @Test func aGlideThatRanOutOfRowsGoesOnFromWhereItHeld() async throws {
        let (stage, list, time) = try await idleList()
        list.setContentOffset(Point(x: 0, y: 8_000), animated: true)
        let begun = try stage.frame(at: ScrollStage.ms(time + 16))
        let held = try shown(begun, at: ScrollStage.ms(time + 300)).offset
        #expect(try shown(begun, at: ScrollStage.ms(time + 280)).offset == held)
        #expect(held < 2_000)

        // One frame's movement on from there, not where it would have been.
        let resumed = try stage.frame(at: ScrollStage.ms(time + 300))
        let first = try shown(resumed, at: ScrollStage.ms(time + 300)).offset
        #expect(first > held)
        #expect(first < held + 8_000 * 0.19 * 1.2)
        _ = try await stage.run(from: time + 300, to: time + 2_000)
        #expect(list.contentOffset.y == 8_000)
        #expect(list.interactionPhase == .idle)
    }

    @Test func whatInterruptsAStalledGlideLeavesOneOffset() async throws {
        for interruption in 0..<4 {
            let (stage, list, time) = try await idleList()
            let end = interruption == 1 ? 19_800.0 : 400.0
            list.setContentOffset(Point(x: 0, y: 400), animated: true)
            _ = try stage.frame(at: ScrollStage.ms(time + 16))
            stage.clock.advance(to: UIClock.Instant(rawValue: ScrollStage.ms(time + 150)))
            switch interruption {
            case 0: list.contentOffset = Point(x: 0, y: 40)
            case 1: list.setContentOffset(Point(x: 0, y: end), animated: false)
            case 2: list.frame.size.height = 160
            default: list.removeFromSuperview()
            }
            _ = try stage.frame(at: ScrollStage.ms(time + 160))
            _ = try await stage.run(from: time + 160, to: time + 1_360)
            let last = time + 1_376
            let scene = try stage.frame(at: ScrollStage.ms(last))
            #expect(list.interactionPhase == .idle)
            if interruption == 3 { continue }
            #expect(list.contentOffset.y == (interruption == 0 ? 40 : end))
            for later in [0, 200] as [UInt64] {
                #expect(
                    try shown(scene, at: ScrollStage.ms(last + later)).offset
                        == Float(list.contentOffset.y))
            }
        }
    }

    /// Four samples of a trackpad flick, and the fingers lifting.
    private func fling(_ scroll: ScrollView, from time: UInt64) {
        for step in 1...4 as ClosedRange<UInt64> {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(time + step * 8),
                    scrollDeltaY: 30, scrollSource: .finger,
                    scrollPhase: step == 1 ? .began : .changed))
        }
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(time + 33),
                scrollPhase: .ended))
    }
}
