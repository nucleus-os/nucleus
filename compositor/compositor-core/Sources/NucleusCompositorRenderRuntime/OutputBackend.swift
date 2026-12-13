package import NucleusCompositorRendererLinux
package import NucleusCompositorServer
package import NucleusRenderer

/// Where an attached output sits in the desktop and how it is driven.
package struct OutputAttachment: Sendable, Equatable {
    /// The timing the output is driven at; changing it takes a modeset.
    package var mode: OutputModeChoice
    package var logicalX: Double
    package var logicalY: Double
    package var logicalWidth: Double
    package var logicalHeight: Double
    package var fractionalScale: Double
    /// The requested variable-refresh state; nil leaves the backend's default.
    package var adaptiveSync: Bool?
    /// How the display shows color, which its final pass converts into.
    package var color: OutputColorState

    package init(
        mode: OutputModeChoice,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double, adaptiveSync: Bool?, color: OutputColorState
    ) {
        self.color = color
        self.mode = mode
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.fractionalScale = fractionalScale
        self.adaptiveSync = adaptiveSync
    }
}

/// Evidence for one requested target. A missing binding or renderer has
/// no generation or revision to acknowledge.
package struct OutputAttempt: Sendable, Equatable {
    package var generation: UInt64?
    package var targetNs: UInt64
    package var revision: UInt64?
    package var outcome: OutputRenderOutcome
    package var promotionRejected = false
}

/// One frame a backend accepted for an output.
package struct OutputSubmission: Sendable, Equatable {
    package var outputID: UInt64
    package var outputGeneration: UInt64
    package var submissionID: UInt64
    /// The client surfaces the frame samples, whose commits it shows.
    package var sampledClientSurfaceIDs: [UInt64]
    /// Whether a client buffer went to the screen without composition.
    package var directScanout: Bool
    /// GPU pipelines compiled while composing the frame: each one a compile
    /// the frame waited on.
    package var compiledPipelines: UInt64

    package init(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64,
        sampledClientSurfaceIDs: [UInt64], directScanout: Bool, compiledPipelines: UInt64
    ) {
        self.outputID = outputID
        self.outputGeneration = outputGeneration
        self.submissionID = submissionID
        self.sampledClientSurfaceIDs = sampledClientSurfaceIDs
        self.directScanout = directScanout
        self.compiledPipelines = compiledPipelines
    }
}

/// A submitted frame reaching the screen.
package struct OutputPresentation: Sendable, Equatable {
    package var outputID: UInt64
    package var outputGeneration: UInt64
    package var submissionID: UInt64
    /// When the frame became visible, on `CLOCK_MONOTONIC`.
    package var presentationNs: UInt64
    package var sequence: UInt64
    /// Whether the presentation was timed by variable refresh rather than the
    /// mode's fixed rate.
    package var variableRefresh: Bool
    /// When the frame was ready to flip: its commit, or the completion of
    /// its render if later. Nil when the backend cannot tell.
    package var readyNs: UInt64?

    package init(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64,
        presentationNs: UInt64, sequence: UInt64, variableRefresh: Bool, readyNs: UInt64?
    ) {
        self.outputID = outputID
        self.outputGeneration = outputGeneration
        self.submissionID = submissionID
        self.presentationNs = presentationNs
        self.sequence = sequence
        self.variableRefresh = variableRefresh
        self.readyNs = readyNs
    }
}

/// Where a backend reports each submitted frame's outcome: presented, or
/// discarded because no usable presentation time exists for it.
@MainActor
package protocol OutputPresentationSink: AnyObject {
    /// The binding that lacked a writable slot can now accept work.
    func outputReady(outputID: UInt64, generation: UInt64)
    func outputSubmitted(_ submission: OutputSubmission)
    func outputPresented(_ presentation: OutputPresentation)
    func outputPresentationDiscarded(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64)
    /// A commit of the cursor plane alone flipped at `presentationNs`, as
    /// the output's presentation `sequence`.
    func outputCursorPresented(outputID: UInt64, presentationNs: UInt64, sequence: UInt64)
}

/// The source of a session's outputs: their hardware facts, how they attach
/// and retire, and the frames presented on them. The DRM backend drives a
/// seat's connectors; the virtual backend declares outputs for tests and
/// headless runs. The output topology owner works only through this contract,
/// and every output's clock reads the backend's time.
@MainActor
package protocol OutputBackend: CursorPlane {
    /// The backend's time on `CLOCK_MONOTONIC`: the session's, or a test's
    /// stepped time. The composition installs it as the layout's.
    var time: DesktopTimeSource { get }
    /// Discover every connected output without changing what is applied.
    func proposeTopology() -> OutputTopologyProposal?
    /// Retire `outputIDs` from presentation, all or none.
    func retire(_ outputIDs: Set<UInt64>) -> RendererRetirementResult
    /// Attach one output of the current proposal: a modeset.
    func attach(_ output: ConnectedOutput, _ attachment: OutputAttachment)
        throws(OutputAttachFailure)
    /// Move or rescale an attached output, or change its variable-refresh
    /// preference, without a modeset. Returns false when it is not attached.
    func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool
    /// Make the proposal's attached outputs current and report the exact
    /// live bindings after confirmed retirement.
    func commit(generation: UInt64, appliedOutputIDs: Set<UInt64>) -> [UInt64: UInt64]
    /// Whether the output is driving variable refresh.
    func adaptiveSyncEnabled(outputID: UInt64) -> Bool
    /// While the session is locked, the context ids each output may show over
    /// an opaque ground; nil composes everything.
    func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?)
    /// Render and submit a frame on each output in `presentations` that has
    /// something new to show, each aimed at its target presentation time.
    /// Return one result per requested output. Only accepted frames
    /// additionally report their sampled commits through the sink.
    func renderOutputs(_ presentations: [UInt64: UInt64]) -> [UInt64: OutputAttempt]
    /// Where submitted frames report. Held weakly.
    var presentationSink: (any OutputPresentationSink)? { get set }
}
