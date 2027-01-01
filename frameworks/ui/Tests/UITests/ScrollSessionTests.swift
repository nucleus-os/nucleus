import BitmeadowAnimation
import Testing

@testable import BitmeadowUI

/// A scroll that input moves on one thread and the renderer reads on another.
@Suite struct ScrollSessionTests {
    private static func ms(_ time: UInt64) -> UInt64 { time * 1_000_000 }

    private func session(
        at offset: Double = 0, low: Double = 0, high: Double = 10_000, releases: Bool = true,
        wake: @escaping @Sendable () -> Void = {}
    ) -> ScrollSession {
        var vertical = ScrollEngine(
            limits: ScrollLimits(low: low, high: high, viewport: 400, isElastic: true),
            offset: offset)
        var horizontal = ScrollEngine(
            limits: ScrollLimits(low: 0, high: 0, viewport: 400, isElastic: false))
        vertical.hold(at: offset, feel: .trackpad)
        horizontal.hold(at: 0, feel: .trackpad)
        return ScrollSession(
            ScrollState(horizontal: horizontal, vertical: vertical), releases: releases, wake: wake)
    }

    private func offset(_ session: ScrollSession, _ time: UInt64) -> Double {
        session.offset(vertical: true, at: Self.ms(time), shift: 0)
    }

    /// Ten steps of `distance`, 8 ms apart.
    private func flick(_ session: ScrollSession, _ distance: Double, from time: UInt64) {
        for step in 1...10 as ClosedRange<UInt64> {
            session.drag(x: 0, y: distance, at: Self.ms(time + step * 8))
        }
    }

    @Test func contentFollowsTheFingersThenGlidesAndRests() throws {
        let session = session()
        flick(session, 20, from: 0)
        #expect(offset(session, 80) == 200)
        #expect(session.end == nil)
        session.lift(at: Self.ms(84), isCancelled: false)
        let end = try #require(session.end)
        #expect(offset(session, 200) > 200)
        #expect(offset(session, end / 1_000_000 + 1) == offset(session, end / 1_000_000 + 500))
    }

    @Test func aFlingIntoAnEdgeBounces() throws {
        let session = session(at: 300)
        flick(session, -25, from: 0)
        session.lift(at: Self.ms(84), isCancelled: false)
        let shown = (0..<200).map { offset(session, 90 + $0 * 10) }
        #expect(shown.min()! < -5)
        #expect(shown.last == 0)
    }

    @Test func fingersThatComeBackTakeTheContentWhereItIs() {
        let session = session()
        flick(session, 20, from: 0)
        session.lift(at: Self.ms(84), isCancelled: false)
        let shown = offset(session, 200)
        #expect(session.grab(x: 0, y: -10, at: Self.ms(200)))
        session.drag(x: 0, y: -10, at: Self.ms(200))
        #expect(abs(offset(session, 208) - (shown - 10)) < 0.001)
        #expect(session.isHeld)
    }

    @Test func onlyAMovingSessionThatCanFollowTakesTheNextGesture() throws {
        let session = session()
        flick(session, 20, from: 0)
        session.lift(at: Self.ms(84), isCancelled: false)
        // Sideways belongs to another view.
        #expect(!session.grab(x: 10, y: 1, at: Self.ms(100)))
        let end = try #require(session.end)
        #expect(!session.grab(x: 0, y: 10, at: end + 1))
    }

    @Test func restingFingersStopAGlideButNotABounce() {
        let gliding = session()
        flick(gliding, 20, from: 0)
        gliding.lift(at: Self.ms(84), isCancelled: false)
        gliding.rest(at: Self.ms(150))
        let stopped = offset(gliding, 150)
        #expect(offset(gliding, 400) == stopped)

        let pulled = session()
        flick(pulled, -50, from: 0)
        pulled.lift(at: Self.ms(84), isCancelled: false)
        pulled.rest(at: Self.ms(100))
        #expect(offset(pulled, 100) < 0)
        #expect(offset(pulled, 2_000) == 0)
    }

    @Test func oneFrameSeesOneOffset() {
        let session = session()
        session.drag(x: 0, y: 10, at: Self.ms(8))
        let content = offset(session, 16)
        session.drag(x: 0, y: 10, at: Self.ms(12))
        #expect(offset(session, 16) == content)
        #expect(offset(session, 24) == 20)
    }

    @Test func anOlderSceneShowsTheDocumentItHas() {
        let session = session()
        session.drag(x: 0, y: 100, at: Self.ms(8))
        // Rows above turned out 50 points taller.
        let limits = ScrollLimits(low: 0, high: 10_050, viewport: 400, isElastic: true)
        _ = session.update(y: 50) { $0.vertical.shift(by: 50, into: limits, at: Self.ms(8)) }
        #expect(session.shift.y == 50)
        #expect(session.offset(vertical: true, at: Self.ms(16), shift: 0) == 100)
        #expect(session.offset(vertical: true, at: Self.ms(16), shift: 50) == 150)
    }

    /// A renderer that found nothing new draws the next movement at once, and
    /// one that came while it looked is not lost.
    @Test func theNextMovementWakesARendererThatFoundNothingNew() {
        final class Count: @unchecked Sendable { var value = 0 }
        let moves = Count()
        let session = session()
        #expect(offset(session, 16) == 0)
        #expect(session.awaitMove { moves.value += 1 })
        #expect(moves.value == 0)
        session.drag(x: 0, y: 100, at: Self.ms(20))
        session.drag(x: 0, y: 100, at: Self.ms(28))
        #expect(moves.value == 1)
        // One time keeps its answer. The nanosecond after it has the news.
        #expect(!session.awaitMove { moves.value += 1 })
        #expect(offset(session, 16) == 0)
        #expect(session.offset(vertical: true, at: Self.ms(16) + 1, shift: 0) == 200)
        #expect(session.awaitMove { moves.value += 1 })
        session.lift(at: Self.ms(36), isCancelled: false)
        #expect(moves.value == 2)
        #expect(session.end != nil)
    }

    @Test func theUIHearsOnlyWhatItMustKnow() {
        final class Count: @unchecked Sendable { var value = 0 }
        let count = Count()
        let session = session { count.value += 1 }
        let anywhere = -Double.infinity...Double.infinity
        session.expect(
            prepared: (anywhere, 0...1_000), quiet: (anywhere, -100...150), releases: true)
        session.drag(x: 0, y: 100, at: Self.ms(8))
        #expect(count.value == 0)
        session.drag(x: 0, y: 100, at: Self.ms(16))
        session.drag(x: 0, y: 100, at: Self.ms(24))
        #expect(count.value == 1)
        #expect(session.take().vertical.offset(at: 0) == 300)
        session.drag(x: 0, y: 100, at: Self.ms(32))
        #expect(count.value == 2)
    }

    @Test func aReleaseTheApplicationDecidesWaitsForIt() {
        let session = session(releases: false)
        flick(session, 20, from: 0)
        session.lift(at: Self.ms(84), isCancelled: false)
        #expect(!session.isHeld)
        #expect(offset(session, 500) == 200)
        session.drag(x: 0, y: 20, at: Self.ms(600))
        #expect(offset(session, 700) == 200)
    }
}
