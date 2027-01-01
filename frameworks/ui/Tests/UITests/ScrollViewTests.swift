import UITestSupport
import Testing

@testable import BitmeadowUI

extension ScrollView {
    /// Drag the content without a scene, as the scene delivers it to the
    /// scroll view's pan.
    fileprivate func press(_ event: Event) {
        panGestureRecognizer.handleEvent(event)
        if event.endsPress { panGestureRecognizer.finishGesture() }
    }
}

/// Scrolling, on the bounds-origin model. The scroll position *is* the clip
/// view's bounds origin; nothing else moves.
@MainActor
@Suite(.uiContext) struct ScrollViewTests {
    private func makeScrollView(
        viewport: Size = Size(width: 100, height: 100),
        content: Size = Size(width: 100, height: 400)
    ) -> ScrollView {
        let visualContext = Application.makeInMemoryVisualContext()
        return Application.withContexts(
            uiContext: UIContext(
                services: .inMemory(),
                runtimeHost: visualContext.runtimeHost),
            visualContext: visualContext
        ) {
            let scroll = ScrollView()
            scroll.frame = Rect(origin: .zero, size: viewport)
            let document = View()
            document.frame = Rect(origin: .zero, size: content)
            scroll.documentView = document
            scroll.layoutIfNeeded()
            return scroll
        }
    }

    // MARK: - The position

    /// The scroll position is the clip view's bounds origin, not a separate
    /// field kept in step with one.
    @Test func theOffsetIsTheClipViewsBoundsOrigin() {
        let scroll = makeScrollView()
        scroll.contentOffset = Point(x: 0, y: 50)
        #expect(scroll.clipView.boundsOrigin == Point(x: 0, y: 50))
    }

    /// The document does not move. That is the whole reason the offset lives on
    /// the clip view rather than in the children's frames.
    @Test func scrollingDoesNotMoveTheDocument() {
        let scroll = makeScrollView()
        let document = scroll.documentView!
        let before = document.frame

        scroll.contentOffset = Point(x: 0, y: 120)
        #expect(document.frame == before)
    }

    @Test func theRangeIsContentMinusViewport() {
        let scroll = makeScrollView(
            viewport: Size(width: 100, height: 100),
            content: Size(width: 100, height: 400))
        #expect(scroll.maximumOffset == Point(x: 0, y: 300))
    }

    @Test func contentThatFitsDoesNotScroll() {
        let scroll = makeScrollView(
            viewport: Size(width: 100, height: 100),
            content: Size(width: 100, height: 40))
        #expect(scroll.maximumOffset == Point(x: 0, y: 0))

        scroll.contentOffset = Point(x: 0, y: 50)
        #expect(scroll.contentOffset == .zero, "clamped to nothing")
    }

    @Test func theOffsetIsClampedBothWays() {
        let scroll = makeScrollView()
        scroll.contentOffset = Point(x: 0, y: 5000)
        #expect(scroll.contentOffset.y == 300)

        scroll.contentOffset = Point(x: 0, y: -80)
        #expect(scroll.contentOffset.y == 0)
    }

    /// A document that shrinks while scrolled to its end would otherwise leave
    /// the view showing empty space past the content, with no way back.
    @Test func shrinkingTheDocumentPullsTheOffsetBack() {
        let scroll = makeScrollView()
        scroll.contentOffset = Point(x: 0, y: 300)

        scroll.documentView!.frame = Rect(x: 0, y: 0, width: 100, height: 150)
        scroll.clampScrollPosition()
        #expect(scroll.contentOffset.y == 50, "150 content - 100 viewport")
    }

    @Test func scrollingNotifiesOnlyWhenItMoves() {
        let scroll = makeScrollView()
        var positions: [Point] = []
        scroll.onScroll = { positions.append($0) }

        scroll.contentOffset = Point(x: 0, y: 50)
        scroll.contentOffset = Point(x: 0, y: 50)
        #expect(positions.count == 1, "an identical assignment is not a scroll")

        scroll.contentOffset = Point(x: 0, y: 5000)
        #expect(positions.count == 2)
        #expect(positions.last?.y == 300, "the clamped value is reported")
    }

    // MARK: - The wheel

    /// A discrete wheel reports notches, so the distance a line covers is the
    /// scroll view's to decide.
    @Test func aDiscreteWheelScrollsByLines() {
        let scroll = makeScrollView()
        scroll.lineScrollDistance = 40

        scroll.dispatchEvent(
            Event(
                type: .scrollWheel, location: Point(x: 10, y: 10), scrollDeltaY: 2))
        #expect(scroll.contentOffset.y == 80)
    }

    /// A trackpad already reports a distance, and must not be multiplied again.
    @Test func aPreciseDeviceScrollsByItsOwnDelta() {
        let scroll = makeScrollView()
        scroll.dispatchEvent(
            Event(
                type: .scrollWheel, location: Point(x: 10, y: 10),
                scrollDeltaY: 17, scrollSource: .finger))
        #expect(scroll.contentOffset.y == 17)
    }

    @Test func pixelWheelCanReverseAfterRepeatedOutwardEventsAtEitherEdge() {
        let scroll = makeScrollView()
        func wheel(_ delta: Double) -> EventHandling {
            scroll.handleEvent(
                Event(type: .scrollWheel, scrollDeltaY: delta, scrollSource: .continuous))
        }
        #expect(wheel(400) == .handled)
        #expect(scroll.contentOffset.y == 300)
        #expect(wheel(12) == .notHandled)
        #expect(wheel(12) == .notHandled)
        #expect(wheel(-17.5) == .handled)
        #expect(scroll.contentOffset.y == 282.5)
        #expect(wheel(-400) == .handled)
        #expect(wheel(-12) == .notHandled)
        #expect(wheel(-12) == .notHandled)
        #expect(wheel(26) == .handled)
        #expect(scroll.contentOffset.y == 26)
        #expect(scroll.interactionPhase == .idle)
    }

    /// A scroll that cannot move is unhandled, so a nested scroll view at its
    /// end passes the wheel to its parent rather than swallowing it.
    @Test func aScrollAtTheEndIsUnhandled() {
        let scroll = makeScrollView()
        scroll.contentOffset = Point(x: 0, y: 300)

        let handled = scroll.dispatchEvent(
            Event(
                type: .scrollWheel, location: Point(x: 10, y: 10), scrollDeltaY: 5))
        #expect(handled == .notHandled)

        let backwards = scroll.dispatchEvent(
            Event(
                type: .scrollWheel, location: Point(x: 10, y: 10), scrollDeltaY: -5))
        #expect(backwards == .handled)
    }

    // MARK: - scrollToVisible

    /// The minimum distance, not a recentring: a scroll that recentred on every
    /// step would move content the reader is looking at.
    @Test func scrollToVisibleMovesTheMinimum() {
        let scroll = makeScrollView()

        // Below the viewport: its bottom edge comes to the viewport's bottom.
        #expect(scroll.scrollToVisible(Rect(x: 0, y: 180, width: 100, height: 20)))
        #expect(scroll.contentOffset.y == 100)

        // Already visible: nothing moves.
        #expect(!scroll.scrollToVisible(Rect(x: 0, y: 120, width: 100, height: 20)))
        #expect(scroll.contentOffset.y == 100)

        // Above: its top edge comes to the viewport's top.
        #expect(scroll.scrollToVisible(Rect(x: 0, y: 40, width: 100, height: 20)))
        #expect(scroll.contentOffset.y == 40)
    }

    // MARK: - Indicators

    /// Asserted on the computed rect rather than the recording: a path command
    /// carries its geometry in the payload blob.
    @Test func theIndicatorTracksTheOffset() throws {
        let scroll = makeScrollView()

        let atTop = try #require(scroll.verticalIndicatorRect())
        scroll.contentOffset = Point(x: 0, y: 300)
        let atBottom = try #require(scroll.verticalIndicatorRect())

        #expect(atBottom.origin.y > atTop.origin.y)
        #expect(atBottom.size.height == atTop.size.height, "the thumb keeps its size")
        #expect(atTop.origin.y >= 0)
        #expect(atBottom.origin.y + atBottom.size.height <= 100)
    }

    /// Nothing to scroll, nothing to indicate.
    @Test func thereIsNoIndicatorWhenTheContentFits() {
        let scroll = makeScrollView(
            viewport: Size(width: 100, height: 100),
            content: Size(width: 100, height: 50))
        #expect(scroll.verticalIndicatorRect() == nil)
    }

    /// A longer document gets a shorter thumb, which is what makes the thumb
    /// a length indicator rather than decoration.
    @Test func theThumbShrinksAsTheDocumentGrows() throws {
        let shortDoc = makeScrollView(content: Size(width: 100, height: 200))
        let longDoc = makeScrollView(content: Size(width: 100, height: 2000))

        let short = try #require(shortDoc.verticalIndicatorRect())
        let long = try #require(longDoc.verticalIndicatorRect())
        #expect(long.size.height < short.size.height)
    }

    @Test func horizontalIndicatorsAreOptIn() {
        let scroll = makeScrollView(
            viewport: Size(width: 100, height: 100),
            content: Size(width: 400, height: 400))
        #expect(scroll.horizontalIndicatorRect() == nil, "vertical only by default")

        scroll.indicators = .both
        #expect(scroll.horizontalIndicatorRect() != nil)
    }

    @Test func continuousScrollStartsAndSamplesKineticMotionAtFrameTime() {
        let scroll = makeScrollView(content: Size(width: 100, height: 2_000))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 100_000_000,
                scrollDeltaY: 10,
                scrollSource: .finger))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 200_000_000,
                scrollDeltaY: 20,
                scrollSource: .finger))
        let atLift = scroll.contentOffset.y

        #expect(
            scroll.handleEvent(
                Event(
                    type: .scrollWheel,
                    timestampNanoseconds: 200_000_000,
                    scrollSource: .finger,
                    scrollPhase: .ended)) == .handled)
        #expect(scroll.interactionPhase == .decelerating)

        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 200_000_000))
        #expect(abs(scroll.contentOffset.y - atLift) < 0.001)
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 1_200_000_000))
        #expect(scroll.contentOffset.y > atLift)
        #expect(scroll.interactionPhase == .idle)
    }

    @Test func reducedMotionSuppressesKineticScrolling() {
        let scroll = makeScrollView()
        let oldEnvironment = scroll.uiContext.environment
        scroll.uiContext.updateEnvironment(
            oldEnvironment.replacing(reducesMotion: true))
        defer { scroll.uiContext.updateEnvironment(oldEnvironment) }

        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 100_000_000,
                scrollDeltaY: 10,
                scrollSource: .finger))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 200_000_000,
                scrollDeltaY: 20,
                scrollSource: .finger))
        let atLift = scroll.contentOffset
        #expect(
            scroll.handleEvent(
                Event(
                    type: .scrollWheel,
                    timestampNanoseconds: 200_000_000,
                    scrollSource: .finger,
                    scrollPhase: .ended)) == .notHandled)
        #expect(scroll.contentOffset == atLift)
        #expect(scroll.interactionPhase == .idle)
    }

    /// A frame that comes late hands the view a whole flick as one event.
    @Test func aFlickMergedIntoOneEventFlingsAsFastAsItsSamples() throws {
        let samples = [4.0, 10, 20, 24].enumerated().map { index, delta in
            Event(
                type: .scrollWheel, timestampNanoseconds: UInt64(index + 1) * 8_000_000,
                scrollDeltaY: delta, scrollSource: .finger, scrollPhase: .changed)
        }
        let ended = Event(
            type: .scrollWheel, timestampNanoseconds: 32_000_000, scrollSource: .finger,
            scrollPhase: .ended)
        let apart = makeScrollView(content: Size(width: 100, height: 20_000))
        for sample in samples { _ = apart.handleEvent(sample) }
        let merged = makeScrollView(content: Size(width: 100, height: 20_000))
        _ = merged.handleEvent(
            try samples.dropFirst().reduce(samples[0]) { try #require($0.coalescing($1)) })

        #expect(merged.contentOffset == apart.contentOffset)
        #expect(apart.scrollVelocity.y > 1_000)
        #expect(abs(merged.scrollVelocity.y - apart.scrollVelocity.y) < 0.001)
        _ = merged.handleEvent(ended)
        #expect(merged.interactionPhase == .decelerating)
    }

    @Test func aNewInteractionCancelsKineticScrolling() {
        let scroll = makeScrollView(content: Size(width: 100, height: 2_000))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 100_000_000,
                scrollDeltaY: 10,
                scrollSource: .finger))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 200_000_000,
                scrollDeltaY: 20,
                scrollSource: .finger))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 200_000_000,
                scrollSource: .finger,
                scrollPhase: .ended))
        #expect(scroll.interactionPhase == .decelerating)

        scroll.press(
            Event(
                type: .touchDown,
                location: Point(x: 20, y: 20),
                timestampNanoseconds: 210_000_000))
        #expect(scroll.interactionPhase == .dragging)
        #expect(scroll.scrollVelocity == .zero)
    }

    /// The platform says when momentum starts and ends. The glide between is
    /// the scroll view's own, so that it goes on while the UI is busy.
    @Test func platformMomentumStartsAndEndsTheGlide() {
        let scroll = makeScrollView(content: Size(width: 100, height: 20_000))
        func send(
            _ delta: Double, _ phase: ScrollPhase, momentum: ScrollPhase = .none, at time: UInt64
        ) {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: time * 1_000_000,
                    scrollDeltaY: delta, scrollSource: .finger, scrollPhase: phase,
                    scrollMomentumPhase: momentum, deliversScrollMomentum: true))
        }
        frame(scroll, at: 1_000)
        for step in 0..<5 as Range<UInt64> {
            send(20, step == 0 ? .began : .changed, at: 1_000 + step * 8)
        }
        send(0, .ended, at: 1_040)
        // Lifting the fingers starts nothing by itself.
        #expect(scroll.interactionPhase == .idle)
        frame(scroll, at: 1_048)
        #expect(scroll.contentOffset.y == 100)

        send(500, .none, momentum: .began, at: 1_050)
        #expect(scroll.interactionPhase == .decelerating)
        // The platform's distances are not added to the glide.
        send(500, .none, momentum: .changed, at: 1_060)
        frame(scroll, at: 1_100)
        let shown = scroll.contentOffset.y
        #expect(shown > 100 && shown < 500)
        frame(scroll, at: 1_116)
        #expect(scroll.contentOffset.y > shown)

        // Fingers on the trackpad again.
        send(0, .none, momentum: .ended, at: 1_116)
        #expect(scroll.interactionPhase == .idle)
        let stopped = scroll.contentOffset.y
        frame(scroll, at: 1_300)
        #expect(scroll.contentOffset.y == stopped)
    }

    @Test func momentumAtTheEndStaysWithTheScrollView() {
        let scroll = makeScrollView()
        scroll.contentOffset = scroll.maximumOffset
        #expect(
            scroll.handleEvent(
                Event(
                    type: .scrollWheel,
                    scrollDeltaY: 40,
                    scrollSource: .finger,
                    scrollMomentumPhase: .changed,
                    deliversScrollMomentum: true)) == .handled)
        #expect(scroll.contentOffset == scroll.maximumOffset)
    }

    @Test func fingersRestingOnTheTrackpadStopAFling() {
        let scroll = makeScrollView(content: Size(width: 100, height: 2_000))
        for (time, delta) in [(100_000_000, 10.0), (200_000_000, 20.0)] {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: UInt64(time),
                    scrollDeltaY: delta, scrollSource: .finger))
        }
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: 200_000_000,
                scrollSource: .finger, scrollPhase: .ended))
        #expect(scroll.interactionPhase == .decelerating)
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 300_000_000))
        let touched = scroll.contentOffset.y

        // The resting touch passes on, so an ancestor gliding stops too.
        #expect(
            scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: 300_000_000,
                    scrollSource: .finger, scrollPhase: .mayBegin)) == .notHandled)
        #expect(scroll.interactionPhase == .idle)
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 1_300_000_000))
        #expect(scroll.contentOffset.y == touched)
    }

    @Test func aCancelledGestureDoesNotFling() {
        let scroll = makeScrollView(content: Size(width: 100, height: 2_000))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 100_000_000,
                scrollDeltaY: 10,
                scrollSource: .finger))
        _ = scroll.handleEvent(
            Event(
                type: .scrollWheel,
                timestampNanoseconds: 200_000_000,
                scrollDeltaY: 20,
                scrollSource: .finger))
        #expect(
            scroll.handleEvent(
                Event(
                    type: .scrollWheel,
                    timestampNanoseconds: 200_000_000,
                    scrollSource: .finger,
                    scrollPhase: .cancelled)) == .notHandled)
        #expect(scroll.interactionPhase == .idle)
        #expect(scroll.scrollVelocity == .zero)
    }

    @Test func touchDraggingScrollsOppositeTheFinger() {
        let scroll = makeScrollView()
        scroll.contentOffset.y = 100
        scroll.press(
            Event(
                type: .touchDown,
                location: Point(x: 20, y: 50),
                timestampNanoseconds: 100_000_000))
        scroll.press(
            Event(
                type: .touchMoved,
                location: Point(x: 20, y: 35),
                timestampNanoseconds: 200_000_000))
        #expect(scroll.contentOffset.y == 100, "what began the scroll is not made up for")
        scroll.press(
            Event(
                type: .touchMoved,
                location: Point(x: 20, y: 15),
                timestampNanoseconds: 216_000_000))
        #expect(scroll.contentOffset.y == 120)
    }

    @Test func retainedIndicatorSupportsThumbDragAndTrackPaging() {
        let scroll = makeScrollView()
        scroll.indicatorVisibilityPolicy = .always
        scroll.layoutIfNeeded()
        let thumb = scroll.verticalScrollIndicator.thumbRect
        let start = Point(
            x: thumb.origin.x + thumb.size.width / 2,
            y: thumb.origin.y + thumb.size.height / 2)
        #expect(
            scroll.hitTest(scroll.verticalScrollIndicator.convert(start, to: scroll))
                === scroll.verticalScrollIndicator)
        _ = scroll.verticalScrollIndicator.handleEvent(
            Event(
                type: .pointerDown, location: start))
        _ = scroll.verticalScrollIndicator.handleEvent(
            Event(
                type: .pointerDragged,
                location: Point(x: start.x, y: 90)))
        _ = scroll.verticalScrollIndicator.handleEvent(
            Event(
                type: .pointerUp,
                location: Point(x: start.x, y: 90)))
        #expect(scroll.contentOffset.y > 0)

        scroll.contentOffset = .zero
        let belowThumb = Point(
            x: start.x,
            y: thumb.origin.y + thumb.size.height + 10)
        _ = scroll.verticalScrollIndicator.handleEvent(
            Event(
                type: .pointerDown, location: belowThumb))
        #expect(scroll.contentOffset.y == 90)
    }

    @Test func scrollingDoesNotInvalidateDocumentPaint() {
        let scroll = makeScrollView()
        scroll.displayIfNeeded()
        let document = scroll.documentView!
        #expect(!document.needsDisplay)

        scroll.contentOffset.y = 40
        #expect(!document.needsDisplay)
        #expect(!scroll.clipView.needsDisplay)
    }

    // MARK: - Insets, phases, resting offsets, and programmatic moves

    @Test func contentInsetsExtendTheRangeBothWays() {
        let scroll = makeScrollView()
        scroll.contentInsets = EdgeInsets(top: 20, bottom: 30)
        #expect(scroll.minimumOffset == Point(x: 0, y: -20))
        #expect(scroll.maximumOffset == Point(x: 0, y: 330))

        scroll.contentOffset = Point(x: 0, y: -500)
        #expect(scroll.contentOffset.y == -20)
        scroll.contentOffset = Point(x: 0, y: 500)
        #expect(scroll.contentOffset.y == 330)
    }

    @Test func disablingScrollingStopsUserInputButNotProgrammaticMoves() {
        let scroll = makeScrollView()
        scroll.isScrollEnabled = false
        #expect(
            scroll.handleEvent(
                Event(type: .scrollWheel, scrollDeltaY: 30, scrollSource: .finger))
                == .notHandled)
        #expect(scroll.contentOffset == .zero)

        scroll.setContentOffset(Point(x: 0, y: 120), animated: false)
        #expect(scroll.contentOffset.y == 120)
    }

    @Test func removingTheDocumentEndsAMotion() throws {
        let scroll = makeScrollView()
        scroll.setContentOffset(Point(x: 0, y: 200), animated: true)
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 0))
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 50_000_000))
        let shown = scroll.contentOffset.y
        #expect(shown > 0 && shown < 200)
        scroll.documentView = nil
        #expect(scroll.interactionPhase == .idle)
        #expect(scroll.contentOffset == .zero)
        #expect(scroll.uiContext.movingScrollViews.isEmpty)
    }

    // MARK: - Past the edges

    private func finger(
        _ scroll: ScrollView, _ type: EventType, y: Double, at milliseconds: UInt64
    ) {
        scroll.press(
            Event(
                type: type, location: Point(x: 50, y: y),
                timestampNanoseconds: milliseconds * 1_000_000))
    }

    private func trackpad(
        _ scroll: ScrollView, _ delta: Double, _ phase: ScrollPhase, at milliseconds: UInt64
    ) -> EventHandling {
        scroll.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: milliseconds * 1_000_000,
                scrollDeltaY: delta, scrollSource: .finger, scrollPhase: phase))
    }

    private func frame(_ scroll: ScrollView, at milliseconds: UInt64) {
        _ = scroll.uiContext.advanceFrame(
            FrameTime(targetPresentationNanoseconds: milliseconds * 1_000_000))
    }

    @Test func aFingerPullsContentPastItsEdgeAndItReturns() {
        let scroll = makeScrollView()
        var reported: [Double] = []
        scroll.onScroll = { [unowned scroll] _ in reported.append(scroll.overscroll.y) }
        finger(scroll, .touchDown, y: 10, at: 1_000)
        finger(scroll, .touchMoved, y: 21, at: 1_016)
        #expect(scroll.overscroll == .zero)
        finger(scroll, .touchMoved, y: 61, at: 1_032)
        // 40 points of finger, by UIScrollView's rule for a 100 point view.
        #expect(abs(scroll.contentOffset.y + 100 * (1 - 1 / (0.55 * 40 / 100 + 1))) < 0.001)
        #expect(scroll.overscroll.y == scroll.contentOffset.y)

        finger(scroll, .touchUp, y: 61, at: 1_300)
        #expect(scroll.interactionPhase == .decelerating)
        #expect(scroll.restingTarget == .zero)
        frame(scroll, at: 1_350)
        #expect(scroll.overscroll.y < 0)
        frame(scroll, at: 3_000)
        #expect(scroll.contentOffset == .zero)
        #expect(scroll.interactionPhase == .idle)
        #expect(reported.first! < 0 && reported.last == 0)
    }

    @Test func aWheelNeverLeavesTheEdges() {
        let scroll = makeScrollView()
        #expect(
            scroll.handleEvent(Event(type: .scrollWheel, scrollDeltaY: -3)) == .notHandled)
        #expect(scroll.contentOffset == .zero)
    }

    @Test func elasticityDecidesWhetherContentLeavesItsEdges() {
        let rigid = makeScrollView()
        rigid.verticalScrollElasticity = .never
        _ = trackpad(rigid, -40, .changed, at: 1_000)
        #expect(rigid.contentOffset == .zero)

        let short = makeScrollView(content: Size(width: 100, height: 40))
        #expect(trackpad(short, -40, .changed, at: 1_000) == .notHandled)
        #expect(short.contentOffset == .zero)
        _ = trackpad(short, 0, .ended, at: 1_010)
        short.verticalScrollElasticity = .always
        #expect(trackpad(short, -40, .changed, at: 1_100) == .handled)
        #expect(short.overscroll.y < 0)
        #expect(short.overscroll.x == 0)
    }

    @Test func disablingScrollingPutsPulledContentBack() {
        let scroll = makeScrollView()
        _ = trackpad(scroll, -100, .changed, at: 1_000)
        #expect(scroll.overscroll.y < 0)
        scroll.isScrollEnabled = false
        #expect(scroll.contentOffset == .zero)
        #expect(scroll.interactionPhase == .idle)
    }

    @Test func layoutLeavesPulledContentWhereItIs() {
        let scroll = makeScrollView()
        _ = trackpad(scroll, -100, .changed, at: 1_000)
        let pulled = scroll.contentOffset.y
        scroll.documentView?.frame.size.height = 600
        scroll.setNeedsLayout()
        scroll.layoutIfNeeded()
        #expect(abs(scroll.contentOffset.y - pulled) < 0.001)
    }

    @Test func aReleaseWithReducedMotionIsBackAtOnce() {
        let scroll = makeScrollView()
        let environment = scroll.uiContext.environment
        scroll.uiContext.updateEnvironment(environment.replacing(reducesMotion: true))
        defer { scroll.uiContext.updateEnvironment(environment) }
        _ = trackpad(scroll, -100, .changed, at: 1_000)
        #expect(scroll.overscroll.y < 0)
        _ = trackpad(scroll, 0, .ended, at: 1_010)
        #expect(scroll.contentOffset == .zero)
        #expect(scroll.interactionPhase == .idle)
    }

    @Test func platformMomentumBouncesFromAnEdge() {
        let scroll = makeScrollView(content: Size(width: 100, height: 2_000))
        scroll.contentOffset.y = 40
        func momentum(_ delta: Double, _ phase: ScrollPhase, at time: UInt64) {
            _ = scroll.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: time * 1_000_000,
                    scrollDeltaY: delta, scrollSource: .finger, scrollMomentumPhase: phase,
                    deliversScrollMomentum: true))
        }
        momentum(-16, .began, at: 1_000)
        momentum(-16, .changed, at: 1_008)
        momentum(-16, .changed, at: 1_016)
        #expect(scroll.contentOffset.y == 0)
        frame(scroll, at: 1_050)
        let out = scroll.overscroll.y
        #expect(out < -5)
        // The rest of the platform's momentum changes nothing about it.
        momentum(-16, .changed, at: 1_052)
        #expect(scroll.overscroll.y == out)
        momentum(0, .ended, at: 1_060)
        frame(scroll, at: 3_000)
        #expect(scroll.contentOffset == .zero)
        #expect(scroll.interactionPhase == .idle)
    }

    /// A gesture belongs to one scroll view from its first movement on.
    @Test func aGestureAtTheEndOfAnInnerViewScrollsTheOuterOne() {
        let outer = ScrollView()
        outer.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        let document = View()
        document.frame = Rect(x: 0, y: 0, width: 100, height: 400)
        let inner = ScrollView()
        inner.frame = Rect(x: 0, y: 0, width: 100, height: 80)
        let content = View()
        content.frame = Rect(x: 0, y: 0, width: 100, height: 200)
        inner.documentView = content
        document.addSubview(inner)
        outer.documentView = document
        outer.layoutIfNeeded()
        inner.layoutIfNeeded()

        inner.contentOffset = inner.maximumOffset
        #expect(trackpad(inner, 10, .began, at: 1_000) == .notHandled)
        #expect(trackpad(inner, -5, .changed, at: 1_008) == .notHandled, "the same gesture")
        #expect(inner.contentOffset == inner.maximumOffset)

        // The outer view cannot go up either, so the inner one stretches.
        inner.contentOffset = .zero
        #expect(trackpad(inner, -10, .began, at: 2_000) == .handled)
        #expect(inner.overscroll.y < 0)
    }

    @Test func aMotionAfterAnIdleTimeStartsFromItsFirstFrame() {
        let scroll = makeScrollView()
        frame(scroll, at: 1_000)
        scroll.setContentOffset(Point(x: 0, y: 200), animated: true)
        frame(scroll, at: 9_000)
        #expect(scroll.contentOffset.y == 0)
        frame(scroll, at: 9_050)
        #expect(scroll.contentOffset.y > 0 && scroll.contentOffset.y < 200)
    }

    @Test func aReleaseGoesOnFromTheLastFrameWithoutALeap() {
        let scroll = makeScrollView(content: Size(width: 100, height: 20_000))
        // Frames reach the screen 30 ms after the fingers they show.
        for step in 0..<8 as Range<UInt64> {
            _ = trackpad(scroll, 24, .changed, at: 1_000 + step * 8)
            frame(scroll, at: 1_030 + step * 8)
        }
        let before = scroll.contentOffset.y
        _ = trackpad(scroll, 0, .ended, at: 1_057)
        frame(scroll, at: 1_094)
        let moved = scroll.contentOffset.y - before
        #expect(moved > 15 && moved < 25, "one frame's worth, as before the lift")
    }

    @Test func movingTheContentEndsAGlide() {
        let scroll = makeScrollView(content: Size(width: 100, height: 20_000))
        for step in 0..<5 as Range<UInt64> {
            _ = trackpad(scroll, 24, .changed, at: 1_000 + step * 8)
        }
        _ = trackpad(scroll, 0, .ended, at: 1_033)
        #expect(scroll.interactionPhase == .decelerating)
        scroll.contentOffset = Point(x: 0, y: 5_000)
        #expect(scroll.interactionPhase == .idle)
        frame(scroll, at: 1_200)
        #expect(scroll.contentOffset.y == 5_000)
    }

    @Test func anAnimatedMoveReportsItsPhaseAndTarget() {
        let scroll = makeScrollView()
        var phases: [ScrollInteractionPhase] = []
        scroll.onInteractionPhaseChange = { [unowned scroll] _ in
            phases.append(scroll.interactionPhase)
        }

        scroll.setContentOffset(Point(x: 0, y: 200), animated: true)
        #expect(scroll.interactionPhase == .animating)
        #expect(scroll.restingTarget == Point(x: 0, y: 200))
        #expect(scroll.contentOffset == .zero, "it moves on presentation frames")

        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 0))
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 1_000_000_000))
        #expect(scroll.contentOffset.y == 200)
        #expect(phases == [.animating, .idle])
        #expect(scroll.restingTarget == nil)
    }

    /// Paging is a resting offset: a slow release past half a page still
    /// settles on a page boundary, and the drag reports each phase.
    @Test func aRestingOffsetSettlesADragOnAPage() {
        let scroll = makeScrollView(content: Size(width: 100, height: 1_000))
        scroll.restingOffset = { proposed, _ in
            Point(x: 0, y: (proposed.y / 100).rounded() * 100)
        }
        var phases: [ScrollInteractionPhase] = []
        scroll.onInteractionPhaseChange = { [unowned scroll] _ in
            phases.append(scroll.interactionPhase)
        }

        scroll.press(
            Event(type: .touchDown, location: Point(x: 50, y: 90), timestampNanoseconds: 0))
        scroll.press(
            Event(
                type: .touchMoved, location: Point(x: 50, y: 78),
                timestampNanoseconds: 900_000_000))
        scroll.press(
            Event(
                type: .touchMoved, location: Point(x: 50, y: 8),
                timestampNanoseconds: 1_000_000_000))
        scroll.press(
            Event(
                type: .touchUp, location: Point(x: 50, y: 8),
                timestampNanoseconds: 2_000_000_000))
        #expect(scroll.contentOffset.y == 70)
        #expect(scroll.restingTarget == Point(x: 0, y: 100))

        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 2_000_000_000))
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 3_000_000_000))
        #expect(scroll.contentOffset.y == 100)
        #expect(phases == [.dragging, .decelerating, .idle])
    }

    @Test func anOptedInMousePanCancelsTheCapturedPress() {
        let scroll = ScrollView()
        scroll.panGestureRecognizer.buttonMask = .left
        scroll.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        let document = View()
        document.frame = Rect(x: 0, y: 0, width: 100, height: 400)
        let row = PressRecordingView()
        row.frame = Rect(x: 0, y: 40, width: 100, height: 40)
        document.addSubview(row)
        scroll.documentView = document
        let window = Window(title: "Scroll")
        window.setContentView(scroll)
        window.orderFront()
        let scene = WindowScene(inMemoryWindows: [window])
        scene.displayBounds = Rect(x: 0, y: 0, width: 400, height: 400)
        scroll.layoutIfNeeded()

        _ = scene.dispatchEvent(
            Event(type: .pointerDown, location: Point(x: 50, y: 60), button: .left))
        _ = scene.dispatchEvent(
            Event(type: .pointerDragged, location: Point(x: 50, y: 56), button: .left))
        #expect(row.events == [.pointerDown, .pointerDragged], "short of the takeover distance")
        #expect(scroll.contentOffset == .zero)

        _ = scene.dispatchEvent(
            Event(type: .pointerDragged, location: Point(x: 50, y: 30), button: .left))
        #expect(row.events == [.pointerDown, .pointerDragged, .pointerCancelled])
        #expect(scroll.contentOffset.y == 0)
        #expect(scroll.interactionPhase == .dragging)

        _ = scene.dispatchEvent(
            Event(type: .pointerDragged, location: Point(x: 50, y: 20), button: .left))
        _ = scene.dispatchEvent(
            Event(type: .pointerUp, location: Point(x: 50, y: 20), button: .left))
        #expect(scroll.contentOffset.y == 10)
        #expect(row.events.last == .pointerCancelled, "the row saw nothing after it")
    }

    @Test(arguments: [true, false])
    func aMouseDragStaysWithThePressedView(scrollingEnabled: Bool) {
        let scroll = ScrollView()
        scroll.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        let document = View()
        document.frame = Rect(x: 0, y: 0, width: 100, height: 400)
        let row = PressRecordingView()
        row.frame = Rect(x: 0, y: 40, width: 100, height: 40)
        document.addSubview(row)
        scroll.documentView = document
        if !scrollingEnabled { scroll.panGestureRecognizer.buttonMask = .left }
        scroll.isScrollEnabled = scrollingEnabled
        let window = Window(title: "Scroll")
        window.setContentView(scroll)
        window.orderFront()
        let scene = WindowScene(inMemoryWindows: [window])
        scene.displayBounds = Rect(x: 0, y: 0, width: 400, height: 400)
        scroll.layoutIfNeeded()

        _ = scene.dispatchEvent(
            Event(type: .pointerDown, location: Point(x: 50, y: 60), button: .left))
        _ = scene.dispatchEvent(
            Event(type: .pointerDragged, location: Point(x: 50, y: 10), button: .left))
        _ = scene.dispatchEvent(
            Event(type: .pointerDragged, location: Point(x: 50, y: 5), button: .left))
        _ = scene.dispatchEvent(
            Event(type: .pointerUp, location: Point(x: 50, y: 10), button: .left))
        #expect(row.events == [.pointerDown, .pointerDragged, .pointerDragged, .pointerUp])
        #expect(scroll.contentOffset == .zero)
    }
}

/// A view that captures every pointer sequence and records what it receives.
@MainActor
private final class PressRecordingView: View {
    var events: [EventType] = []

    override func handleEvent(_ event: Event) -> EventHandling {
        switch event.type {
        case .pointerDown, .pointerDragged, .pointerUp, .pointerCancelled:
            events.append(event.type)
            return .capture
        default:
            return .notHandled
        }
    }
}

/// The virtualized list. Rows are recycled, which is what makes a list of ten
/// thousand entries affordable.
@MainActor
@Suite(.uiContext) struct ListViewTests {
    private func makeList(
        rows: Int, height: Double = 200
    ) -> (ListView, () -> Int) {
        var built = 0
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 100, height: height)
        list.rowHeight = 20
        list.makeRow = {
            built += 1
            return View()
        }
        list.layoutIfNeeded()
        list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<rows)))
        return (list, { built })
    }

    @Test func aMotionShowsPreparedRowsAndEndsWithItsList() {
        let (list, built) = makeList(rows: 10_000)
        let parent = View()
        parent.addSubview(list)
        let target = Point(x: 0, y: 2_000)
        list.setContentOffset(target, animated: true)
        #expect(list.rowView(at: 100) == nil)
        list.removeFromSuperview()
        #expect(list.interactionPhase == .idle)
        #expect(list.restingTarget == nil)

        parent.addSubview(list)
        list.setContentOffset(target, animated: true)
        var sawPreparedRows = true
        list.onScroll = { [weak list] offset in
            if list?.rowView(at: Int(offset.y / 20)) == nil { sawPreparedRows = false }
        }
        for frame in 0..<60 as Range<UInt64> {
            _ = list.uiContext.advanceFrame(
                FrameTime(targetPresentationNanoseconds: frame * 16_000_000))
        }
        #expect(list.contentOffset == target)
        #expect(list.rowView(at: 100) != nil)
        #expect(sawPreparedRows)
        #expect(built() < 60)
    }

    /// Rows that arrive above keep the content and its motion where they are.
    @Test func rowsInsertedAboveCarryAGlideAlong() throws {
        let (list, _) = makeList(rows: 1_000)
        list.contentOffset.y = 4_000
        for step in 0..<5 as Range<UInt64> {
            _ = list.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: 1_000_000_000 + step * 8_000_000,
                    scrollDeltaY: 16, scrollSource: .finger, scrollPhase: .changed))
        }
        _ = list.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: 1_033_000_000, scrollSource: .finger,
                scrollPhase: .ended))
        _ = list.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 1_050_000_000))
        let shown = list.contentOffset.y
        let target = try #require(list.restingTarget).y
        list.applySnapshot(try CollectionSnapshot(ids: Array(-50..<1_000)))
        list.layoutIfNeeded()
        #expect(abs(list.contentOffset.y - shown - 1_000) < 0.001)
        #expect(list.interactionPhase == .decelerating)
        #expect(abs(try #require(list.restingTarget).y - target - 1_000) < 0.001)
    }

    /// The point of the class: ten thousand rows, a handful of views.
    @Test func onlyVisibleRowsAreMaterialized() {
        let (list, built) = makeList(rows: 10_000)
        #expect(list.rowCount == 10_000)
        // A 200pt viewport of 20pt rows, before any frame prepares more.
        #expect(list.materializedRowCount < 20)
        #expect(built() < 20, "and only that many were ever built")
    }

    /// Scrolling reuses views instead of allocating per row scrolled past.
    @Test func scrollingRecyclesRatherThanAllocates() {
        let (list, built) = makeList(rows: 10_000)
        let afterFirstFill = built()

        list.contentOffset = Point(x: 0, y: 5_000)
        list.contentOffset = Point(x: 0, y: 50_000)
        #expect(built() == afterFirstFill, "no new views for scrolled-past rows")
        #expect(list.materializedRowCount < 20)
    }

    @Test func theDocumentIsAsTallAsAllRows() {
        let (list, _) = makeList(rows: 100)
        #expect(list.contentSize.height == 2_000)
        #expect(list.maximumOffset.y == 1_800)
    }

    @Test func rowsAreConfiguredWithTheirIndex() {
        let (list, _) = makeList(rows: 50)
        var configured: [Int] = []
        list.configureRow = { _, _, index in configured.append(index) }
        list.reloadVisibleRows()

        #expect(!configured.isEmpty)
        #expect(configured.allSatisfy { $0 >= 0 && $0 < 50 })
    }

    /// The visible range follows the offset, which is what tells the list which
    /// rows to build.
    @Test func theVisibleRangeFollowsTheOffset() {
        let (list, _) = makeList(rows: 1_000)
        let atTop = list.visibleRowRange()
        #expect(atTop.lowerBound == 0)

        list.contentOffset = Point(x: 0, y: 400)
        let scrolled = list.visibleRowRange()
        #expect(scrolled.lowerBound > atTop.lowerBound)
        #expect(scrolled.contains(20))
    }

    /// The range never runs past the data, however far the offset is pushed.
    @Test func theRangeStaysWithinTheRowCount() {
        let (list, _) = makeList(rows: 12)
        list.contentOffset = Point(x: 0, y: 100_000)
        let range = list.visibleRowRange()
        #expect(range.lowerBound >= 0)
        #expect(range.upperBound <= 12)
    }

    @Test func anEmptyListMaterializesNothing() {
        let (list, built) = makeList(rows: 0)
        #expect(list.visibleRowRange().isEmpty)
        #expect(list.materializedRowCount == 0)
        #expect(built() == 0)
    }

    /// Row hit testing accounts for the scroll, which is the bounds-origin model
    /// showing up in a place that would silently select the wrong row.
    @Test func rowHitTestingAccountsForScrolling() {
        let (list, _) = makeList(rows: 1_000)
        #expect(list.rowIndex(at: Point(x: 5, y: 10)) == 0)

        list.contentOffset = Point(x: 0, y: 400)
        #expect(
            list.rowIndex(at: Point(x: 5, y: 10)) == 20,
            "the row now under that point")
    }

    @Test func selectingReportsTheRowUnderThePointer() {
        let (list, _) = makeList(rows: 1_000)
        var selected: Set<CollectionItemID> = []
        list.onSelectionChange = { selected = $0 }

        list.contentOffset = Point(x: 0, y: 400)
        list.dispatchEvent(Event(type: .pointerDown, location: Point(x: 5, y: 30)))
        #expect(selected == [CollectionItemID(21)])
    }

    @Test func scrollingARowIntoViewMovesTheMinimum() {
        let (list, _) = makeList(rows: 1_000)
        list.scrollRowToVisible(20)
        // Row 20 spans 400..<420; the viewport is 200 tall, so its bottom edge
        // lands at the viewport's bottom.
        #expect(list.contentOffset.y == 220)

        // Row 15 spans 300..<320 and the viewport now shows 220..<420, so it is
        // already visible and nothing moves.
        list.scrollRowToVisible(15)
        #expect(list.contentOffset.y == 220)

        // Row 5 spans 100..<120, above the viewport: its top edge comes to the
        // viewport's top.
        list.scrollRowToVisible(5)
        #expect(list.contentOffset.y == 100)
    }

    /// A row is display, not a target — but a control inside one must still
    /// work.
    @Test func aControlInsideARowKeepsTheClick() {
        // Built from scratch rather than via `makeList`: rows are recycled, so a
        // `makeRow` installed after rows already exist would never be called —
        // the pool would hand back the plain views it already had.
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 100, height: 200)
        list.rowHeight = 20
        list.layoutIfNeeded()

        var rowSelections = 0
        var buttonPresses = 0
        list.onSelectionChange = { _ in rowSelections += 1 }

        // A button per row — one shared instance would be re-parented by each
        // `addSubview` and end up in the last row only.
        list.makeRow = {
            let row = View()
            let button = Control()
            button.frame = Rect(x: 0, y: 0, width: 40, height: 20)
            button.onPrimaryAction { _ in buttonPresses += 1 }
            row.addSubview(button)
            return row
        }
        list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<100)))

        // A plain part of a row, past the button, selects the row.
        list.dispatchEvent(Event(type: .pointerDown, location: Point(x: 80, y: 10)))
        #expect(rowSelections == 1)

        // The control keeps its own click.
        let hit = list.hitTest(Point(x: 5, y: 5))
        #expect(hit is Control)

        list.dispatchEvent(Event(type: .pointerDown, location: Point(x: 5, y: 5)))
        list.dispatchEvent(Event(type: .pointerUp, location: Point(x: 5, y: 5)))
        #expect(buttonPresses == 1)
        #expect(rowSelections == 1, "and the row was not also selected")
    }

    /// Shrinking the data pulls the offset back rather than stranding the view
    /// past the end.
    @Test func shrinkingTheRowCountRebindsTheOffset() {
        let (list, _) = makeList(rows: 1_000)
        list.contentOffset = Point(x: 0, y: 15_000)

        list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<20)))
        #expect(list.contentOffset.y == 200, "20 rows * 20pt - 200pt viewport")
        #expect(list.visibleRowRange().upperBound <= 20)
    }
}
