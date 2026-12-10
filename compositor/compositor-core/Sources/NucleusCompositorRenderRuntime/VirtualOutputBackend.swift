import Glibc
internal import NucleusAppHostProtocols
package import NucleusCompositorRendererLinux
package import NucleusCompositorServer
package import NucleusRenderModel
package import NucleusRenderer
internal import NucleusTypes

/// Outputs declared from values, for tests and headless runs.
///
/// A test declares, changes, and removes outputs, and the output topology
/// owner sees them through the same contract as connectors. Brought up on a
/// render node, the backend composites each frame into an offscreen target
/// through the renderer a session uses, and a capture reads its pixels back.
/// Without one, each frame samples exactly what its frame plan composes: the
/// backend reports the client surfaces that plan reads, so frame callbacks
/// and presentation feedback still follow what a frame shows. Either way a
/// submitted frame presents when the backend's clock reaches its target: a
/// test steps the clock, a headless run drives it with monotonic time.
@MainActor
package final class VirtualOutputBackend: OutputBackend {
    /// An output's hardware, as a test declares it.
    package struct Output: Sendable, Equatable {
        package var id: UInt64
        /// The connector name; `Virtual-<id>` unless a test names it.
        package var name: String
        package var make: String
        package var model: String
        package var serial: String
        package var pixelWidth: UInt32
        package var pixelHeight: UInt32
        package var refreshMhz: Int32
        package var physicalWidthMM: Int32
        package var physicalHeightMM: Int32
        package var adaptiveSyncCapable: Bool

        package init(
            id: UInt64, name: String? = nil, make: String = "", model: String = "",
            serial: String = "", pixelWidth: UInt32, pixelHeight: UInt32,
            refreshMhz: Int32 = 60_000, physicalWidthMM: Int32 = 600,
            physicalHeightMM: Int32 = 340, adaptiveSyncCapable: Bool = false
        ) {
            self.id = id
            self.name = name ?? "Virtual-\(id)"
            self.make = make
            self.model = model
            self.serial = serial
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.refreshMhz = refreshMhz
            self.physicalWidthMM = physicalWidthMM
            self.physicalHeightMM = physicalHeightMM
            self.adaptiveSyncCapable = adaptiveSyncCapable
        }
    }

    private struct Attached {
        var output: ConnectedOutput
        var attachment: OutputAttachment
        var generation: UInt64
        /// The store revision this output last presented, nil before its
        /// first frame.
        var presentedRevision: UInt64?
        /// The frame submitted and not yet presented: its id and target.
        var inFlight: (submissionID: UInt64, targetNs: UInt64)?
        var sequence: UInt64 = 0
    }

    package weak var presentationSink: (any OutputPresentationSink)?
    private unowned let server: NucleusCompositorServer
    private let store: RetainedTreeStore
    /// The offscreen presenter frames composite through, once brought up on
    /// a render node.
    package private(set) var presenter: OffscreenPresenter?
    private var declared: [UInt64: Output] = [:]
    private var attached: [UInt64: Attached] = [:]
    private var applied: Set<UInt64> = []
    private var proposalGeneration: UInt64 = 0
    private var outputGeneration: UInt64 = 0
    private var nextSubmissionID: UInt64 = 1
    private var lockComposition: [UInt64: Set<UInt32>]?

    /// Outputs whose attach fails, as a connector that rejects its mode does.
    package var failingAttaches: Set<UInt64> = []
    /// What the next retirement reports; it then returns to `.complete`.
    package var nextRetirement: RendererRetirementResult = .complete
    /// The backend's clock, in nanoseconds on `CLOCK_MONOTONIC`.
    package private(set) var nowNs: UInt64 = 0
    /// How many times each output was attached: one modeset each.
    package private(set) var modesets: [UInt64: Int] = [:]

    /// - Parameters:
    ///   - server: The server whose render service a brought-up backend is.
    ///   - store: The retained tree whose frames this backend presents.
    package init(server: NucleusCompositorServer, store: RetainedTreeStore) {
        self.server = server
        self.store = store
    }

    /// Composite on the DRM render node at `path` from now on, making its
    /// renderer the server's render service. Returns false when the node
    /// has no usable Vulkan device or GBM.
    package func bringUp(
        renderNode path: String, resourceHost: SwiftResourceHost,
        enableValidation: Bool = false
    ) -> Bool {
        guard presenter == nil else { return true }
        guard
            let renderer = CompositorRenderer.create(
                renderNode: path, enableValidation: enableValidation, store: store,
                resourceHost: resourceHost, asyncRenderWakeSink: PolledRenderWork())
        else { return false }
        guard let presenter = OffscreenPresenter.create(renderer: renderer) else {
            renderer.shutdownRenderResources()
            renderer.teardownDevice()
            return false
        }
        var device = stat()
        if unsafe stat(path, &device) == 0 { renderer.dmabufMainDevice = UInt64(device.st_rdev) }
        self.presenter = presenter
        server.renderService = renderer
        return true
    }

    /// Report each client buffer the renderer stops referencing to
    /// `retired`.
    package func installSurfaceRetirement(
        _ retired: @escaping @MainActor (UInt32) -> Void
    ) {
        presenter?.renderer.onSurfaceBufferRetired = { retired(UInt32(truncatingIfNeeded: $0)) }
    }

    /// Capture `outputID`'s latest frame as BGRA pixels. Returns nil when no
    /// renderer is up or the capture fails.
    package func capture(outputID: UInt64) -> RenderCorePixelCapture? {
        guard let renderer = presenter?.renderer else { return nil }
        var result: RenderCorePixelCapture?
        var finished = false
        guard
            renderer.beginCaptureOutputBGRA(
                outputID: outputID,
                completion: {
                    result = $0
                    finished = true
                }) != nil
        else { return nil }
        while !finished {
            renderer.pollCaptureWork()
            if !finished { sched_yield() }
        }
        return result
    }

    /// Release the renderer: its targets first, then its device. Clients
    /// have released their buffers.
    package func shutdown() {
        guard let presenter else { return }
        server.renderService = nil
        let renderer = presenter.renderer
        presenter.shutdown()
        renderer.shutdownRenderResources()
        renderer.teardownDevice()
        self.presenter = nil
    }

    // MARK: Declaring outputs

    /// Connect `output`, or change the hardware of the connected output with
    /// its id.
    package func connect(_ output: Output) {
        declared[output.id] = output
    }

    /// Disconnect the output with `id`.
    package func disconnect(_ id: UInt64) {
        declared[id] = nil
    }

    /// The ids of the outputs currently attached and committed.
    package var appliedOutputIDs: Set<UInt64> { applied }

    /// Where the output with `id` is attached, if it is.
    package func attachment(of id: UInt64) -> OutputAttachment? {
        attached[id]?.attachment
    }

    // MARK: OutputBackend

    package func proposeTopology() -> OutputTopologyProposal? {
        proposalGeneration &+= 1
        return OutputTopologyProposal(
            generation: proposalGeneration,
            outputs: declared.values.sorted { $0.id < $1.id }.map { output in
                // The CRTC follows the mode, as a KMS modeset does, so a mode
                // change reads as a changed output.
                ConnectedOutput(
                    topologyGeneration: proposalGeneration, id: output.id,
                    name: output.name, make: output.make, model: output.model,
                    serial: output.serial,
                    pixelWidth: output.pixelWidth, pixelHeight: output.pixelHeight,
                    refreshMhz: output.refreshMhz,
                    physicalWidthMM: output.physicalWidthMM,
                    physicalHeightMM: output.physicalHeightMM,
                    adaptiveSyncCapable: output.adaptiveSyncCapable,
                    crtcID: UInt32(truncatingIfNeeded: output.id), primaryPlaneID: 1,
                    cursorPlaneID: 2, driven: attached[output.id] != nil)
            })
    }

    package func retire(_ outputIDs: Set<UInt64>) -> RendererRetirementResult {
        let result = nextRetirement
        nextRetirement = .complete
        guard case .complete = result else { return result }
        for id in outputIDs.sorted() {
            guard let output = attached.removeValue(forKey: id) else { continue }
            applied.remove(id)
            presenter?.detach(id)
            if let frame = output.inFlight {
                presentationSink?.outputPresentationDiscarded(
                    outputID: id, outputGeneration: output.generation,
                    submissionID: frame.submissionID)
            }
        }
        return .complete
    }

    package func attach(
        _ output: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) {
        guard !failingAttaches.contains(output.id) else { throw .modeRejected }
        if let presenter,
            !presenter.attach(
                outputID: output.id, pixelWidth: output.pixelWidth,
                pixelHeight: output.pixelHeight,
                logicalX: attachment.logicalX, logicalY: attachment.logicalY,
                logicalWidth: attachment.logicalWidth,
                logicalHeight: attachment.logicalHeight,
                fractionalScale: attachment.fractionalScale)
        {
            throw .scanoutAllocationFailed
        }
        outputGeneration &+= 1
        modesets[output.id, default: 0] += 1
        attached[output.id] = Attached(
            output: output, attachment: attachment, generation: outputGeneration)
    }

    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        guard var output = attached[outputID] else { return false }
        if let presenter,
            !presenter.reconfigure(
                outputID: outputID,
                logicalX: attachment.logicalX, logicalY: attachment.logicalY,
                logicalWidth: attachment.logicalWidth,
                logicalHeight: attachment.logicalHeight,
                fractionalScale: attachment.fractionalScale)
        {
            return false
        }
        output.attachment = attachment
        // The next frame composes the new placement in full.
        output.presentedRevision = nil
        attached[outputID] = output
        return true
    }

    package func commit(generation _: UInt64, appliedOutputIDs: Set<UInt64>) {
        applied = appliedOutputIDs.intersection(attached.keys)
    }

    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        guard let output = attached[outputID] else { return false }
        return output.output.adaptiveSyncCapable && (output.attachment.adaptiveSync ?? true)
    }

    package func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?) {
        lockComposition = perOutput
        presenter?.renderer.setLockComposition(perOutput)
    }

    package func renderOutputs(_ presentations: [UInt64: UInt64]) -> Bool {
        if let presenter { return composite(presentations, through: presenter) }
        var submitted = false
        for (id, targetNs) in presentations.sorted(by: { $0.value < $1.value }) {
            guard applied.contains(id), var output = attached[id], output.inFlight == nil
            else { continue }
            store.evaluateAnimations(atPresentationNs: targetNs)
            guard output.presentedRevision != store.revision || lockComposition != nil
            else { continue }
            let attachment = output.attachment
            let lockContexts = lockComposition.map {
                Set(($0[id] ?? []).map { ContextID(raw: $0) })
            }
            let sampled = FrameSampling.clientSurfaceIDs(
                tree: store.snapshot(),
                outputID: id,
                logicalRect: GlobalLogicalRect(
                    x: attachment.logicalX, y: attachment.logicalY,
                    width: attachment.logicalWidth, height: attachment.logicalHeight),
                pixelSize: OutputPixelSize(
                    width: output.output.pixelWidth, height: output.output.pixelHeight),
                fractionalScale: attachment.fractionalScale,
                lockContexts: lockContexts)
            let submissionID = nextSubmissionID
            nextSubmissionID &+= 1
            output.inFlight = (submissionID, targetNs)
            output.presentedRevision = store.revision
            attached[id] = output
            submitted = true
            if applied.allSatisfy({ attached[$0]?.presentedRevision == store.revision }) {
                store.markPresented()
            }
            presentationSink?.outputSubmitted(
                OutputSubmission(
                    outputID: id, outputGeneration: output.generation,
                    submissionID: submissionID, targetPresentationNs: targetNs,
                    sampledIOSurfaceIDs: sampled,
                    directScanout: false))
        }
        return submitted
    }

    /// Composite each output in `presentations` with something new to show,
    /// earliest target first, as the DRM backend does.
    private func composite(
        _ presentations: [UInt64: UInt64], through presenter: OffscreenPresenter
    ) -> Bool {
        var submitted = false
        for (id, targetNs) in presentations.sorted(by: { $0.value < $1.value }) {
            guard applied.contains(id), var output = attached[id], output.inFlight == nil
            else { continue }
            store.evaluateAnimations(atPresentationNs: targetNs)
            guard let frame = presenter.render(outputIDs: [id]).first else { continue }
            let submissionID = nextSubmissionID
            nextSubmissionID &+= 1
            output.inFlight = (submissionID, targetNs)
            attached[id] = output
            submitted = true
            presentationSink?.outputSubmitted(
                OutputSubmission(
                    outputID: id, outputGeneration: output.generation,
                    submissionID: submissionID, targetPresentationNs: targetNs,
                    sampledIOSurfaceIDs: frame.sampledIOSurfaceIDs,
                    directScanout: false))
        }
        return submitted
    }

    // MARK: The clock

    /// Advance the clock to `nanoseconds`, presenting every submitted frame
    /// whose target it reaches, at its target, earliest first.
    package func advance(toNanoseconds nanoseconds: UInt64) {
        nowNs = max(nowNs, nanoseconds)
        presenter?.releaseCompletedWork()
        let due = attached.compactMap { id, output -> (UInt64, UInt64)? in
            guard let frame = output.inFlight, frame.targetNs <= nowNs else { return nil }
            return (id, frame.targetNs)
        }
        for (id, targetNs) in due.sorted(by: { $0.1 < $1.1 }) {
            guard var output = attached[id], let frame = output.inFlight else { continue }
            output.inFlight = nil
            output.sequence &+= 1
            attached[id] = output
            presentationSink?.outputPresented(
                OutputPresentation(
                    outputID: id, outputGeneration: output.generation,
                    submissionID: frame.submissionID, presentationNs: targetNs,
                    sequence: output.sequence, variableRefresh: false))
        }
    }
}

/// Render work a test drives by polling: nothing wakes a loop.
private struct PolledRenderWork: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}
