// A window's presentation clock: a `CADisplayLink` that follows its view to
// whatever screen the view is on, delivering one tick per `arm()`.

#if os(macOS)
import AppKit
package import NucleusAppHostProtocols
import QuartzCore

@MainActor
final class MacDisplayLinkClock: NSObject, PresentationClock {
    var onTick: ((FrameTarget) -> Void)?
    private var link: CADisplayLink?
    private var armed = false

    /// Create the display link for `view`'s screen. Ticks requested before
    /// this wait for it.
    func attach(to view: NSView) {
        guard link == nil else { return }
        let link = view.displayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
        // ProMotion displays pace up to 120 Hz; others clamp to their own rate.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.isPaused = !armed
        // Common modes keep frames flowing while AppKit tracks a live resize
        // or a menu.
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Stop the display link for good: the view left its window.
    func detach() {
        link?.invalidate()
        link = nil
    }

    func arm() {
        armed = true
        link?.isPaused = false
    }

    /// Stop delivering ticks until the next `arm()`.
    func disarm() {
        armed = false
        link?.isPaused = true
    }

    @objc private func displayLinkDidFire(_ link: CADisplayLink) {
        // One tick per request: the tick's consumer re-arms while it has work.
        disarm()
        onTick?(
            FrameTarget(
                displayLinkTimestamp: link.timestamp, targetTimestamp: link.targetTimestamp))
    }
}

extension FrameTarget {
    /// The target of a display-link tick: its `targetTimestamp`, on the
    /// `CACurrentMediaTime` base, with the refresh interval since the frame
    /// on screen at `timestamp`. The frame has until one refresh before its
    /// presentation.
    package init(displayLinkTimestamp timestamp: Double, targetTimestamp: Double) {
        let presentation = Self.nanoseconds(targetTimestamp)
        let current = Self.nanoseconds(timestamp)
        let refresh = presentation > current ? presentation - current : nil
        self.init(
            presentationNanoseconds: presentation,
            deadlineNanoseconds: presentation - (refresh ?? 0),
            refreshIntervalNanoseconds: refresh)
    }

    /// Nanoseconds on the `CACurrentMediaTime` base.
    package static func nanoseconds(_ seconds: Double) -> UInt64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt64((seconds * 1_000_000_000).rounded())
    }
}
#endif
