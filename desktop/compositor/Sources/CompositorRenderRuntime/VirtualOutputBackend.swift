package import NucleusGraphics
internal import FramePlanning
import Glibc
internal import NucleusPresentation
package import NucleusRendering
internal import NucleusWindowing
package import CompositorRendererLinux
package import CompositorServer
package import RenderModel
package import Renderer

/// Outputs declared from values, for tests and headless runs.
///
/// A test declares, changes, and removes outputs, and the output topology
/// owner sees them through the same contract as connectors. Brought up on a
/// render node, the backend composites each frame into an offscreen target
/// through the renderer a session uses, and a capture reads its pixels back.
/// Without one, each frame samples exactly what its frame plan composes: the
/// backend reports the client surfaces that plan reads, so frame callbacks
/// and presentation feedback still follow what a frame shows.
///
/// Each output flips on its own vblank grid: its refresh period, phased from
/// the backend's start. A frame is ready its output's composition cost after
/// it is composed and presents at the first vblank after that, or under
/// variable refresh as soon as it is ready and a refresh after the last
/// flip. A test steps the backend's time; a run that follows real time
/// advances it to `CLOCK_MONOTONIC`.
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
        /// What the output's display reports about color, as a DRM
        /// connector's EDID and properties would.
        package var colorFacts: DisplayColorFacts
        /// The preferred mode's size and refresh.
        package var pixelWidth: UInt32
        package var pixelHeight: UInt32
        package var refreshMhz: Int32
        /// The timings the output lists besides its preferred one.
        package var otherModes: [ConnectorMode]
        package var physicalWidthMM: Int32
        package var physicalHeightMM: Int32
        package var adaptiveSyncCapable: Bool
        /// How far the output's vblanks lie after the backend's start.
        package var phaseOffsetNs: UInt64
        /// How long a frame takes from composition until it is ready to flip,
        /// added to what the GPU measurably takes when the backend composites
        /// through a renderer.
        package var compositionCostNs: UInt64
        /// Whether the output shows the cursor on a hardware plane.
        package var cursorPlane: Bool

        package init(
            id: UInt64, name: String? = nil, make: String = "", model: String = "",
            serial: String = "", colorFacts: DisplayColorFacts = .unreported,
            pixelWidth: UInt32, pixelHeight: UInt32,
            refreshMhz: Int32 = 60_000, otherModes: [ConnectorMode] = [],
            physicalWidthMM: Int32 = 600,
            physicalHeightMM: Int32 = 340, adaptiveSyncCapable: Bool = false,
            phaseOffsetNs: UInt64 = 0, compositionCostNs: UInt64 = 0, cursorPlane: Bool = true
        ) {
            self.id = id
            self.name = name ?? "Virtual-\(id)"
            self.make = make
            self.model = model
            self.serial = serial
            self.colorFacts = colorFacts
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.refreshMhz = refreshMhz
            self.otherModes = otherModes
            self.physicalWidthMM = physicalWidthMM
            self.physicalHeightMM = physicalHeightMM
            self.adaptiveSyncCapable = adaptiveSyncCapable
            self.phaseOffsetNs = phaseOffsetNs
            self.compositionCostNs = compositionCostNs
            self.cursorPlane = cursorPlane
        }

        /// The output's preferred timing.
        package var preferredMode: ConnectorMode {
            ConnectorMode(pixelWidth: pixelWidth, pixelHeight: pixelHeight, refreshMhz: refreshMhz)
        }

        /// The output's refresh period at its preferred timing, as its
        /// `OutputState` reports it.
        package var refreshNs: UInt64 { Self.periodNs(refreshMhz) }

        static func periodNs(_ refreshMhz: Int32) -> UInt64 {
            let milliHz = UInt64(max(refreshMhz, 1))
            return (1_000_000_000_000 &+ milliHz / 2) / milliHz
        }
    }

    /// A commit awaiting its flip.
    private struct Flight {
        /// The frame's submission; nil for the cursor plane alone.
        var submissionID: UInt64?
        var targetNs: UInt64
        var readyNs: UInt64
        var presentationNs: UInt64
        var variableRefresh: Bool
    }

    /// A commit of the cursor plane alone.
    package struct CursorCommit: Sendable, Equatable {
        package var outputID: UInt64
        /// When the commit was made.
        package var commitNs: UInt64
        /// When it flipped; nil while in flight.
        package var presentationNs: UInt64?
        package var x: Double
        package var y: Double
    }

    private struct Attached {
        var output: ConnectedOutput
        var attachment: OutputAttachment
        /// The vblank period of the timing the output is driven at.
        var periodNs: UInt64 { Output.periodNs(attachment.mode.mode.refreshMhz) }
        var generation: UInt64
        /// The store revision this output last presented, nil before its
        /// first frame.
        var presentedRevision: UInt64?
        var presentedLockGeneration: UInt64?
        var blocked = false
        /// The commit awaiting its flip.
        var inFlight: Flight?
        /// The latest flip.
        var lastFlipNs: UInt64?
        /// Where the output's cursor plane last committed the cursor.
        var presentedCursor: (x: Double, y: Double)?
        var desiredImage: OutputCursor?
        var presentedImage: OutputCursor?
        var sequence: UInt64 = 0
    }

    package weak var presentationSink: (any OutputPresentationSink)?
    private let server: NucleusCompositorServer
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
    private var lockGeneration: UInt64 = 0

    /// A controlled failure before the next submission. A blocked output
    /// stays blocked until the test returns its credit.
    package enum Interruption: Sendable {
        case blocked, rejected, failed(OutputRenderOutcome.Failure)
    }
    package var interruptNextFrame: [UInt64: Interruption] = [:]

    package func returnCredit(_ id: UInt64) {
        guard let output = attached[id], output.blocked else { return }
        attached[id]?.blocked = false
        presentationSink?.outputReady(outputID: id, generation: output.generation)
    }

    /// Outputs whose attach fails, as a connector that rejects its mode does.
    package var failingAttaches: Set<UInt64> = []
    /// Outputs whose device cannot signal HDR10: an attach asking for it
    /// fails as a DRM device without the connector properties does.
    package var refusingHDR: Set<UInt64> = []
    /// What the next retirement reports; it then returns to `.complete`.
    package var nextRetirement: RendererRetirementResult = .complete
    /// A real application may be refused even after its test succeeded.
    package var rejectNextConfiguration = false
    /// The backend's time, on `CLOCK_MONOTONIC`, which moves only when the
    /// backend advances.
    package let time: DesktopTimeSource
    package var nowNs: UInt64 { time.nowNs }
    /// Where every output's vblank grid starts.
    package let startNs: UInt64
    /// Every commit of a cursor plane alone, oldest first.
    package private(set) var cursorCommits: [CursorCommit] = []
    /// How many times each output was attached: one modeset each.
    package private(set) var modesets: [UInt64: Int] = [:]

    /// - Parameters:
    ///   - server: The server whose render service a brought-up backend is.
    ///   - store: The retained tree whose frames this backend presents.
    ///   - startNs: The backend's time at start; `CLOCK_MONOTONIC` now
    ///     unless a test fixes it.
    package init(
        server: NucleusCompositorServer, store: RetainedTreeStore, startNs: UInt64? = nil
    ) {
        self.server = server
        self.store = store
        let start = startNs ?? DesktopTimeSource.monotonicNowNs()
        self.startNs = start
        self.time = DesktopTimeSource(steppedFrom: start)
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
            return false
        }
        var device = stat()
        if unsafe stat(path, &device) == 0 { renderer.dmabufMainDevice = UInt64(device.st_rdev) }
        self.presenter = presenter
        server.renderService = renderer
        return true
    }

    /// What `outputID` shows now, as tightly packed BGRA rows the size of the
    /// output. Nil when no renderer is up or the copy fails.
    package func capture(outputID: UInt64) -> RenderCorePixelCapture? {
        guard let renderer = presenter?.renderer, let output = attached[outputID] else {
            return nil
        }
        let width = Int32(output.attachment.mode.mode.pixelWidth)
        let height = Int32(output.attachment.mode.mode.pixelHeight)
        var result: RenderCorePixelCapture?
        var finished = false
        guard
            renderer.copyShownFrame(
                FrameCopyRequest(
                    outputID: outputID, width: width, height: height, destination: .pixels),
                onEvent: { event in
                    switch event {
                    case .copied(let pixels):
                        result = pixels.flatMap { pixels in
                            pixels.bytes().map {
                                RenderCorePixelCapture(
                                    pixels: $0, width: pixels.width, height: pixels.height)
                            }
                        }
                        finished = true
                    case .failed: finished = true
                    case .presented, .unchanged: break
                    }
                }) != nil
        else { return nil }
        while !finished {
            renderer.pollGpuWork()
            if !finished { sched_yield() }
        }
        return result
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
                    serial: output.serial, colorFacts: output.colorFacts,
                    preferredMode: output.preferredMode,
                    modes: [output.preferredMode]
                        + output.otherModes.filter { $0 != output.preferredMode },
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
            if let submissionID = output.inFlight?.submissionID {
                presentationSink?.outputPresentationDiscarded(
                    outputID: id, outputGeneration: output.generation,
                    submissionID: submissionID)
            }
        }
        return .complete
    }

    package func attach(
        _ output: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) {
        let install = try prepare(output, attachment)
        install()
    }

    private func prepare(
        _ output: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) -> @MainActor () -> Void {
        guard !failingAttaches.contains(output.id) else { throw .modeRejected }
        if attachment.color.hdr != nil, refusingHDR.contains(output.id) {
            throw .hdrUnavailable("the connector has no HDR_OUTPUT_METADATA")
        }
        if case .listed(let mode) = attachment.mode, !output.modes.contains(mode) {
            throw .modeRejected
        }
        let mode = attachment.mode.mode
        let publish = presenter?.prepareAttachment(
            outputID: output.id, pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            logicalX: attachment.logicalX, logicalY: attachment.logicalY,
            logicalWidth: attachment.logicalWidth,
            logicalHeight: attachment.logicalHeight,
            fractionalScale: attachment.fractionalScale, color: attachment.color)
        if presenter != nil && publish == nil {
            throw .scanoutAllocationFailed
        }
        return { [self] in
            publish?()
            outputGeneration &+= 1
            modesets[output.id, default: 0] += 1
            attached[output.id] = Attached(
                output: output, attachment: attachment, generation: outputGeneration)
        }
    }

    package func configure(_ changes: OutputDeviceChanges, testing: Bool)
        -> RendererRetirementResult
    {
        guard changes.generation == proposalGeneration,
            changes.adjust.allSatisfy({ attached[$0.output.id] != nil })
        else { return .failed }
        let retiring = changes.retiring
        if !testing && retiring.contains(where: { attached[$0]?.inFlight != nil }) {
            return .draining
        }
        var installations: [@MainActor () -> Void] = []
        for update in changes.replace {
            guard let apply = try? prepare(update.output, update.attachment) else { return .failed }
            installations.append(apply)
        }
        if testing { return .complete }
        if rejectNextConfiguration {
            rejectNextConfiguration = false
            return .failed
        }
        if !retiring.isEmpty {
            let result = retire(retiring)
            guard result == .complete else { return result }
        }
        for install in installations { install() }
        for update in changes.adjust {
            let applied = reconfigure(update.output.id, update.attachment)
            precondition(applied)
        }
        return .complete
    }

    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        guard var output = attached[outputID] else { return false }
        if let presenter,
            !presenter.reconfigure(
                outputID: outputID,
                logicalX: attachment.logicalX, logicalY: attachment.logicalY,
                logicalWidth: attachment.logicalWidth,
                logicalHeight: attachment.logicalHeight,
                fractionalScale: attachment.fractionalScale, color: attachment.color)
        {
            return false
        }
        output.attachment = attachment
        // The next frame composes the new placement in full.
        output.presentedRevision = nil
        attached[outputID] = output
        return true
    }

    package func commit(generation _: UInt64, appliedOutputIDs: Set<UInt64>) -> [UInt64: UInt64] {
        applied = appliedOutputIDs.intersection(attached.keys)
        return attached.mapValues(\.generation)
    }

    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        guard let output = attached[outputID] else { return false }
        return output.output.adaptiveSyncCapable && (output.attachment.adaptiveSync ?? true)
    }

    package func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?) {
        if lockComposition != perOutput { lockGeneration &+= 1 }
        lockComposition = perOutput
        presenter?.renderer.setLockComposition(perOutput)
    }

    package func renderOutputs(_ presentations: [UInt64: UInt64]) -> [UInt64: OutputAttempt] {
        var attempts: [UInt64: OutputAttempt] = [:]
        for (id, targetNs) in presentations.sorted(by: { $0.value < $1.value }) {
            guard applied.contains(id), let output = attached[id] else {
                attempts[id] = OutputAttempt(
                    generation: nil, targetNs: targetNs, revision: nil,
                    outcome: .failed(.unavailable))
                continue
            }
            store.evaluateAnimations(atPresentationNs: targetNs)
            let revision = store.revision
            let outcome = render(id, output: output, targetNs: targetNs)
            attempts[id] = OutputAttempt(
                generation: output.generation, targetNs: targetNs, revision: revision,
                outcome: outcome)
        }
        return attempts
    }

    private func render(
        _ id: UInt64, output original: Attached, targetNs: UInt64
    ) -> OutputRenderOutcome {
        var output = original
        guard output.inFlight == nil, !output.blocked else { return .blocked }
        switch interruptNextFrame.removeValue(forKey: id) {
        case .blocked:
            attached[id]?.blocked = true
            return .blocked
        case .failed(let stage): return .failed(stage)
        case .rejected: return .rejected
        case nil: break
        }

        let contributions: [FrameContribution]
        var measuredCostNs: UInt64 = 0
        var compiled: UInt64 = 0
        if let presenter {
            let start = DesktopTimeSource.monotonicNowNs()
            let frame = presenter.renderOutput(id)
            guard frame.outcome == .submitted else { return frame.outcome }
            presenter.renderer.waitForGpuIdle()
            measuredCostNs = DesktopTimeSource.monotonicNowNs() &- start
            contributions = frame.contributions
            compiled = presenter.renderer.lastFrameCompiledPipelines
        } else {
            let cursor = (x: server.events.cursorX, y: server.events.cursorY)
            let cursorMoved =
                showsCursorOnPlane(outputID: id)
                && (output.presentedCursor.map { $0 != cursor } ?? true)
            guard
                output.presentedRevision != store.revision || lockComposition != nil
                    || output.presentedLockGeneration != lockGeneration || cursorMoved
                    || output.desiredImage != output.presentedImage
            else { return .unchanged }
            output.presentedImage = output.desiredImage
            if showsCursorOnPlane(outputID: id) { output.presentedCursor = cursor }
            let attachment = output.attachment
            let lockContexts = lockComposition.map {
                Set(($0[id] ?? []).map { ContextID(raw: $0) })
            }
            contributions = FrameSampling.contributions(
                tree: store.snapshot(),
                outputID: id,
                logicalRect: GlobalLogicalRect(
                    x: attachment.logicalX, y: attachment.logicalY,
                    width: attachment.logicalWidth, height: attachment.logicalHeight),
                pixelSize: OutputPixelSize(
                    width: attachment.mode.mode.pixelWidth,
                    height: attachment.mode.mode.pixelHeight),
                fractionalScale: attachment.fractionalScale,
                lockContexts: lockContexts)
        }
        let submissionID = nextSubmissionID
        nextSubmissionID &+= 1
        output.inFlight = flight(
            of: output, submissionID: submissionID, targetNs: targetNs,
            measuredCostNs: measuredCostNs)
        output.presentedRevision = store.revision
        output.presentedLockGeneration = lockGeneration
        attached[id] = output
        if presenter == nil,
            applied.allSatisfy({ attached[$0]?.presentedRevision == store.revision })
        {
            store.markPresented()
        }
        presentationSink?.outputSubmitted(
            OutputSubmission(
                outputID: id, outputGeneration: output.generation,
                submissionID: submissionID, contributions: contributions,
                compiledPipelines: compiled))
        return .submitted
    }

    // MARK: The cursor plane

    package func updateCursor(outputID: UInt64, image: OutputCursor?) -> Bool {
        guard var output = attached[outputID], output.desiredImage != image else { return false }
        output.desiredImage = image
        attached[outputID] = output
        if !showsCursorOnPlane(outputID: outputID) {
            presenter?.setComposedCursor(image, on: outputID)
        }
        return true
    }

    package func showsCursorOnPlane(outputID: UInt64) -> Bool {
        attached[outputID]?.output.cursorPlaneID != 0 && declared[outputID]?.cursorPlane == true
    }

    package func commitCursor(outputID: UInt64, x: Double, y: Double) -> Bool {
        guard showsCursorOnPlane(outputID: outputID), applied.contains(outputID),
            var output = attached[outputID], output.inFlight == nil
        else { return false }
        let presentationNs = nextVblank(of: output, after: nowNs)
        output.inFlight = Flight(
            submissionID: nil, targetNs: presentationNs, readyNs: nowNs,
            presentationNs: presentationNs, variableRefresh: false)
        output.presentedCursor = (x, y)
        output.presentedImage = output.desiredImage
        attached[outputID] = output
        presentationSink?.outputCursorSubmitted(outputID: outputID)
        cursorCommits.append(
            CursorCommit(outputID: outputID, commitNs: nowNs, presentationNs: nil, x: x, y: y))
        return true
    }

    // MARK: The clock

    /// The first vblank of `output`'s grid after `nanoseconds`: a commit
    /// made on a vblank misses it, as with KMS.
    private func nextVblank(of output: Attached, after nanoseconds: UInt64) -> UInt64 {
        let declared = self.declared[output.output.id]
        let period = output.periodNs
        let phase = startNs &+ (declared?.phaseOffsetNs ?? 0)
        guard nanoseconds >= phase else { return phase }
        return phase &+ ((nanoseconds - phase) / period &+ 1) &* period
    }

    /// Where a frame composed now on `output` flips: the first vblank after
    /// it is ready, or under variable refresh as soon as it is ready and a
    /// refresh after the last flip.
    private func flight(
        of output: Attached, submissionID: UInt64, targetNs: UInt64, measuredCostNs: UInt64 = 0
    ) -> Flight {
        let declared = self.declared[output.output.id]
        let readyNs = nowNs &+ (declared?.compositionCostNs ?? 0) &+ measuredCostNs
        let variableRefresh = adaptiveSyncEnabled(outputID: output.output.id)
        let presentationNs: UInt64
        if variableRefresh {
            let earliest = output.lastFlipNs.map { $0 &+ output.periodNs } ?? readyNs
            presentationNs = max(readyNs, earliest)
        } else {
            presentationNs = nextVblank(of: output, after: readyNs)
        }
        return Flight(
            submissionID: submissionID, targetNs: targetNs, readyNs: readyNs,
            presentationNs: presentationNs, variableRefresh: variableRefresh)
    }

    /// When the next commit in flight flips, among `outputIDs` (nil: every
    /// output).
    package func nextFlipNs(outputIDs: Set<UInt64>? = nil) -> UInt64? {
        attached.compactMap { id, output in
            guard outputIDs?.contains(id) ?? true else { return nil }
            return output.inFlight?.presentationNs
        }.min()
    }

    /// Advance the backend's time to `nanoseconds`, flipping every commit
    /// whose vblank it reaches, at that vblank, earliest first.
    package func advance(toNanoseconds nanoseconds: UInt64) {
        presenter?.releaseCompletedWork()
        while let (id, flip) = attached.compactMap({ id, output -> (UInt64, Flight)? in
            guard let flight = output.inFlight, flight.presentationNs <= nanoseconds else {
                return nil
            }
            return (id, flight)
        }).min(by: { $0.1.presentationNs < $1.1.presentationNs }) {
            time.advance(toNanoseconds: flip.presentationNs)
            guard var output = attached[id] else { continue }
            output.inFlight = nil
            output.lastFlipNs = flip.presentationNs
            output.sequence &+= 1
            attached[id] = output
            if let submissionID = flip.submissionID {
                presentationSink?.outputPresented(
                    OutputPresentation(
                        outputID: id, outputGeneration: output.generation,
                        submissionID: submissionID, presentationNs: flip.presentationNs,
                        sequence: output.sequence, variableRefresh: flip.variableRefresh,
                        hardwareFlip: false, readyNs: flip.readyNs))
            } else {
                if let index = cursorCommits.lastIndex(where: {
                    $0.outputID == id && $0.presentationNs == nil
                }) {
                    cursorCommits[index].presentationNs = flip.presentationNs
                }
                presentationSink?.outputCursorPresented(
                    outputID: id, presentationNs: flip.presentationNs, sequence: output.sequence)
            }
            if !output.blocked {
                presentationSink?.outputReady(outputID: id, generation: output.generation)
            }
        }
        time.advance(toNanoseconds: nanoseconds)
    }

    /// Follow real time: advance to `CLOCK_MONOTONIC` now.
    package func advanceToMonotonicNow() {
        advance(toNanoseconds: DesktopTimeSource.monotonicNowNs())
    }
}

/// Render work a test drives by polling: nothing wakes a loop.
private struct PolledRenderWork: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}
