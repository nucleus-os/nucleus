import NucleusUITestSupport
import Testing

@testable import NucleusUI

/// Queries read model values, as Core Animation's do: an animation changes
/// only what the renderer presents. The one exception is a scroll view in
/// momentum, whose offset moves on each presented frame.
@MainActor
@Suite(.uiContext) struct PresentationQueryTests {
    private func inContext<T>(_ body: () -> T) -> T {
        let visualContext = Application.makeInMemoryVisualContext()
        return Application.withContexts(
            uiContext: UIContext(services: .inMemory(), runtimeHost: visualContext.runtimeHost),
            visualContext: visualContext,
            body)
    }

    @Test func aHitTestDuringAFrameAnimationHitsTheModelFrame() {
        let (container, moving) = inContext {
            let container = View()
            container.frame = Rect(x: 0, y: 0, width: 400, height: 100)
            let moving = View()
            moving.frame = Rect(x: 0, y: 0, width: 50, height: 50)
            container.addSubview(moving)
            return (container, moving)
        }
        moving.animate(
            .positionX, from: 0, to: 300, timing: AnimationTiming(duration: 1, curve: .linear))
        _ = container.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 0))
        _ = container.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 100_000_000))

        // The presented layer is still near the start; the model is at the end.
        #expect(container.hitTest(Point(x: 310, y: 10)) === moving)
        #expect(container.hitTest(Point(x: 10, y: 10)) === container)
    }

    @Test func aHitTestDuringAFlingHitsThePresentedOffset() {
        let (scroll, rows) = inContext {
            let scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 100, height: 100)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 100, height: 1_000)
            let rows = (0..<20).map { index in
                let row = View()
                row.frame = Rect(x: 0, y: Double(index) * 50, width: 100, height: 50)
                document.addSubview(row)
                return row
            }
            scroll.documentView = document
            scroll.layoutIfNeeded()
            return (scroll, rows)
        }
        scroll.setContentOffset(Point(x: 0, y: 600), animated: true)
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 0))
        _ = scroll.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 120_000_000))
        let presented = scroll.contentOffset.y
        #expect(presented > 0 && presented < 600, "mid-flight")

        let point = Point(x: 5, y: 5)
        let expectedRow = rows[Int((point.y + presented) / 50)]
        #expect(scroll.hitTest(point) === expectedRow)
    }
}
