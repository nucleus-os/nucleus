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
    var onAnimationDemand: (() -> Void)?

    init(
        server: NucleusCompositorServer,
        store: RetainedTreeStore
    ) {
        self.server = server
        self.store = store
    }

    /// A window transaction can start motion during the latch itself.
    /// Signal it before rendering, without waiting for the next loop turn.
    func sceneCommitted() {
        if server.outputAvailability == .available, store.hasActiveAnimations {
            onAnimationDemand?()
        }
        requestFrame()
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
    func armAnimations() {
        guard server.outputAvailability == .available,
            store.hasActiveAnimations || store.presentDirty
        else { return }
        for display in server.layout.displays
        where store.hasActiveAnimations || display.clock.acknowledgedRevision != store.revision {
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
            Trace.plot(plotName(display, "target_error_ns"), errorNs)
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
