internal import CompositorRenderRuntime
internal import RenderModel
internal import CompositorServer  // private framework implementation
import Tracy

/// Per-output frame-demand orchestration — the Swift owner of frame demand.
///
/// It asks each output's clock for frames and reads "why another frame is
/// needed" from the retained tree's animation and presentation state.
@MainActor
package final class DisplayFrameDemand {
    private let server: BitmeadowCompositorServer
    private let store: RetainedTreeStore
    private var scenes: [UInt64: OutputSceneDemand] = [:]

    init(
        server: BitmeadowCompositorServer,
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

    /// Motion outside every output still owes its producer a final value.
    /// Only that lifecycle deadline can wake the loop, with no frame due.
    private(set) var hiddenEndNs: UInt64?

    func invalidateScene() {
        scenes.removeAll()
    }

    /// Record changes before the first publication drains them. Each
    /// binding remembers the most recent revision it must actually render.
    func observeScene() {
        let displays = server.layout.displays
        guard displays.count > 1 else {
            if !scenes.isEmpty { invalidateScene() }
            return
        }
        for id in scenes.keys where server.layout.display(id: id) == nil {
            scenes[id] = nil
        }
        for display in displays {
            scenes[display.id, default: OutputSceneDemand()].observe(store, on: display)
        }
    }

    func armAnimations() {
        hiddenEndNs = nil
        settlePresented()
        guard server.outputAvailability == .available,
            store.hasActiveAnimations || store.presentDirty
        else { return }
        observeScene()
        let displays = server.layout.displays
        if store.hasActiveAnimations, let first = displays.first, !scenes.isEmpty,
            !scenes.values.contains(where: \.animating)
        {
            // Begin or finish hidden tracks without asking a display for a
            // submission. Recheck the final values before acknowledging them.
            store.prepareFrame(atPresentationNs: first.now())
            observeScene()
            hiddenEndNs = store.nextAnimationEndNanoseconds
        }
        let active = store.hasActiveAnimations
        let begin = active ? store.nextAnimationStartNanoseconds : 0
        for display in displays where display.clock.composing == nil {
            let scene = scenes[display.id]
            if let scene {
                display.clock.acknowledgeUnchanged(
                    through: store.revision, lastChange: scene.lastChange)
            }
            var reasons: RedrawReasons = []
            if active && (scene?.animating ?? true) {
                let now = display.now()
                if begin > display.clock.target(composingNoEarlierThan: now) {
                    display.clock.wake(atNs: display.clock.startForTarget(begin), nowNs: now)
                } else {
                    reasons.insert(.animation)
                }
            }
            if display.clock.acknowledgedRevision != store.revision { reasons.insert(.scene) }
            if !reasons.isEmpty { display.requestRedraw(reasons) }
        }
        settlePresented()
    }

    func didSubmit(_ display: Display) {
        Trace.frameMarkStart(frameRangeName(display))
        plotClock(display)
    }

    /// Ownership returns once. Measure readiness even without visibility.
    func didComplete(_ display: Display, timing: FrameTiming?) {
        Trace.frameMarkEnd(frameRangeName(display))
        if let timing, let readyNs = timing.readyNs {
            Trace.plot(
                plotName(display, "ready_slack_ns"),
                Int64(bitPattern: timing.targetNs) - Int64(bitPattern: readyNs))
        }
        plotClock(display)
    }

    /// Matched visibility can arrive after a newer request has started.
    func didPresent(_ display: Display, atNs active: UInt64, timing: FrameTiming) {
        Trace.plot(
            plotName(display, "target_error_ns"),
            Int64(bitPattern: active) - Int64(bitPattern: timing.targetNs))
        Trace.plot(plotName(display, "missed_frames"), display.clock.missedFrames)
    }

    private func plotClock(_ display: Display) {
        let clock = display.clock
        Trace.plot(plotName(display, "lead_ns"), clock.leadNs)
        Trace.plot(plotName(display, "composition_cost_ns"), clock.compositionCostNs)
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
