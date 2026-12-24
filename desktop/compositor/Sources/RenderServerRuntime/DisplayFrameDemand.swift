internal import RenderModel
internal import CompositorServer  // private framework implementation
import Tracy

/// Per-output frame-demand orchestration — the Swift owner of frame demand.
///
/// It asks each output's clock for frames and reads "why another frame is
/// needed" from the retained tree's animation and presentation state.
@MainActor
package final class DisplayFrameDemand {
    private let server: NucleusCompositorServer
    private let store: RetainedTreeStore

    init(
        server: NucleusCompositorServer,
        store: RetainedTreeStore
    ) {
        self.server = server
        self.store = store
    }

    /// Mark a one-shot frame need on every output.
    func requestFrame(reason: RedrawReasons = .surfaceDamage) {
        guard server.outputAvailability == .available else { return }
        for display in server.layout.displays {
            display.requestRedraw(reason)
        }
    }

    /// Mark a one-shot frame need on `outputID`; falls back to every output when
    /// the id is not a known output.
    func requestFrame(
        outputID: UInt64,
        reason: RedrawReasons = .surfaceDamage
    ) {
        guard server.outputAvailability == .available else { return }
        if let display = server.layout.display(id: outputID) {
            display.requestRedraw(reason)
        } else {
            requestFrame(reason: reason)
        }
    }

    func suspendForNoOutputs() {
        for display in server.layout.displays {
            display.suspendRedraws()
        }
    }

    func resumeForOutputs() {
        for display in server.layout.displays {
            display.resumeRedraws()
        }
    }

    /// Settle the tree once every output shows its latest revision, which
    /// ends the transactions that waited for it. Without an output nothing
    /// has been shown.
    func settlePresented() {
        let displays = server.layout.displays
        guard store.presentDirty, !displays.isEmpty,
            displays.allSatisfy({ $0.clock.acknowledgedRevision == store.revision })
        else { return }
        store.markPresented()
    }

    /// Ask every output for a frame while the tree animates, and until each
    /// has presented the tree's latest values, so an animation that completes
    /// on one output's frame reaches the others. What a frame being composed
    /// will show is known at its reply.
    func armAnimations() {
        // An output that left may have been the last one behind.
        settlePresented()
        guard server.outputAvailability == .available,
            store.hasActiveAnimations || store.presentDirty
        else { return }
        for display in server.layout.displays
        where display.clock.composing == nil {
            var reasons: RedrawReasons = store.hasActiveAnimations ? .animation : []
            if display.clock.acknowledgedRevision != store.revision { reasons.insert(.scene) }
            if !reasons.isEmpty { display.requestRedraw(reasons) }
        }
    }

    func didSubmit(_ display: Display) {
        Trace.frameMarkStart(frameRangeName(display))
        plotClock(display)
    }

    /// Plot a flip against the vblank its frame aimed at; a frame that
    /// presented a refresh or more late missed it. The slack is how long
    /// before that vblank the frame was ready: negative says its cost was
    /// predicted too low, positive on a miss says the display held it.
    func didPresent(_ display: Display, presentationNs: UInt64?, timing: FrameTiming?) {
        Trace.frameMarkEnd(frameRangeName(display))
        if let timing {
            let targetNs = Int64(bitPattern: timing.targetNs)
            if let presentationNs {
                Trace.plot(
                    plotName(display, "target_error_ns"),
                    Int64(bitPattern: presentationNs) - targetNs)
            }
            if let readyNs = timing.readyNs {
                Trace.plot(
                    plotName(display, "ready_slack_ns"), targetNs - Int64(bitPattern: readyNs))
            }
        }
        plotClock(display)
    }

    private func plotClock(_ display: Display) {
        let clock = display.clock
        Trace.plot(plotName(display, "lead_ns"), clock.leadNs)
        Trace.plot(plotName(display, "composition_cost_ns"), clock.compositionCostNs)
        Trace.plot(plotName(display, "admission_cost_ns"), clock.admissionCostNs)
        Trace.plot(plotName(display, "refresh_interval_ns"), clock.refreshNs)
        Trace.plot(plotName(display, "missed_frames"), clock.missedFrames)
    }

    private func plotName(_ display: Display, _ metric: String) -> String {
        "swift.frame.\(display.name).\(metric)"
    }

    private func frameRangeName(_ display: Display) -> String {
        "swift.frame.\(display.name)"
    }
}
