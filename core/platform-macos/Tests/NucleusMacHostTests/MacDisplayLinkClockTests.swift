#if os(macOS)
import NucleusAppHostProtocols
import NucleusMacHost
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
        #expect(target.deadlineNanoseconds == 100_000_000_000)
    }

    @Test func aTickWithoutAnIntervalPresentsWhenReady() {
        let target = FrameTarget(displayLinkTimestamp: 100.0, targetTimestamp: 100.0)
        #expect(target == .immediate(100_000_000_000))
    }

    @Test func targetsShareTheMediaTimeBase() {
        let now = CACurrentMediaTime()
        let target = FrameTarget(displayLinkTimestamp: now, targetTimestamp: now + 1.0 / 60.0)
        #expect(target.presentationNanoseconds > FrameTarget.nanoseconds(now))
        #expect(target.presentationNanoseconds - FrameTarget.nanoseconds(now) < 17_000_000)
    }
}
#endif
