package import NucleusGraphics
package import CompositorDisplayPlanning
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
        enum Commit {
            case frame(submissionID: UInt64)
            /// The cursor plane alone.
            case cursor(CursorCommitID)
        }
        var commit: Commit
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
        /// What the plane shows; nil when the commit hides it.
        package var cursor: OutputCursor?
    }

    private struct Attached {
        var output: ConnectedOutput
        var attachment: OutputAttachment
        /// The vblank period of the timing the output is driven at.
        var periodNs: UInt64 { Output.periodNs(attachment.mode.mode.refreshMhz) }
        var generation: UInt64
        /// The scene revision this output last presented, nil before its
        /// first frame.
        var presentedRevision: UInt64?
        var presentedLockGeneration: UInt64?
        /// A test keeps the output from taking work.
        var creditWithheld = false
        /// The request the output could not take, until it can.
        var blockedRequest: FrameRequestID?
        /// The commit awaiting its flip.
        var inFlight: Flight?
        /// The latest flip.
        var lastFlipNs: UInt64?
        /// The cursor the last commit shows, in its frame or on its plane.
        var presentedCursor: OutputCursor?
        /// The color adjustment the last frame shows.
        var presentedAdjustment = OutputColorAdjustment()
        var sequence: UInt64 = 0
    }

    package weak var presentationSink: (any OutputPresentationSink)?
    private let server: NucleusCompositorServer
    /// The offscreen presenter frames composite through, once brought up on
    /// a render node. It and its renderer live on the main actor, so a frame
    /// is composed by the time its request returns.
    package private(set) var presenter: OffscreenPresenter?
    /// The server's render service, once brought up.
    private var renderService: DesktopRenderService?
    private var declared: [UInt64: Output] = [:]
    private var attached: [UInt64: Attached] = [:]
    private var applied: Set<UInt64> = []
    private var proposalGeneration: UInt64 = 0
    private var outputGeneration: UInt64 = 0
    private var nextSubmissionID: UInt64 = 1
    /// How many frames the outputs have accepted.
    package var submittedFrames: UInt64 { nextSubmissionID - 1 }

    /// A controlled failure before the next submission. A blocked output
    /// stays blocked until the test returns its credit.
    package enum Interruption: Sendable {
        case blocked, rejected, failed(OutputRenderOutcome.Failure)
    }
    package var interruptNextFrame: [UInt64: Interruption] = [:]

    package func returnCredit(_ id: UInt64) {
        guard attached[id]?.creditWithheld == true else { return }
        attached[id]?.creditWithheld = false
        reportReady(id)
    }

    /// The reply to each output's latest request, as the backend made it.
    package private(set) var replies: [UInt64: OutputFrameReply] = [:]
    /// What each output's latest request offered to scan out. A virtual
    /// output has no plane to take the offer.
    package private(set) var scanoutOffers: [UInt64: ScanoutCandidate] = [:]

    private typealias Report = @MainActor (any OutputPresentationSink) -> Void
    /// The reports of the outputs a test holds, oldest first.
    private var heldReports: [UInt64: [Report]] = [:]

    /// Keep `outputID`'s reports, as an owner on another executor delivers
    /// them: the backend goes on composing and flipping, and the desktop
    /// learns of it when the test releases them.
    package func holdReports(on outputID: UInt64) {
        if heldReports[outputID] == nil { heldReports[outputID] = [] }
    }

    /// How many of `outputID`'s reports wait.
    package func heldReportCount(on outputID: UInt64) -> Int {
        heldReports[outputID]?.count ?? 0
    }

    /// Deliver the oldest `count` of `outputID`'s reports in the order the
    /// backend made them and hold the rest, or deliver all and stop holding.
    package func releaseReports(on outputID: UInt64, first count: Int? = nil) {
        var remaining = count ?? .max
        while remaining > 0, let presentationSink, let oldest = heldReports[outputID]?.first {
            heldReports[outputID]?.removeFirst()
            remaining -= 1
            oldest(presentationSink)
        }
        if count == nil { heldReports[outputID] = nil }
    }

    /// Whether `configure` and `attach` wait for `answerChange` before they do
    /// anything, as they wait for a renderer that is busy.
    package var holdsChanges = false
    /// Whether `retire` waits for `answerChange` before it answers, as it
    /// waits for a display that is busy.
    package var holdsRetirements = false
    private var heldChanges: [CheckedContinuation<Void, Never>] = []

    /// Whether a change waits for its answer.
    package var isHoldingChange: Bool { !heldChanges.isEmpty }

    /// Let the oldest held change go ahead.
    package func answerChange() { heldChanges.removeFirst().resume() }

    private func awaitAnswer(_ isHeld: Bool) async {
        guard isHeld else { return }
        await withCheckedContinuation { heldChanges.append($0) }
    }

    private func report(on outputID: UInt64, _ report: @escaping Report) {
        if heldReports[outputID] != nil {
            heldReports[outputID]?.append(report)
        } else if let presentationSink {
            report(presentationSink)
        }
    }

    /// Return the credit `outputID` blocked a request for, once nothing
    /// keeps it from taking one.
    private func reportReady(_ outputID: UInt64) {
        guard let output = attached[outputID], output.inFlight == nil, !output.creditWithheld,
            let request = output.blockedRequest
        else { return }
        attached[outputID]?.blockedRequest = nil
        report(on: outputID) { $0.outputReady(outputID: outputID, request: request) }
    }

    /// Outputs whose attach fails, as a connector that rejects its mode does.
    package var failingAttaches: Set<UInt64> = []
    /// Outputs whose device cannot signal HDR10: an attach asking for it
    /// fails as a DRM device without the connector properties does.
    package var refusingHDR: Set<UInt64> = []
    /// Outputs that take no commit of their cursor plane alone, as a kernel
    /// refuses an image.
    package var refusingCursorCommits: Set<UInt64> = []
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
    ///   - startNs: The backend's time at start; `CLOCK_MONOTONIC` now
    ///     unless a test fixes it.
    package init(server: NucleusCompositorServer, startNs: UInt64? = nil) {
        self.server = server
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
        guard let synchronization = DrmClientSynchronization(renderNode: path),
            let renderer = CompositorRenderer.create(
                renderNode: path, enableValidation: enableValidation,
                resourceHost: resourceHost, asyncRenderWakeSink: PolledRenderWork())
        else { return false }
        guard let presenter = OffscreenPresenter.create(renderer: renderer) else {
            return false
        }
        self.presenter = presenter
        // Whoever drives the desktop gives the backend its turns, so an answer
        // has nothing to wake.
        let service = DesktopRenderService(
            requests: presenter, answers: RenderAnswers(wake: {}))
        renderService = service
        server.install(service, on: presenter.renderDevices, synchronization: synchronization)
        return true
    }

    /// Let the renderer collect what the GPU finished, then give the desktop
    /// every answer that waits.
    package func takeTurn() {
        presenter?.renderer.pollGpuWork()
        renderService?.deliverAnswers()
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
                server.makeRenderRequestID(),
                FrameCopyRequest(
                    outputID: outputID, width: width, height: height, destination: .pixels),
                completion: { outcome in
                    finished = true
                    guard case .copied(let pixels?) = outcome else { return }
                    result = pixels.bytes().map {
                        RenderCorePixelCapture(
                            pixels: $0, width: pixels.width, height: pixels.height)
                    }
                })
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

    /// The color adjustment the last frame on the output with `id` shows; nil
    /// when it is not attached.
    package func presentedAdjustment(on id: UInt64) -> OutputColorAdjustment? {
        attached[id]?.presentedAdjustment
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

    package func retire(_ outputIDs: Set<UInt64>) async -> RendererRetirementResult {
        let result = retireNow(outputIDs)
        await awaitAnswer(holdsRetirements)
        return result
    }

    private func retireNow(_ outputIDs: Set<UInt64>) -> RendererRetirementResult {
        let result = nextRetirement
        nextRetirement = .complete
        guard case .complete = result else { return result }
        for id in outputIDs.sorted() {
            guard let output = attached.removeValue(forKey: id) else { continue }
            applied.remove(id)
            presenter?.detach(id)
            switch output.inFlight?.commit {
            case .frame(let submissionID):
                report(on: id) {
                    $0.outputPresentationDiscarded(
                        outputID: id, outputGeneration: output.generation,
                        submissionID: submissionID)
                }
            case .cursor(let commit):
                report(on: id) { $0.outputCursorDiscarded(commit, outputID: id) }
            case nil: break
            }
        }
        return .complete
    }

    package func attach(
        _ output: ConnectedOutput, _ attachment: OutputAttachment
    ) async throws(OutputAttachFailure) {
        await awaitAnswer(holdsChanges)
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

    package func configure(
        _ changes: OutputDeviceChanges, testing: Bool
    ) async -> RendererRetirementResult {
        await awaitAnswer(holdsChanges)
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
            let result = retireNow(retiring)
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

    package func render(_ request: OutputFrameRequest) {
        scanoutOffers[request.outputID] = request.scanout
        let reply = reply(to: request)
        replies[request.outputID] = reply
        report(on: request.outputID) { $0.outputReplied(reply) }
    }

    package func releaseSceneBaseline() { presenter?.renderer.releaseSceneBaseline() }

    private func reply(to request: OutputFrameRequest) -> OutputFrameReply {
        func reply(
            _ result: OutputFrameReply.Result, copies: RenderTakenCopies? = nil
        ) -> OutputFrameReply {
            OutputFrameReply(request: request.id, result: result, copies: copies)
        }
        let id = request.outputID
        let scene = request.publication.scene
        presenter?.renderer.adopt(request.publication)
        guard applied.contains(id), var output = attached[id],
            output.generation == request.outputGeneration
        else { return reply(.failed(.unavailable)) }
        output.blockedRequest = nil
        let interruption = interruptNextFrame.removeValue(forKey: id)
        if case .blocked = interruption { output.creditWithheld = true }
        guard output.inFlight == nil, !output.creditWithheld else {
            output.blockedRequest = request.id
            attached[id] = output
            return reply(.blocked)
        }
        switch interruption {
        case .blocked: preconditionFailure("the output withholds its credit")
        case .failed(let stage): return reply(.failed(stage))
        case .rejected: return reply(.rejected)
        case nil: break
        }

        let contributions: [FrameContribution]
        var copies: RenderTakenCopies?
        var measuredCostNs: UInt64 = 0
        var compiled: UInt64 = 0
        let cursorChanged = request.cursor != output.presentedCursor
        if let presenter {
            let start = DesktopTimeSource.monotonicNowNs()
            // A cursor on its plane changes without changing the pixels below.
            let onPlane = hasCursorPlane(id)
            if onPlane, cursorChanged { presenter.forcePresent(outputID: id) }
            presenter.renderer.setColorAdjustment(request.colorAdjustment, outputID: id)
            let frame = presenter.renderOutput(
                id, adopted: request.publication, cursor: onPlane ? nil : request.cursor)
            copies = frame.report.copies.map { RenderTakenCopies($0) }
            switch frame.report.outcome {
            case .submitted: break
            case .unchanged: return reply(.unchanged, copies: copies)
            case .rejected: return reply(.rejected)
            case .failed(let stage): return reply(.failed(stage))
            // An attached output without a commit in flight has its target,
            // and takes each frame at once.
            case .blocked, .offered: preconditionFailure("an offscreen output refused work")
            }
            presenter.renderer.waitForGpuIdle()
            measuredCostNs = DesktopTimeSource.monotonicNowNs() &- start
            contributions = frame.contributions
            compiled = frame.report.telemetry?.compiledPipelines ?? 0
        } else {
            guard
                output.presentedRevision != scene.revision || scene.lockComposition != nil
                    || output.presentedLockGeneration != scene.lockGeneration || cursorChanged
                    || output.presentedAdjustment != request.colorAdjustment
            else { return reply(.unchanged) }
            let attachment = output.attachment
            contributions = FrameSampling.contributions(
                tree: scene.tree,
                outputID: id,
                logicalRect: GlobalLogicalRect(
                    x: attachment.logicalX, y: attachment.logicalY,
                    width: attachment.logicalWidth, height: attachment.logicalHeight),
                pixelSize: OutputPixelSize(
                    width: attachment.mode.mode.pixelWidth,
                    height: attachment.mode.mode.pixelHeight),
                fractionalScale: attachment.fractionalScale,
                lockContexts: scene.allowedContexts(on: id))
        }
        let submissionID = nextSubmissionID
        nextSubmissionID &+= 1
        output.inFlight = flight(
            of: output, submissionID: submissionID, targetNs: request.targetNs,
            measuredCostNs: measuredCostNs)
        output.presentedRevision = scene.revision
        output.presentedLockGeneration = scene.lockGeneration
        output.presentedCursor = request.cursor
        output.presentedAdjustment = request.colorAdjustment
        attached[id] = output
        return reply(
            .submitted(
                OutputSubmission(
                    outputID: id, outputGeneration: output.generation,
                    submissionID: submissionID, acceptedNs: nowNs,
                    contributions: contributions, compiledPipelines: compiled)),
            copies: copies)
    }

    // MARK: Display planes

    private func hasCursorPlane(_ outputID: UInt64) -> Bool {
        attached[outputID] != nil && declared[outputID]?.cursorPlane == true
    }

    package func showsCursorOnPlane(_ image: OutputCursor?, outputID: UInt64) -> Bool {
        hasCursorPlane(outputID)
    }

    package func commitCursor(
        _ commit: CursorCommitID, showing image: OutputCursor?, outputID: UInt64
    ) {
        guard !refusingCursorCommits.contains(outputID), hasCursorPlane(outputID),
            applied.contains(outputID),
            var output = attached[outputID], output.inFlight == nil
        else {
            report(on: outputID) { $0.outputCursorDiscarded(commit, outputID: outputID) }
            return
        }
        let presentationNs = nextVblank(of: output, after: nowNs)
        output.inFlight = Flight(
            commit: .cursor(commit), targetNs: presentationNs, readyNs: nowNs,
            presentationNs: presentationNs, variableRefresh: false)
        output.presentedCursor = image
        attached[outputID] = output
        cursorCommits.append(
            CursorCommit(outputID: outputID, commitNs: nowNs, presentationNs: nil, cursor: image))
        report(on: outputID) { $0.outputCursorSubmitted(commit, outputID: outputID) }
    }

    /// A virtual output has no plane to scan a client buffer out on.
    package func scanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche? { nil }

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
            commit: .frame(submissionID: submissionID), targetNs: targetNs, readyNs: readyNs,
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
            switch flip.commit {
            case .frame(let submissionID):
                let presentation = OutputPresentation(
                    outputID: id, outputGeneration: output.generation,
                    submissionID: submissionID, presentationNs: flip.presentationNs,
                    sequence: output.sequence, variableRefresh: flip.variableRefresh,
                    hardwareFlip: false, readyNs: flip.readyNs)
                report(on: id) { $0.outputPresented(presentation) }
            case .cursor(let commit):
                if let index = cursorCommits.lastIndex(where: {
                    $0.outputID == id && $0.presentationNs == nil
                }) {
                    cursorCommits[index].presentationNs = flip.presentationNs
                }
                let sequence = output.sequence
                report(on: id) {
                    $0.outputCursorPresented(
                        commit, outputID: id, presentationNs: flip.presentationNs,
                        sequence: sequence)
                }
            }
            reportReady(id)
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
