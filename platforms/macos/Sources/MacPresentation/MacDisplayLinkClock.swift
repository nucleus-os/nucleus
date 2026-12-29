#if os(macOS)
package import NucleusPresentation
import TimeConversion
package import QuartzCore

/// One pending request from the application and one reason to redraw
/// the existing scene. A publication can satisfy its own display tick.
/// If it missed that tick, use the next one to catch up before taking
/// another request. Independent animation still drives both owners.
struct MacFrameDemand {
    /// A clean turn still checks the renderer for resource or output
    /// invalidation. Only a new drawing or a retry requires a drawable.
    enum Drawing { case none, check, redraw, reply }
    var drawing = Drawing.none
    var requested = false
    var needsDraw: Bool { drawing != .none }
    var requiresPresentation: Bool { drawing == .redraw || drawing == .reply }

    mutating func adopt(unchanged: Bool) {
        if !requiresPresentation { drawing = unchanged ? .check : .redraw }
    }

    mutating func takeRequest(animating: Bool) -> Bool {
        guard requested, (drawing != .reply && drawing != .check) || animating else { return false }
        requested = false
        return true
    }
}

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
    /// A drawable stays with the update that supplied it. A late reply
    /// still publishes, but the next update supplies the rendering target.
    func accepts(reply: Self, at now: UInt64) -> Bool {
        guard self == reply, let deadlineNanoseconds else { return false }
        return now < deadlineNanoseconds
    }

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
