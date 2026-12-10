package import NucleusAppHostBundle
package import NucleusCompositorRenderRuntime
package import NucleusCompositorServer
package import NucleusCompositorWaylandRuntime
package import NucleusCompositorWindowManager
package import NucleusCompositorWindowScene
package import NucleusConfig
import NucleusRenderHost
package import NucleusRenderModel

/// The desktop the compositor shows, over one output backend.
///
/// It owns the retained layer tree, the window server and manager, the
/// Wayland runtime, the output topology, and frame demand, and it is where
/// every output's submissions and presentations report. The render server
/// builds it over the DRM backend; tests build the same graph over the
/// virtual backend, so what a test observes is what a session does.
@MainActor
package final class Desktop<Backend: OutputBackend> {
    package let resourceHost: SwiftResourceHost
    package let store: RetainedTreeStore
    package let hostBundle: NucleusAppHostBundle
    package let sceneAuthor: WindowSceneAuthor
    package let server: NucleusCompositorServer
    package let windowManager: WindowManager
    package let wayland: WaylandRuntime
    package let backend: Backend
    package let frameDemand: DisplayFrameDemand
    package let outputs: OutputTopology
    /// Called after each presentation an output reports.
    package var onPresentation: (() -> Void)?
    /// Log each due output's redraw reasons and whether it submitted.
    package var traceFrameDemand = false

    /// - Parameters:
    ///   - defaultScale: The fractional scale of an output nothing
    ///     configures.
    ///   - waylandDiagnostics: What the Wayland runtime traces.
    ///   - makeBackend: The output backend, given the server and the tree it
    ///     presents.
    package init(
        defaultScale: Double,
        waylandDiagnostics: WaylandRuntimeDiagnostics = WaylandRuntimeDiagnostics(),
        makeBackend: (NucleusCompositorServer, RetainedTreeStore) -> Backend
    ) {
        let resourceHost = SwiftResourceHost()
        let store = RetainedTreeStore(resourceHost: resourceHost)
        let hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
        let server = NucleusCompositorServer()
        let windowManager = WindowManager(server: server)
        let wayland = WaylandRuntime(
            server: server, windowManager: windowManager, diagnostics: waylandDiagnostics)
        let backend = makeBackend(server, store)
        let frameDemand = DisplayFrameDemand(server: server, store: store)
        self.resourceHost = resourceHost
        self.store = store
        self.hostBundle = hostBundle
        self.server = server
        self.windowManager = windowManager
        self.wayland = wayland
        self.backend = backend
        self.frameDemand = frameDemand
        sceneAuthor = WindowSceneAuthor {
            RenderCommitSink(
                store: store,
                resourceHost: resourceHost,
                runtimeHost: hostBundle.layersHost,
                requestFrame: { frameDemand.requestFrame() })
        }
        outputs = OutputTopology(
            defaultScale: defaultScale, server: server, windowManager: windowManager,
            backend: backend, frameDemand: frameDemand, waylandRuntime: wayland)
        backend.presentationSink = self
    }

    /// Activate the Wayland router and attach every connected output under
    /// `configuredOutputs`, advertising each as it attaches. Returns false
    /// when output discovery fails.
    package func activate(configuredOutputs: [OutputConfig]) -> Bool {
        wayland.activateRouter(author: sceneAuthor)
        wayland.installOutputManagementDelegate(self)
        return outputs.adoptConfiguration(configuredOutputs)
    }

    /// Author and submit a frame on every output whose redraw is queued and
    /// due by `nowNs`.
    ///
    /// - Parameters:
    ///   - frameBuildID: Identifies this frame build in each output's redraw
    ///     state.
    ///   - presentationNs: The presentation every frame targets; nil targets
    ///     each output's next refresh.
    ///   - outputIDs: The outputs that may render; nil means every output.
    ///   - prepare: Runs after the scene is authored and before the backend
    ///     renders, for state only that backend has.
    /// - Returns: Whether any output submitted.
    @discardableResult
    package func renderDueOutputs(
        nowNs: UInt64,
        frameBuildID: UInt64,
        presentationNs: UInt64? = nil,
        outputIDs: Set<UInt64>? = nil,
        prepare: (Backend) -> Void = { _ in }
    ) -> Bool {
        let due = server.layout.displays.filter { display in
            guard outputIDs?.contains(display.id) ?? true,
                case .queued = display.redrawState
            else { return false }
            return
                (display.displayLink.targetPresentNs()
                ?? display.displayLink.predictedPresentNs(0)) <= nowNs
        }
        guard !due.isEmpty else { return false }
        if traceFrameDemand {
            let demand = due.map { display -> String in
                if case .queued(let reasons) = display.redrawState {
                    return "\(display.id):0x\(String(reasons.rawValue, radix: 16))"
                }
                return "\(display.id):state-changed"
            }.joined(separator: ",")
            logRuntime("frame-demand: due=[\(demand)]")
        }
        // Each due output renders at the presentation its frame targets.
        var presentations: [UInt64: UInt64] = [:]
        for display in due {
            let target = presentationNs ?? display.displayLink.predictedPresentNs(0)
            presentations[display.id] = target
            _ = display.beginRedraw(frameBuildID: frameBuildID)
            display.noteSceneAuthorPass()
            if wayland.authorSceneFrame(outputId: display.id, predictedPresentNs: target) {
                display.requestRedraw(.animation)
            }
        }
        backend.setLockComposition(wayland.sessionLockComposition())
        prepare(backend)
        let submitted = backend.renderOutputs(presentations)
        if traceFrameDemand {
            logRuntime(
                "frame-demand: outputs=\(presentations.keys.sorted()) submitted=\(submitted)")
        }
        for display in due {
            display.redrawDidNotSubmit()
        }
        return submitted
    }
}

/// Each output's submitted frames fold into its `DisplayLink` present-id
/// accounting, the session-lock present ack, and the client-facing tick:
/// `wl_surface.frame` and `wp_presentation_feedback`. The `locked` security
/// invariant is confirmed by a real present here; the author-time blank
/// filter in the scene author is the other half.
extension Desktop: OutputPresentationSink {
    package func outputSubmitted(_ submission: OutputSubmission) {
        guard let display = server.layout.display(id: submission.outputID) else { return }
        display.redrawSubmitted(submissionID: submission.submissionID)
        frameDemand.willSubmit(display)
        display.noteFrameSubmitted()
        frameDemand.didSubmit(display)
        wayland.noteSubmitted(
            outputID: submission.outputID,
            outputGeneration: submission.outputGeneration,
            submissionID: submission.submissionID,
            targetPresentationNs: submission.targetPresentationNs,
            sampledIOSurfaceIDs: submission.sampledIOSurfaceIDs,
            directScanout: submission.directScanout)
    }

    package func outputPresented(_ presentation: OutputPresentation) {
        // The backend's presentation timestamp and sequence, never a
        // re-sampled wall clock, drive the DisplayLink ack, the session-lock
        // ack, and the client-facing tick.
        let outputID = presentation.outputID
        let display = server.layout.display(id: outputID)
        let predicted =
            display?.displayLink.predictedPresentNs(0) ?? presentation.presentationNs
        display?.noteFramePresented(presentationNs: presentation.presentationNs)
        display?.redrawPresented(submissionID: presentation.submissionID)
        if let display {
            frameDemand.didPresent(
                display, presentationNs: presentation.presentationNs,
                predictedPresentNs: predicted)
        }
        wayland.noteSessionLockPresented(outputID)
        // Under variable refresh the mode's rate is the panel's fastest.
        let refreshNs = UInt32(
            truncatingIfNeeded: display?.displayLink.refreshIntervalNs ?? 16_666_666)
        wayland.notePresented(
            outputID, presentation.outputGeneration, presentation.submissionID,
            presentation.presentationNs, refreshNs, presentation.sequence,
            variableRefresh: presentation.variableRefresh)
        onPresentation?()
    }

    package func outputPresentationDiscarded(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64
    ) {
        if let display = server.layout.display(id: outputID) {
            display.redrawPresented(submissionID: submissionID)
            // The flip itself completed, but its timestamp was unusable. Close
            // scheduler bookkeeping without advancing the presentation
            // timeline from an invalid clock sample.
            display.inFlightPresentID = 0
            frameDemand.requestFrame(outputID: outputID, reason: .surfaceDamage)
        }
        wayland.discardSubmitted(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID)
    }
}

/// A display configuration that arrived over the wire applies through the
/// output topology owner, which validates it against every connected output
/// and applies it atomically.
extension Desktop: OutputManagementDelegate {
    package func outputConfigurationRejection(
        _ requests: [OutputConfigurationRequest]
    ) -> OutputConfigurationRejection? {
        outputs.rejection(requests)
    }

    package func applyOutputConfiguration(_ requests: [OutputConfigurationRequest]) -> Bool {
        outputs.apply(requests)
    }
}
