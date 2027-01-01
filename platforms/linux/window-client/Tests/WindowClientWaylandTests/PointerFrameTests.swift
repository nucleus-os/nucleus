import BitmeadowApplicationEvents
import BitmeadowPresentation
import BitmeadowGeometry
import Testing

@testable import BitmeadowWindowClientWayland

/// A `wl_pointer.frame` groups the events of one logical pointer event.
@Suite struct PointerFrameTests {
    private func axis(x: Double = 0, y: Double = 0, detentsY: Double = 0) -> ApplicationInputEvent {
        ApplicationInputEvent(
            kind: .pointerAxis, scrollX: x, scrollY: y, scrollDetentsY: detentsY,
            scrollPhase: .changed)
    }

    @Test func aFramesScrollOnBothAxesIsOneScroll() {
        let grouped = BitmeadowDesktopSeat.groupPointerFrame([
            axis(y: 10, detentsY: 1), axis(x: 4),
        ])
        #expect(grouped.count == 1)
        #expect(grouped[0].scrollX == 4 && grouped[0].scrollY == 10)
        #expect(grouped[0].scrollDetentsY == 1)
    }

    @Test func aFramesAxisStopsAreOneScrollEnding() {
        var stop = ApplicationInputEvent(kind: .pointerAxis)
        stop.scrollPhase = .ended
        let grouped = BitmeadowDesktopSeat.groupPointerFrame([stop, stop])
        #expect(grouped.map(\.scrollPhase) == [.ended])
    }

    @Test func enterMotionAndButtonsKeepTheirOrder() {
        let enter = ApplicationInputEvent(kind: .pointerEnter)
        let early = ApplicationInputEvent(kind: .pointerMotion, location: Point(x: 1, y: 1))
        let late = ApplicationInputEvent(kind: .pointerMotion, location: Point(x: 2, y: 2))
        let down = ApplicationInputEvent(kind: .pointerButtonDown)
        let grouped = BitmeadowDesktopSeat.groupPointerFrame([enter, early, late, down])
        #expect(grouped.map(\.kind) == [.pointerEnter, .pointerMotion, .pointerButtonDown])
        #expect(grouped[1].location == Point(x: 2, y: 2))
    }

    @Test func aReceiptCannotDateAnInputEffect() {
        let receipt = BitmeadowSurfaceFrameClock.evidence(
            time: 10, output: 4, sequence: 0, refresh: 0, hardwareClock: false,
            fixed: false, variable: false)
        #expect(receipt.source == .receipt)
        #expect(receipt.refresh == .unknown)
        #expect(receipt.sequence == nil)
        let projected = BitmeadowSurfaceFrameClock.evidence(
            time: 100, output: 4, sequence: 2, refresh: 10, hardwareClock: false,
            fixed: true, variable: false)
        #expect(projected.source == .estimated)
        #expect(projected.refresh == .fixed(10))
        #expect(projected.sequence == 2)
    }
}
