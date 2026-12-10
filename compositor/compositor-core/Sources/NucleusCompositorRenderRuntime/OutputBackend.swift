package import NucleusCompositorRendererLinux

/// The hardware facts of one connected output, as a backend proposes it.
package struct OutputInfo: Sendable, Equatable {
    package let topologyGeneration: UInt64
    package let id: UInt64
    package let pixelWidth: UInt32
    package let pixelHeight: UInt32
    package let refreshMhz: Int32
    package let physicalWidthMM: Int32
    package let physicalHeightMM: Int32
    package let crtcID: UInt32
    package let primaryPlaneID: UInt32
    package let cursorPlaneID: UInt32

    package init(
        topologyGeneration: UInt64, id: UInt64, pixelWidth: UInt32, pixelHeight: UInt32,
        refreshMhz: Int32, physicalWidthMM: Int32, physicalHeightMM: Int32,
        crtcID: UInt32, primaryPlaneID: UInt32, cursorPlaneID: UInt32
    ) {
        self.topologyGeneration = topologyGeneration
        self.id = id
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshMhz = refreshMhz
        self.physicalWidthMM = physicalWidthMM
        self.physicalHeightMM = physicalHeightMM
        self.crtcID = crtcID
        self.primaryPlaneID = primaryPlaneID
        self.cursorPlaneID = cursorPlaneID
    }
}

/// Every connected output, discovered without changing what is applied.
package struct OutputTopologyProposal: Sendable, Equatable {
    package let generation: UInt64
    package let outputs: [OutputInfo]

    package init(generation: UInt64, outputs: [OutputInfo]) {
        self.generation = generation
        self.outputs = outputs
    }
}

/// Where an attached output sits in the desktop and how it is driven.
package struct OutputAttachment: Sendable, Equatable {
    package var logicalX: Double
    package var logicalY: Double
    package var logicalWidth: Double
    package var logicalHeight: Double
    package var fractionalScale: Double
    /// The requested variable-refresh state; nil leaves the backend's default.
    package var adaptiveSync: Bool?

    package init(
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double, adaptiveSync: Bool?
    ) {
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.fractionalScale = fractionalScale
        self.adaptiveSync = adaptiveSync
    }
}

/// One frame a backend accepted for an output.
package struct OutputSubmission: Sendable, Equatable {
    package var outputID: UInt64
    package var outputGeneration: UInt64
    package var submissionID: UInt64
    /// The client surfaces the frame samples, whose commits it shows.
    package var sampledIOSurfaceIDs: [UInt64]
    /// Whether a client buffer went to the screen without composition.
    package var directScanout: Bool

    package init(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64,
        sampledIOSurfaceIDs: [UInt64], directScanout: Bool
    ) {
        self.outputID = outputID
        self.outputGeneration = outputGeneration
        self.submissionID = submissionID
        self.sampledIOSurfaceIDs = sampledIOSurfaceIDs
        self.directScanout = directScanout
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

    package init(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64,
        presentationNs: UInt64, sequence: UInt64, variableRefresh: Bool
    ) {
        self.outputID = outputID
        self.outputGeneration = outputGeneration
        self.submissionID = submissionID
        self.presentationNs = presentationNs
        self.sequence = sequence
        self.variableRefresh = variableRefresh
    }
}

/// Where a backend reports each submitted frame's outcome: presented, or
/// discarded because no usable presentation time exists for it.
@MainActor
package protocol OutputPresentationSink: AnyObject {
    func outputSubmitted(_ submission: OutputSubmission)
    func outputPresented(_ presentation: OutputPresentation)
    func outputPresentationDiscarded(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64)
}

/// The source of a session's outputs: their hardware facts, how they attach
/// and retire, and the frames presented on them. The DRM backend drives a
/// seat's connectors; the virtual backend declares outputs for tests and
/// headless runs. The output topology owner works only through this contract.
@MainActor
package protocol OutputBackend: AnyObject {
    /// Discover every connected output without changing what is applied.
    func proposeTopology() -> OutputTopologyProposal?
    /// Retire `outputIDs` from presentation, all or none.
    func retire(_ outputIDs: Set<UInt64>) -> RendererRetirementResult
    /// Attach one output of the current proposal.
    func attach(_ output: OutputInfo, _ attachment: OutputAttachment) -> Bool
    /// Make the proposal's attached outputs current.
    func commit(generation: UInt64, appliedOutputIDs: Set<UInt64>)
    /// Whether the output is driving variable refresh.
    func adaptiveSyncEnabled(outputID: UInt64) -> Bool
    /// While the session is locked, the context ids each output may show over
    /// an opaque ground; nil composes everything.
    func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?)
    /// Render and submit a frame on each output in `presentations` that has
    /// something new to show, each aimed at its target presentation time.
    /// Returns whether any output submitted.
    func renderOutputs(_ presentations: [UInt64: UInt64]) -> Bool
    /// Where submitted frames report. Held weakly.
    var presentationSink: (any OutputPresentationSink)? { get set }
}
