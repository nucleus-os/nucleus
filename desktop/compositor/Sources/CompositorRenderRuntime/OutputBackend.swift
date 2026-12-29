package import CompositorDisplayPlanning
package import NucleusGraphics
package import NucleusRendering
package import FramePlanning
package import CompositorRendererLinux
package import CompositorServer
package import RenderModel

/// One binding's view of the model. Retain neither a publication nor a
/// request. The clock alone knows how far that binding has caught up.
@MainActor
package struct OutputSceneDemand {
    private var coverage = FrameDemand()
    package init() {}

    package var animating: Bool { coverage.animating }
    package var lastChange: UInt64 { coverage.lastChange }

    package mutating func observe(_ store: RetainedTreeStore, on display: Display) {
        let rect = display.logicalRect
        let size = display.pixelSize
        let target = RenderTargetAssembly.make(
            .init(
                outputId: display.id,
                logicalRect: .init(x: rect.x, y: rect.y, width: rect.width, height: rect.height),
                pixelSize: .init(width: size.width, height: size.height),
                fractionalScale: display.fractionalScale))
        coverage.update(store.tree, revision: store.revision, target: target)
    }
}

/// One frame the desktop asks a backend to show on one output. It carries the
/// binding it is for, the presentation it aims at, and everything it shows
/// but the pixels of client images, so a frame and its reply mean the same
/// whenever they come.
///
/// Client images reach the renderer through `CompositorRenderService`, in one
/// order with these requests: a frame shows every image the desktop sent
/// before asking for it and none it sent after.
package struct OutputFrameRequest: Sendable {
    package let id: FrameRequestID
    package let outputID: UInt64
    /// The binding the frame is for. A backend that replaced it answers
    /// `.failed(.unavailable)`.
    package let outputGeneration: UInt64
    /// When the frame should present, on `CLOCK_MONOTONIC`.
    package let targetNs: UInt64
    package let bounds: PresentationBounds
    /// The scene the frame shows, with the lock composition that limits it.
    /// Holding it leases its revision.
    package let publication: ScenePublication
    /// The cursor over that scene; nil when the output shows none.
    package let cursor: OutputCursor?
    /// Night light and any gamma ramp, which adjust the scene's colors and
    /// those of a cursor drawn into it.
    package let colorAdjustment: OutputColorAdjustment
    /// The fullscreen client a display with planes may show by itself, and
    /// what stands in its way.
    package let scanout: ScanoutCandidate?

    package init(
        id: FrameRequestID, outputID: UInt64, outputGeneration: UInt64, targetNs: UInt64,
        bounds: PresentationBounds = .init(),
        publication: ScenePublication, cursor: OutputCursor?,
        colorAdjustment: OutputColorAdjustment, scanout: ScanoutCandidate?
    ) {
        self.id = id
        self.outputID = outputID
        self.outputGeneration = outputGeneration
        self.targetNs = targetNs
        self.bounds = bounds
        self.publication = publication
        self.cursor = cursor
        self.colorAdjustment = colorAdjustment
        self.scanout = scanout
    }
}

/// The one answer to a frame request.
package struct OutputFrameReply: Sendable, Equatable {
    package enum Result: Sendable, Equatable {
        /// The display accepted a frame; its flip or discard follows.
        case submitted(OutputSubmission)
        /// The output already shows what the frame would.
        case unchanged
        /// The binding cannot take work yet; `outputReady` follows with this
        /// request once it can.
        case blocked
        /// The display refused the composed frame.
        case rejected
        /// No frame was made.
        case failed(OutputRenderOutcome.Failure)
    }

    package let request: FrameRequestID
    package let result: Result
    /// The copies a submitted or unchanged frame took; nil for none. A copy a
    /// frame took whose reply is any other fails.
    package let copies: RenderTakenCopies?
    /// What an output with planes decided about scanning a client buffer out.
    package let decision: ScanoutDecision?

    package init(
        request: FrameRequestID, result: Result, copies: RenderTakenCopies? = nil,
        decision: ScanoutDecision? = nil
    ) {
        self.request = request
        self.result = result
        self.copies = copies
        self.decision = decision
    }
}

/// One frame a backend accepted for an output.
package struct OutputSubmission: Sendable, Equatable {
    package let id: DisplaySubmissionID
    package var outputID: UInt64 { id.outputID }
    package var outputGeneration: UInt64 { id.outputGeneration }
    package var submissionID: UInt64 { id.serial }
    /// When the display accepted the frame, on `CLOCK_MONOTONIC`.
    package var acceptedNs: UInt64
    /// One entry per view of a surface in the accepted image.
    package var contributions: [FrameContribution]
    package var frameSerial: UInt64?
    package var renderNode: String?
    package var displayNode: String?
    package var directScanout: Bool { contributions.first?.path == .direct }
    /// GPU pipelines compiled while composing the frame: each one a compile
    /// the frame waited on.
    package var compiledPipelines: UInt64

    package init(
        id: DisplaySubmissionID, acceptedNs: UInt64,
        contributions: [FrameContribution], compiledPipelines: UInt64
    ) {
        self.id = id
        self.acceptedNs = acceptedNs
        self.contributions = contributions
        self.compiledPipelines = compiledPipelines
    }
}

/// A submitted frame reaching the screen.
package struct OutputPresentation: Sendable, Equatable {
    package let id: DisplaySubmissionID
    package var outputID: UInt64 { id.outputID }
    package var outputGeneration: UInt64 { id.outputGeneration }
    package var submissionID: UInt64 { id.serial }
    /// When the frame showed, on `CLOCK_MONOTONIC`.
    package var presentationNs: UInt64
    /// Flip order for observers and recordings.
    package var sequence: UInt64
    /// Vertical retrace counter for presentation feedback, when known.
    package var refreshCount: UInt64?
    /// When the output refreshes from here on.
    package var timeline: RefreshTimeline
    /// Whether the presentation was timed by variable refresh rather than the
    /// mode's fixed rate.
    package var variableRefresh: Bool { timeline.isVariable }
    package var hardwareFlip: Bool
    /// Nothing told when the frame showed: `presentationNs` is when the display
    /// heard that its commit completed.
    package var receiptOnly: Bool
    /// When the frame was ready to commit: its offer to the display, or the
    /// completion of its render if later. Nil when the backend cannot tell.
    package var readyNs: UInt64?
    /// Work to submit the ready image, excluding any wait for the display.
    package var commitWorkNs: UInt64
    /// Where the cursor plane shows the cursor from this flip on; nil where
    /// it shows none.
    package var cursor: CursorPlace?

    package init(
        id: DisplaySubmissionID,
        presentationNs: UInt64, sequence: UInt64, refreshCount: UInt64?,
        timeline: RefreshTimeline, hardwareFlip: Bool,
        readyNs: UInt64?, commitWorkNs: UInt64 = 0, cursor: CursorPlace? = nil,
        receiptOnly: Bool = false
    ) {
        self.id = id
        self.presentationNs = presentationNs
        self.sequence = sequence
        self.refreshCount = refreshCount
        self.timeline = timeline
        self.hardwareFlip = hardwareFlip
        self.receiptOnly = receiptOnly
        self.readyNs = readyNs
        self.commitWorkNs = commitWorkNs
        self.cursor = cursor
    }
}

/// A commit of a cursor plane alone reaching the screen.
package struct OutputCursorPresentation: Sendable, Equatable {
    package var outputID: UInt64
    /// When the plane showed it, on `CLOCK_MONOTONIC`, or where nothing told
    /// that, when the display heard that its commit completed.
    package var presentationNs: UInt64
    package var sequence: UInt64
    /// When the output refreshes from here on.
    package var timeline: RefreshTimeline
    /// Where the plane shows the cursor; nil where it hides it.
    package var place: CursorPlace?

    package init(
        outputID: UInt64, presentationNs: UInt64, sequence: UInt64, timeline: RefreshTimeline,
        place: CursorPlace?
    ) {
        self.outputID = outputID
        self.presentationNs = presentationNs
        self.sequence = sequence
        self.timeline = timeline
        self.place = place
    }
}

/// Where a backend reports: one reply to each frame request, then for each
/// submitted frame a completion followed by ordered presentation feedback,
/// or a discard if it never flipped. A commit of a cursor plane alone is
/// submitted and then presented, or it is discarded.
///
/// The reports on one output arrive in the order the backend made them.
/// Nothing orders two outputs' reports, or a report against what the desktop
/// does meanwhile: a reply can arrive after its output's binding is replaced,
/// its scene superseded, or its lock authority revoked.
@MainActor
package protocol OutputPresentationSink: AnyObject {
    func outputReplied(_ reply: OutputFrameReply)
    /// The binding that blocked `request` can now accept work.
    func outputReady(outputID: UInt64, request: FrameRequestID)
    /// Release the scheduling slot. Client feedback follows independently.
    func outputCompleted(_ completion: OutputPresentation)
    func outputPresented(_ presentation: OutputPresentation)
    func outputPresentationDiscarded(_ id: DisplaySubmissionID)
    /// The output's display flipped its cursor plane alone.
    func outputCursorPresented(_ presentation: OutputCursorPresentation)
    /// The output's cursor plane refused the image the desktop authorized,
    /// which only a frame shows from now on.
    func outputCursorRefused(outputID: UInt64)
}

/// The source of a session's outputs: their hardware facts, how they attach
/// and retire, and the frames presented on them. The DRM backend drives a
/// seat's connectors; the virtual backend declares outputs for tests and
/// headless runs. The output topology owner works only through this contract,
/// and every output's clock reads the backend's time.
///
/// `configure`, `attach` and `retire` need the renderer or the display, which
/// answer when they are done. The desktop runs meanwhile, so the owner asks
/// for one change at a time and asks for no frame on the outputs it changes. A
/// pause or a shutdown does not wait for a change: the change then fails.
@MainActor
package protocol OutputBackend: DisplayPlanes {
    /// The backend's time on `CLOCK_MONOTONIC`: the session's, or a test's
    /// stepped time. The composition installs it as the layout's.
    var time: DesktopTimeSource { get }
    /// Discover every connected output without changing what is applied. The
    /// backend may read its devices meanwhile, away from the main actor.
    func proposeTopology() async -> OutputTopologyProposal?
    /// Validate the entire display request, and apply it unless `testing`.
    /// `.draining` changed nothing: an output to replace still shows its last
    /// frame, and the request can be made again once that flipped.
    func configure(_ changes: OutputDeviceChanges, testing: Bool) async -> RendererRetirementResult
    /// Retire `outputIDs` from presentation, all or none. `.draining` retired
    /// none yet: one of them still shows its last frame, and the outputs can
    /// be retired once that flipped.
    func retire(_ outputIDs: Set<UInt64>) async -> RendererRetirementResult
    /// Attach one output of the current proposal: a modeset.
    func attach(
        _ output: ConnectedOutput, _ attachment: OutputAttachment
    ) async throws(OutputAttachFailure)
    /// Move or rescale an attached output, or change its variable-refresh
    /// preference, without a modeset. Returns false when it is not attached.
    func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool
    /// Make the proposal's attached outputs current and report the exact
    /// live bindings after confirmed retirement. The backend may then let go
    /// of the devices that show no output.
    func commit(generation: UInt64, appliedOutputIDs: Set<UInt64>) async -> [UInt64: UInt64]
    /// Whether the output is driving variable refresh.
    func adaptiveSyncEnabled(outputID: UInt64) -> Bool
    /// Render `request`'s scene and submit the frame if it shows anything new.
    /// The sink gets exactly one reply, before or after this returns.
    func render(_ request: OutputFrameRequest)
    /// The scene had no room to publish a revision for the next request: let
    /// go of any the backend keeps only to compare with.
    func releaseSceneBaseline()
    /// Where frames report. Held weakly.
    var presentationSink: (any OutputPresentationSink)? { get set }
}
