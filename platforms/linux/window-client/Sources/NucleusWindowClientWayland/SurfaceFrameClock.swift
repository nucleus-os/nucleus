#if os(Linux)
package import NucleusPresentation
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
    private var due = true
    private var attachment = WaylandSurfaceAttachment()
    package var isDue: Bool {
        due && feedbacks.count < 8 && surface.presentationPermit != nil
    }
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
    private var callbackUse: NucleusSurfaceUse?
    private var feedbacks:
        [(
            proxy: WaylandProxy<WpPresentationFeedbackClient>, target: FrameTarget,
            input: [UInt64], use: NucleusSurfaceUse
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

    isolated deinit { disarm() }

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
        guard !due, callback == nil else { return }
        commitRequest()
    }

    package func requestTick() {
        guard isDue else { return }
        pendingInput.removeAll()
        commitRequest()
    }

    /// The frame callback and feedback are part of the same request as the
    /// attachment. A refused batch cannot leave a request on a later commit.
    package func commitFrame(
        _ permit: WaylandSurfacePermit, use: NucleusSurfaceUse, aimingAt targetNanoseconds: UInt64?,
        completion: @escaping @MainActor (WaylandCommitOutcome) -> Void,
        encode: () throws(WaylandProxyError) -> Void
    ) throws(WaylandProxyError) {
        guard isDue, callback == nil else { throw .staleSurface }
        var target = nextTarget()
        if let targetNanoseconds { target.presentationNanoseconds = targetNanoseconds }
        do {
            try surface.submit(
                permit.forAttachment(attachment),
                completion: { [weak self] outcome in
                    use.submitted(outcome)
                    if outcome != .committed { self?.refused(use) }
                    completion(outcome)
                }
            ) { () throws(WaylandProxyError) in
                try requestFrame()
                callbackUse = use
                if let presentation {
                    let feedback = try presentation.feedback(surface: surface)
                    try feedback.installListener(self)
                    feedbacks.append((feedback, target, pendingInput, use))
                } else {
                    use.finishFeedback(.cancelled)
                }
                try encode()
            }
            pendingInput.removeAll()
            due = false
        } catch {
            use.submitted(.superseded)
            refused(use)
            throw error
        }
    }

    private func refused(_ use: NucleusSurfaceUse) {
        guard callbackUse === use else { return }
        callbackUse = nil
        callback = nil
        if let index = feedbacks.firstIndex(where: { $0.use === use }) {
            let feedback = feedbacks.remove(at: index)
            if !due { pendingInput.insert(contentsOf: feedback.input, at: 0) }
        }
        due = true
    }

    package func disarm() {
        attachment.detach()
        attachment = WaylandSurfaceAttachment()
        callback = nil
        callbackUse = nil
        for feedback in feedbacks { feedback.use.finishFeedback(.cancelled) }
        feedbacks.removeAll()
        pendingInput.removeAll()
        due = false
    }

    private func requestFrame() throws(WaylandProxyError) {
        let callback = try surface.frame()
        try callback.installListener(self)
        self.callback = callback
    }

    private func commitRequest() {
        guard let permit = surface.presentationPermit else { return }
        do {
            weak var request: WaylandProxy<WlCallbackClient>?
            try surface.submit(
                permit.forAttachment(attachment),
                completion: { [weak self] outcome in
                    guard outcome != .committed, let self, let request, callback === request else {
                        return
                    }
                    callback = nil
                    due = true
                }
            ) { () throws(WaylandProxyError) in
                try requestFrame()
                request = callback
            }
            due = false
        } catch {
            callback = nil
            due = true
        }
    }

    private func takeFeedback(
        _ proxy: WaylandBorrowedProxy<WpPresentationFeedbackClient>,
        outcome: NucleusSurfaceUse.Feedback
    ) -> (target: FrameTarget, input: [UInt64])? {
        guard let index = feedbacks.firstIndex(where: { $0.proxy.identity == proxy.identity })
        else { return nil }
        let feedback = feedbacks.remove(at: index)
        feedback.use.finishFeedback(outcome)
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
        callbackUse = nil
        earlyCallback = feedbacks.isEmpty ? nil : now()
        due = true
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
        guard let (target, input) = takeFeedback(proxy, outcome: .presented) else { return }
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
        _ = takeFeedback(proxy, outcome: .discarded)
    }
}
#endif
