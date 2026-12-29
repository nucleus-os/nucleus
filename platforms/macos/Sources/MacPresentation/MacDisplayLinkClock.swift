#if os(macOS)
package import NucleusPresentation
import TimeConversion
package import QuartzCore

extension CAFrameRateRange {
    /// Every rate up to a screen's maximum, which it prefers, or the default
    /// for a screen that states none. A display link raises an exception for
    /// a minimum below one beside any other rate.
    package init(upTo maximum: Int) {
        self =
            maximum > 0
            ? CAFrameRateRange(minimum: 1, maximum: Float(maximum), preferred: Float(maximum))
            : .default
    }
}

extension FrameTarget {
    package init(presentation: Double, deadline: Double, previous: UInt64?) {
        let target = Self.nanoseconds(presentation)
        let limit = Self.nanoseconds(deadline)
        self.init(
            presentationNanoseconds: target,
            deadlineNanoseconds: limit > 0 && limit <= target ? limit : nil,
            refreshIntervalNanoseconds: previous.flatMap { target > $0 ? target - $0 : nil },
            hostSupplied: presentation.isFinite && target > 0)
    }

    /// Nanoseconds on the `CACurrentMediaTime` base.
    package static func nanoseconds(_ seconds: Double) -> UInt64 {
        saturatingNanoseconds(seconds: seconds, roundToNearest: true)
    }
}
#endif
