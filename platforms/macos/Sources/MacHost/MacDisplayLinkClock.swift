// A window's presentation clock: a `CADisplayLink` that follows its view to
// whatever screen the view is on, delivering one tick per `arm()`.

#if os(macOS)
import AppKit
package import NucleusPresentation
internal import TimeConversion
import QuartzCore

@MainActor
final class MacDisplayLinkClock: NSObject, PresentationClock {
    var onTick: ((FrameTarget) -> Void)?
    private var link: CADisplayLink?
    private weak var view: NSView?
    private var armed = false

    /// Create the display link for `view`'s screen. Ticks requested before
    /// this wait for it.
    func attach(to view: NSView) {
        guard link == nil else { return }
        let link = view.displayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
        self.view = view
        updatePreference(link)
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
        view = nil
    }

    func arm() {
        armed = true
        guard let link else { return }
        updatePreference(link)
        link.isPaused = false
    }

    // A view can move between screens or stay on a screen whose mode changes.
    private func updatePreference(_ link: CADisplayLink) {
        // AppKit's window reference is unowned. Read it synchronously on
        // the main actor while the view is attached, without retaining it.
        let maximum = unsafe view?.window?.screen?.maximumFramesPerSecond ?? 0
        let range = CAFrameRateRange(upTo: maximum)
        if link.preferredFrameRateRange != range { link.preferredFrameRateRange = range }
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
    /// The target of a display-link tick: its `targetTimestamp`, on the
    /// `CACurrentMediaTime` base, with the refresh interval since the frame
    /// on screen at `timestamp`. The link gives no distinct submission deadline.
    package init(displayLinkTimestamp timestamp: Double, targetTimestamp: Double) {
        let presentation = Self.nanoseconds(targetTimestamp)
        let current = Self.nanoseconds(timestamp)
        let refresh = presentation > current ? presentation - current : nil
        self.init(
            presentationNanoseconds: presentation,
            deadlineNanoseconds: nil,
            refreshIntervalNanoseconds: refresh)
    }

    /// Nanoseconds on the `CACurrentMediaTime` base.
    package static func nanoseconds(_ seconds: Double) -> UInt64 {
        saturatingNanoseconds(seconds: seconds, roundToNearest: true)
    }
}
#endif
