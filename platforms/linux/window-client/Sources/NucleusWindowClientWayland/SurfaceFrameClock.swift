#if os(Linux)
package import NucleusPresentation
import NucleusDiagnostics
package import WaylandClientDispatch
package import WaylandProtocolTypes

/// A Wayland surface's presentation clock: its `wl_surface.frame` callbacks,
/// with targets on the refresh grid its `wp_presentation` feedback reports.
///
/// The surface is *due* from a tick until it presents a frame; the present
/// carries a frame request, and the request's completion is the next tick. A
/// due surface targets the next available refresh. A callback can precede
/// the flip, so a pending presentation may already occupy the next slot.
/// A surface the compositor shows nowhere stays armed and renders nothing,
/// while the process keeps serving its connection. A new surface is due
/// at once because it cannot be shown before its first frame.
@MainActor
package final class NucleusSurfaceFrameClock: PresentationClock {
    package var onTick: ((FrameTarget) -> Void)?
    /// Whether the surface has a tick it has not presented for.
    package private(set) var isDue = true
    /// Frames whose presentation came later than their target.
    package private(set) var missedFrames: UInt64 = 0
    package private(set) var grid = PresentationGrid()
    /// Latency from input to the presentation that showed it.
    package private(set) var inputLatency = InputLatencyLog()
    /// When the input the next present shows occurred.
    private var pendingInput: [UInt64] = []

    private let surface: WaylandProxy<WlSurfaceClient>
    /// The presentation-time global, when the compositor's presentation
    /// clock is the monotonic clock frames are timed by.
    private let presentation: WaylandProxy<WpPresentationClient>?
    private let now: () -> UInt64
    private var callback: WaylandProxy<WlCallbackClient>?
    private var earlyCallback: UInt64?
    /// Whether the present in progress queued a feedback request.
    private var presentingFeedback = false
    private var feedbacks:
        [(
            proxy: WaylandProxy<WpPresentationFeedbackClient>, target: FrameTarget,
            input: [UInt64]
        )] = []

    package init(
        surface: WaylandProxy<WlSurfaceClient>,
        presentation: WaylandProxy<WpPresentationClient>?,
        now: @escaping () -> UInt64
    ) {
        self.surface = surface
        self.presentation = presentation
        self.now = now
    }

    isolated deinit {}

    /// The frame target of a due surface.
    package var target: FrameTarget? {
        isDue ? nextTarget() : nil
    }

    private func nextTarget() -> FrameTarget {
        grid.target(tickedAt: now(), earlyCallback: earlyCallback)
    }

    /// The frame about to render shows input that occurred at `timestamps`.
    package func noteFrameInput(_ timestamps: [UInt64]) {
        pendingInput.append(contentsOf: timestamps)
    }

    /// Request the next tick. A due surface has its tick already, and an
    /// armed one has its request outstanding.
    package func arm() {
        guard !isDue, callback == nil else { return }
        requestFrame()
        commitRequest()
    }

    /// Spend the current tick without presenting and ask for the next: a
    /// frame request and a commit that attaches nothing. The compositor
    /// completes it at the next repaint opportunity for the surface.
    package func requestTick() {
        guard isDue else { return }
        isDue = false
        pendingInput.removeAll()
        requestFrame()
        commitRequest()
    }

    /// The present about to commit takes the tick: queue a frame request and
    /// a presentation feedback request on the surface's pending state, so the
    /// present's own commit carries both. The feedback measures the frame
    /// against `targetNanoseconds`, the presentation it was rendered for.
    package func willPresent(aimingAt targetNanoseconds: UInt64?) {
        var presentingTarget = nextTarget()
        if let targetNanoseconds { presentingTarget.presentationNanoseconds = targetNanoseconds }
        let input = pendingInput
        pendingInput.removeAll()
        isDue = false
        presentingFeedback = false
        requestFrame()
        guard let presentation else { return }
        do {
            let feedback = try presentation.feedback(surface: surface)
            try feedback.installListener(self)
            feedbacks.append((feedback, presentingTarget, input))
            presentingFeedback = true
        } catch {
            NucleusLogger(subsystem: "window-client-frame-clock").error(
                "presentation feedback request failed: \(error)")
        }
    }

    /// The present never reached the compositor: the surface is due again.
    /// A later commit may still carry the abandoned requests; their events
    /// then arrive on destroyed proxies and are ignored.
    package func presentFailed() {
        callback = nil
        if presentingFeedback {
            pendingInput.insert(contentsOf: feedbacks.removeLast().input, at: 0)
        }
        presentingFeedback = false
        isDue = true
    }

    /// Forget every outstanding request: the surface is going away.
    package func disarm() {
        callback = nil
        feedbacks.removeAll()
        pendingInput.removeAll()
        isDue = false
    }

    private func requestFrame() {
        guard callback == nil else { return }
        do {
            let callback = try surface.frame()
            try callback.installListener(self)
            self.callback = callback
        } catch {
            NucleusLogger(subsystem: "window-client-frame-clock").error(
                "frame request failed: \(error)")
        }
    }

    private func commitRequest() {
        do {
            try surface.commit()
        } catch {
            callback = nil
            isDue = true
        }
    }

    private func takeFeedback(
        _ proxy: WaylandBorrowedProxy<WpPresentationFeedbackClient>
    ) -> (target: FrameTarget, input: [UInt64])? {
        guard let index = feedbacks.firstIndex(where: { $0.proxy.identity == proxy.identity })
        else { return nil }
        let feedback = feedbacks.remove(at: index)
        if feedbacks.isEmpty { earlyCallback = nil }
        return (feedback.target, feedback.input)
    }
}

extension NucleusSurfaceFrameClock: WlCallbackEvents {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    package func done(
        _ proxy: WaylandBorrowedProxy<WlCallbackClient>,
        callback_data callbackData: UInt32
    ) {
        guard let callback, callback.identity == proxy.identity else { return }
        self.callback = nil
        presentingFeedback = false
        earlyCallback = feedbacks.isEmpty ? nil : now()
        isDue = true
        onTick?(nextTarget())
    }
}

extension NucleusSurfaceFrameClock: WpPresentationFeedbackEvents {
    package func syncOutput(
        _ proxy: WaylandBorrowedProxy<WpPresentationFeedbackClient>,
        output: WaylandBorrowedProxy<WlOutputClient>
    ) {}

    // swift-format-ignore: AlwaysUseLowerCamelCase
    package func presented(
        _ proxy: WaylandBorrowedProxy<WpPresentationFeedbackClient>,
        tv_sec_hi: UInt32, tv_sec_lo: UInt32, tv_nsec: UInt32, refresh: UInt32,
        seq_hi: UInt32, seq_lo: UInt32, flags: WpPresentationFeedbackKind
    ) {
        guard let (target, input) = takeFeedback(proxy) else { return }
        let seconds = UInt64(tv_sec_hi) << 32 | UInt64(tv_sec_lo)
        let presented = seconds &* 1_000_000_000 &+ UInt64(tv_nsec)
        // Version 3 can advertise a nominal interval without promising
        // either a fixed grid or client-driven variable refresh.
        let variable = flags.contains(.variableRate)
        let known = (presentation?.version ?? 0) < 3 || flags.contains(.fixedRate) || variable
        if grid.presented(
            at: presented, refreshNanoseconds: known ? UInt64(refresh) : 0,
            variableRate: variable, target: target)
        {
            missedFrames &+= 1
        }
        inputLatency.presented(input, atNanoseconds: presented)
    }

    /// A discarded frame never reached the display, so the grid keeps the
    /// frames that did.
    package func discarded(_ proxy: WaylandBorrowedProxy<WpPresentationFeedbackClient>) {
        _ = takeFeedback(proxy)
    }
}
#endif
