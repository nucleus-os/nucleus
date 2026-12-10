internal import NucleusRenderModel
internal import NucleusCompositorServer  // private framework implementation
import Tracy

/// Per-output frame-demand orchestration — the Swift owner of frame demand.
///
/// It asks each output's clock for frames and reads "why another frame is
/// needed" from the retained tree's animation and presentation state.
@MainActor
package final class DisplayFrameDemand {
    private unowned let server: NucleusCompositorServer
    private unowned let store: RetainedTreeStore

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

    /// Ask every output for a frame while the tree animates, and until each
    /// has presented the tree's latest values, so an animation that completes
    /// on one output's frame reaches the others.
    func sync() {
        guard server.outputAvailability == .available,
            store.hasActiveAnimations || store.presentDirty
        else { return }
        for display in server.layout.displays {
            display.requestRedraw(.animation)
        }
    }

    func didSubmit(_ display: Display) {
        Trace.frameMarkStart(frameRangeName(display))
        plotClock(display)
    }

    /// Plot a flip against the vblank its frame aimed at; a frame that
    /// presented a refresh or more late missed it.
    func didPresent(_ display: Display, presentationNs: UInt64, targetNs: UInt64?) {
        Trace.frameMarkEnd(frameRangeName(display))
        if let targetNs {
            let errorNs = Int64(bitPattern: presentationNs) - Int64(bitPattern: targetNs)
            Trace.plot(plotName(display, "target_error_ms"), Double(errorNs) / 1_000_000.0)
        }
        plotClock(display)
    }

    private func plotClock(_ display: Display) {
        let clock = display.clock
        Trace.plot(plotName(display, "lead_ms"), Double(clock.leadNs) / 1_000_000.0)
        Trace.plot(
            plotName(display, "composition_cost_ms"),
            Double(clock.compositionCostNs) / 1_000_000.0)
        Trace.plot(plotName(display, "refresh_interval_ms"), Double(clock.refreshNs) / 1_000_000.0)
        Trace.plot(plotName(display, "missed_frames"), clock.missedFrames)
    }

    private func plotName(_ display: Display, _ metric: String) -> String {
        "swift.frame.\(display.name).\(metric)"
    }

    private func frameRangeName(_ display: Display) -> String {
        "swift.frame.\(display.name)"
    }
}
