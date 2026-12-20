#if os(macOS)
import NucleusPresentation
import MacHost
import QuartzCore
import Testing

/// A display-link tick targets the link's next frame on the
/// `CACurrentMediaTime` base.
@Suite struct MacDisplayLinkClockTests {
    @Test func conversionRoundsAndBoundsPresentationTimestamps() {
        #expect(FrameTarget.nanoseconds(0.000_000_001_75) == 2)
        #expect(FrameTarget.nanoseconds(.greatestFiniteMagnitude) == .max)
        #expect(FrameTarget.nanoseconds(.infinity) == 0)
        #expect(FrameTarget.nanoseconds(.nan) == 0)
    }

    @Test func aTickTargetsTheLinksNextFrame() {
        let target = FrameTarget(displayLinkTimestamp: 100.0, targetTimestamp: 100.008_333_333)
        #expect(target.presentationNanoseconds == 100_008_333_333)
        #expect(target.refreshIntervalNanoseconds == 8_333_333)
        #expect(target.deadlineNanoseconds == nil)
    }

    @Test func aTickWithoutAnIntervalPresentsWhenReady() {
        let target = FrameTarget(displayLinkTimestamp: 100.0, targetTimestamp: 100.0)
        #expect(target == .immediate(100_000_000_000))
    }

    /// A screen's link raises an exception, which ends the program, for a
    /// minimum below one. A link without a screen accepts anything, so no
    /// headless test can observe the exception itself.
    @Test func everyScreensRangeIsOneItsLinkAccepts() {
        #expect(CAFrameRateRange(upTo: 0) == .default)
        for maximum in [1, 24, 60, 120, 240] {
            let range = CAFrameRateRange(upTo: maximum)
            #expect(range.minimum >= 1 && range.minimum <= range.maximum)
            #expect(range.maximum == Float(maximum) && range.preferred == Float(maximum))
        }
    }

    @Test func targetsShareTheMediaTimeBase() {
        let now = CACurrentMediaTime()
        let target = FrameTarget(displayLinkTimestamp: now, targetTimestamp: now + 1.0 / 60.0)
        #expect(target.presentationNanoseconds > FrameTarget.nanoseconds(now))
        #expect(target.presentationNanoseconds - FrameTarget.nanoseconds(now) < 17_000_000)
    }
}
#endif
