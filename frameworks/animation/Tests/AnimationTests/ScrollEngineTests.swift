import Testing

@testable import BitmeadowAnimation

@Suite struct ScrollEngineTests {
    private let start: UInt64 = 1_000_000_000
    private let limits = ScrollLimits(low: 0, high: 4_000, viewport: 600, isElastic: true)

    private func after(_ milliseconds: Double) -> UInt64 {
        start + UInt64(milliseconds * 1_000_000)
    }

    private func released(
        _ limits: ScrollLimits, from offset: Double, velocity: Double, feel: ScrollFeel = .touch(),
        target: Double? = nil
    ) -> ScrollEngine {
        var engine = ScrollEngine(limits: limits)
        engine.hold(at: offset, feel: feel)
        engine.release(at: start, from: offset, velocity: velocity, target: target)
        return engine
    }

    /// The furthest one millisecond carries the content along a whole path.
    private func largestStep(_ engine: ScrollEngine) -> Double {
        var largest = 0.0
        var last = engine.offset(at: start)
        for time in 1...6_000 {
            let next = engine.offset(at: after(Double(time)))
            largest = max(largest, abs(next - last))
            last = next
        }
        return largest
    }

    @Test(arguments: [ScrollFeel.touch(), .touch(retaining: 0.99), .trackpad])
    func aFlingIntoAnEdgeCarriesPastItAndReturns(feel: ScrollFeel) throws {
        let engine = released(limits, from: 200, velocity: -3_000, feel: feel)
        let path = try #require(engine.path).path
        #expect(path.end == 0)
        let offsets = stride(from: 0.0, through: 5_000, by: 1).map { engine.offset(at: after($0)) }
        let lowest = try #require(offsets.min())
        #expect(lowest < -5 && lowest > -200)
        // Out once and back once, without ever crossing the edge again.
        let turn = try #require(offsets.firstIndex(of: lowest))
        #expect(zip(offsets[..<turn], offsets[1...turn]).allSatisfy { $0 >= $1 })
        #expect(zip(offsets[turn...], offsets[(turn + 1)...]).allSatisfy { $0 <= $1 })
        #expect(offsets.last == 0)
        #expect(largestStep(engine) < 3.1, "it never jumps")
    }

    @Test func aWheelsStepStopsAtAnEdgeThatIsNotElastic() {
        var rigid = limits
        rigid.isElastic = false
        let engine = released(rigid, from: 200, velocity: -3_000)
        #expect(
            stride(from: 0.0, through: 5_000, by: 1).allSatisfy {
                engine.offset(at: after($0)) >= 0
            })
        #expect(engine.offset(at: after(5_000)) == 0)

        var held = ScrollEngine(limits: rigid)
        held.hold(at: 0, feel: .touch())
        held.drag(by: -50)
        #expect(held.offset(at: start) == 0)
        held.drag(by: 10)
        #expect(held.offset(at: start) == 10, "what an edge refused is not owed back")
    }

    @Test func resistanceGrowsAndNeverReachesAViewport() {
        var engine = ScrollEngine(limits: limits)
        engine.hold(at: 0, feel: .touch())
        var last = 0.0
        var lastStep = Double.infinity
        for _ in 0..<200 {
            engine.drag(by: -100)
            let step = last - engine.offset(at: start)
            #expect(step > 0 && step < lastStep)
            lastStep = step
            last -= step
        }
        #expect(last > -600)
        engine.drag(by: 200 * 100)
        #expect(abs(engine.offset(at: start)) < 1e-6)
    }

    @Test func aCatchInMidBounceStaysWhereItIsShown() {
        let engine = released(limits, from: 200, velocity: -3_000)
        for time in stride(from: 10.0, to: 900, by: 30) {
            let shown = engine.offset(at: after(time))
            var caught = engine
            caught.hold(at: shown, feel: .touch())
            #expect(abs(caught.offset(at: after(time)) - shown) < 1e-9)
            caught.drag(by: -1)
            let moved = shown - caught.offset(at: after(time))
            #expect(moved > 0 && moved <= 1 + 1e-9)
        }
    }

    @Test func aGlideRestsWhereItIsToldTo() throws {
        for feel in [ScrollFeel.touch(), .trackpad] {
            let natural = released(limits, from: 1_000, velocity: 2_000, feel: feel)
            let end = try #require(natural.path).path.end
            for target in [end - 60, end, end + 60, 900, 3_900] {
                let engine = released(
                    limits, from: 1_000, velocity: 2_000, feel: feel, target: target)
                #expect(abs(engine.offset(at: after(8_000)) - target) < 1e-9)
                #expect(abs(engine.velocity(at: start) - 2_000) < 3, "it leaves as fast")
            }
        }
    }

    @Test func aStepMovesItsTargetAndKeepsItsVelocity() {
        var engine = ScrollEngine(limits: limits)
        engine.step(to: 400, at: start, from: 0, velocity: 0)
        let then = after(80)
        let offset = engine.offset(at: then)
        let velocity = engine.velocity(at: then)
        #expect(velocity > 100)
        engine.step(to: 800, at: then, from: offset, velocity: velocity)
        #expect(abs(engine.offset(at: then) - offset) < 1e-9)
        #expect(abs(engine.velocity(at: then) - velocity) < 1e-6)
        let offsets = stride(from: 80.0, through: 3_000, by: 1).map { engine.offset(at: after($0)) }
        #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(offsets.last == 800)

        // A target nearer than the speed would carry it is not run past.
        engine.step(to: 1_000, at: start, from: 990, velocity: 5_000)
        #expect(
            stride(from: 0.0, through: 2_000, by: 1).allSatisfy {
                engine.offset(at: after($0)) <= 1_000
            })
    }

    @Test func contentThatChangesSizeNeverJumps() throws {
        for feel in [ScrollFeel.touch(), .trackpad] {
            let before = released(limits, from: 1_000, velocity: 2_500, feel: feel)
            let end = try #require(before.path).path.end
            let then = after(150)
            let shown = before.offset(at: then)

            // More content below changes nothing about a glide in the middle.
            var longer = before
            longer.setLimits(
                ScrollLimits(low: 0, high: 9_000, viewport: 600, isElastic: true), at: then)
            for time in stride(from: 150.0, through: 5_000, by: 50) {
                #expect(
                    abs(longer.offset(at: after(time)) - before.offset(at: after(time))) < 1e-6)
            }

            // Content that now ends sooner makes it bounce there.
            var shorter = before
            let high = (shown + end) / 2
            shorter.setLimits(
                ScrollLimits(low: 0, high: high, viewport: 600, isElastic: true), at: then)
            #expect(abs(shorter.offset(at: then) - shown) < 1e-9)
            #expect(shorter.offset(at: after(8_000)) == high)

            // Rows measured above carry the glide along with them.
            var shifted = before
            shifted.shift(by: 300, into: limits, at: then)
            for time in stride(from: 150.0, through: 5_000, by: 50) {
                #expect(
                    abs(shifted.offset(at: after(time)) - before.offset(at: after(time)) - 300)
                        < 1e-6)
            }
        }
        var resting = ScrollEngine(limits: limits, offset: 3_900)
        resting.setLimits(
            ScrollLimits(low: 0, high: 1_000, viewport: 600, isElastic: true), at: start)
        #expect(resting.offset(at: start) == 1_000)
    }

    @Test func fingersThatRestedLeaveNoGlide() {
        var tracker = ScrollVelocityTracker()
        for sample in 0..<10 as Range<UInt64> {
            tracker.move(by: 20, at: start + sample * 16_666_667)
        }
        let last = start + 9 * 16_666_667
        #expect(abs(tracker.velocity - 1_200) < 1)
        #expect(!tracker.rested(until: last + 20_000_000))
        #expect(tracker.rested(until: last + 200_000_000))
    }

    @Test func aTrackHoldsAtPreparedContent() throws {
        let engine = released(limits, from: 1_000, velocity: 2_500)
        let path = try #require(engine.path).path
        let track = ScrollTrack(
            source: .path(path), prepared: -Double.infinity...1_200, pixelsPerPoint: 1)
        #expect(track.offset(at: 0) == 1_000)
        #expect(track.offset(at: 5) == 1_200)
    }

    @Test(arguments: [1, 1.25, 2, 3]) func aTrackShowsWholePixels(pixelsPerPoint: Double) throws {
        let engine = released(limits, from: 1_000, velocity: 2_500)
        let track = ScrollTrack(
            source: .path(try #require(engine.path).path),
            prepared: -Double.infinity...Double.infinity, pixelsPerPoint: pixelsPerPoint)
        for step in 0..<200 {
            let time = Double(step) * 0.0083
            let pixels = track.offset(at: time) * pixelsPerPoint
            #expect(abs(pixels - pixels.rounded()) < 1e-6)
            #expect(abs(pixels - track.exactOffset(at: time) * pixelsPerPoint) <= 0.5 + 1e-6)
        }
    }
}
