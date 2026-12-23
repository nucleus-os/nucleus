import NucleusGeometry
@testable import RenderModel
import Testing

@testable import NucleusUI

/// A scroll in motion belongs to the renderer once a UI frame has published
/// it: while the UI is busy the content and its indicator keep moving, no
/// further than what the UI has prepared.
@MainActor
@Suite struct ScrollMotionTests {
    /// The offset of the scrolled layer, and where the moving thumb lies.
    private func shown(_ scene: RenderSnapshot, at time: UInt64) throws -> (
        offset: Float, thumb: Float?
    ) {
        let sample = scene.samplingAnimations(at: time) ?? scene
        let layers = sample.tree.layers.keys.compactMap { sample.tree.get($0) }
        let offset = layers.map { $0.effectiveScrollOffset().y }.max() ?? 0
        let thumb = layers.first { layer in
            layer.animations.contains { $0.keyPath == .positionY }
        }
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
            if let thumb = now.thumb {
                #expect(thumb >= lastThumb)
                lastThumb = thumb
            }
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
        #expect(abs(Float(list.contentOffset.y) - offset) < 0.1)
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
