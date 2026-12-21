import Glibc
package import NucleusRendering
package import CompositorRendererLinux
package import CompositorServer
internal import Layers
import RenderHost
package import RenderModel
internal import Renderer

/// The session's outputs on DRM connectors. The desktop lives on the main
/// actor, beside the session's loop, and the renderer and the display device
/// each on a thread of its own. A frame that was asked for is drawn, committed
/// and flipped without the loop, which meanwhile serves clients and input.
@MainActor
package final class DRMOutputBackend: OutputBackend {
    private let server: NucleusCompositorServer
    package let time = DesktopTimeSource()
    private var presenter: DRMScanoutPresenter?
    /// The server's render service, once brought up. The session's loop has it
    /// deliver the renderer's and the display's answers.
    package private(set) var renderService: DesktopRenderService?
    package weak var presentationSink: (any OutputPresentationSink)?
    /// The display device is gone: no output flips again.
    package var onDisplayLost: (@MainActor () -> Void)?
    private var renderNode: String?
    private var displayNode: String?
    private var readiness = OutputReadiness()
    private let wake: @Sendable () -> Void

    /// - Parameters:
    ///   - server: The server whose render service a brought-up backend is.
    ///   - wake: Gets the session's loop to turn once an answer waits. Any
    ///     thread calls it.
    package init(server: NucleusCompositorServer, wake: @escaping @Sendable () -> Void) {
        self.server = server
        self.wake = wake
    }

    /// Bring up the renderer on the GPU of `renderNode` and KMS presentation on
    /// the display device `displayFd`, a primary node the presenter adopts.
    /// `closeDisplay` ends it on the main actor, after the last object using it
    /// is released: in `end`, or when bring-up fails. Throws when the GPU or
    /// the display device is unavailable.
    package func bringUp(
        renderNode: String,
        displayNode: String,
        displayFd: Int32,
        closeDisplay: @escaping @Sendable (Int32) -> Void,
        enableValidation: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) async throws(DisplayBringUpFailure) {
        precondition(presenter == nil, "the render runtime is already up")
        guard let synchronization = DrmClientSynchronization(renderNode: renderNode) else {
            closeDisplay(displayFd)
            throw .noRenderer(renderNode: renderNode)
        }
        let answers = RenderAnswers(wake: wake)
        let runtime = try await DRMScanoutPresenter.create(
            renderPath: renderNode, enableValidation: enableValidation,
            resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink,
            answers: answers, displayPath: displayNode, displayFd: displayFd,
            close: closeDisplay)
        self.renderNode = renderNode
        self.displayNode = displayNode
        presenter = runtime
        let service = DesktopRenderService(requests: runtime, answers: answers)
        renderService = service
        server.install(service, on: runtime.identity, synchronization: synchronization)
        installPresentationReports(runtime)
    }

    /// End the renderer, then the display device. Everything asked before is
    /// done or answered first, and nothing asked afterwards is. A backend that
    /// never came up has nothing to end.
    package func end() async {
        guard let presenter else { return }
        await presenter.end()
        renderService?.deliverAnswers()
        renderService = nil
        server.renderService = nil
        self.presenter = nil
    }

    /// The renderer's or the display's thread, whichever has spent longest on
    /// the piece of work it runs now; nil while both sleep or before
    /// bring-up.
    package var busiestOwner: BusyOwner? { presenter?.busiestOwner }

    /// The render device and its driver, once brought up.
    package var renderDeviceDescription: String? { presenter?.identity.description }

    /// Discover and globally allocate every connected DRM output without changing
    /// live KMS bindings. The output topology owner applies the returned proposal.
    package func proposeTopology() -> OutputTopologyProposal? {
        presenter?.proposeTopology()
    }

    /// Apply one member of the current topology proposal.
    package func attach(
        _ output: ConnectedOutput, _ attachment: OutputAttachment
    ) async throws(OutputAttachFailure) {
        guard let presenter else { throw .backendInactive }
        try await presenter.attach(output, attachment)
    }

    package func configure(
        _ changes: OutputDeviceChanges, testing: Bool
    ) async -> RendererRetirementResult {
        guard let presenter else { return .failed }
        let result = await presenter.configure(changes, testing: testing)
        if !testing && result == .complete {
            for id in changes.retiring { readiness.forget(id) }
        }
        return result
    }

    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        presenter?.reconfigure(outputID, attachment) ?? false
    }

    /// Whether an output is currently set to drive variable refresh.
    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        presenter?.adaptiveSyncEnabled(outputID: outputID) ?? false
    }

    package func retire(_ outputIDs: Set<UInt64>) async -> RendererRetirementResult {
        let result = await presenter?.retireOutputs(outputIDs) ?? .complete
        if result == .complete {
            for id in outputIDs { readiness.forget(id) }
        }
        return result
    }

    package func commit(generation: UInt64, appliedOutputIDs: Set<UInt64>) -> [UInt64: UInt64] {
        guard let presenter else { return [:] }
        presenter.commitTopology(generation: generation, appliedOutputIDs: appliedOutputIDs)
        return presenter.bindingGenerations
    }

    /// Capture what the display controller scans out of `outputID`'s next
    /// frame, through `completion`. False, without calling it, when the output
    /// has no writeback connector.
    package func captureScannedOut(
        outputID: UInt64, completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> Bool {
        presenter?.captureNextScannedOutFrame(outputID: outputID, completion: completion) ?? false
    }

    /// Take no more frames, and disable every output once its last frame
    /// flipped, as the session pauses or ends. `done` hears in a later turn of
    /// the session's loop whether that worked.
    package func suspend(_ done: @escaping @MainActor (RendererRetirementResult) -> Void) {
        guard let presenter else { preconditionFailure("the render runtime is not up") }
        presenter.suspend(done)
    }

    /// Resume the render session on VT-switch-back (reacquire DRM master).
    @discardableResult
    package func resumeSession() -> Bool {
        presenter?.resumeSession() ?? false
    }

    /// Render `request`'s scene and flip it on its output. The reply comes
    /// once the display answered the frame, or at once where the output takes
    /// none.
    package func render(_ request: OutputFrameRequest) {
        let outputID = request.outputID
        readiness.ask(request.id, of: outputID, generation: request.outputGeneration)
        guard let presenter else {
            reply(
                OutputFrameReply(request: request.id, result: .failed(.unavailable)), to: request)
            return
        }
        presenter.renderOutput(
            outputID, generation: request.outputGeneration, requestID: request.id.serial,
            publication: request.publication, colorAdjustment: request.colorAdjustment,
            cursor: request.cursor, scanout: request.scanout
        ) { [weak self] rendered in
            guard let self else { return }
            reply(replyTelling(rendered, of: request), to: request)
        }
    }

    private func reply(_ reply: OutputFrameReply, to request: OutputFrameRequest) {
        presentationSink?.outputReplied(reply)
        var blocked = false
        if case .blocked = reply.result { blocked = true }
        let outputID = request.outputID
        if let ready = readiness.reply(to: request.id, of: outputID, blocked: blocked) {
            presentationSink?.outputReady(outputID: outputID, request: ready)
        }
    }

    private func replyTelling(
        _ rendered: OutputRenderResult, of request: OutputFrameRequest
    ) -> OutputFrameReply {
        let result: OutputFrameReply.Result
        switch rendered.outcome {
        case .submitted:
            guard let accepted = rendered.accepted else {
                preconditionFailure("a submitted frame was not accepted")
            }
            result = .submitted(submission(accepted, for: request, rendered: rendered))
        case .unchanged: result = .unchanged
        case .blocked: result = .blocked
        case .offered: preconditionFailure("the presenter replies once the display answered")
        case .rejected: result = .rejected
        case .failed(let stage): result = .failed(stage)
        }
        return OutputFrameReply(
            request: request.id, result: result,
            copies: rendered.copies.map { RenderTakenCopies($0) }, decision: rendered.decision)
    }

    private func submission(
        _ accepted: AcceptedOutputFrame, for request: OutputFrameRequest,
        rendered: OutputRenderResult
    ) -> OutputSubmission {
        // A client buffer on the plane has no composed frame, so it compiled
        // nothing.
        var submission = OutputSubmission(
            outputID: request.outputID, outputGeneration: request.outputGeneration,
            submissionID: accepted.submissionID, acceptedNs: accepted.acceptedNs,
            contributions: accepted.contributions,
            compiledPipelines: rendered.telemetry?.compiledPipelines ?? 0)
        submission.frameSerial = accepted.frameSerial
        submission.renderNode = renderNode
        submission.displayNode = displayNode
        return submission
    }

    package func releaseSceneBaseline() { presenter?.post { $0.releaseSceneBaseline() } }

    /// Route the presenter's page flips and discarded flips to the
    /// presentation sink.
    private func installPresentationReports(_ runtime: DRMScanoutPresenter) {
        runtime.onDisplayLost = { [weak self] in self?.onDisplayLost?() }
        runtime.onOutputReady = { [weak self] outputID, generation in
            guard let self, let request = readiness.ready(outputID, generation: generation)
            else { return }
            presentationSink?.outputReady(outputID: outputID, request: request)
        }
        runtime.onOutputFlipped = { [weak self] flip in
            guard let time = flip.time else {
                self?.presentationSink?.outputPresentationDiscarded(
                    outputID: flip.outputID, outputGeneration: flip.outputGeneration,
                    submissionID: flip.submissionID)
                return
            }
            self?.presentationSink?.outputPresented(
                OutputPresentation(
                    outputID: flip.outputID, outputGeneration: flip.outputGeneration,
                    submissionID: flip.submissionID, presentationNs: time.timestampNs,
                    sequence: time.sequence, variableRefresh: flip.variableRefresh,
                    hardwareFlip: true, readyNs: flip.readyNs))
        }
        runtime.onCursorFlipped = { [weak self] commit, outputID, time in
            let commit = CursorCommitID(serial: commit)
            guard let time else {
                self?.presentationSink?.outputCursorDiscarded(commit, outputID: outputID)
                return
            }
            self?.presentationSink?.outputCursorPresented(
                commit, outputID: outputID, presentationNs: time.timestampNs,
                sequence: time.sequence)
        }
    }

    package func showsCursorOnPlane(_ image: OutputCursor?, outputID: UInt64) -> Bool {
        presenter?.showsCursorOnPlane(image, outputID: outputID) ?? false
    }

    package func commitCursor(
        _ commit: CursorCommitID, showing image: OutputCursor?, outputID: UInt64
    ) {
        guard let presenter else {
            presentationSink?.outputCursorDiscarded(commit, outputID: outputID)
            return
        }
        presenter.commitCursor(commit.serial, showing: image, outputID: outputID) {
            [weak self] isAccepted in
            if isAccepted {
                self?.presentationSink?.outputCursorSubmitted(commit, outputID: outputID)
            } else {
                self?.presentationSink?.outputCursorDiscarded(commit, outputID: outputID)
            }
        }
    }

    package func scanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche? {
        presenter?.scanoutFormats(outputID: outputID).map { scanout in
            RenderDmabufScanoutTranche(
                device: scanout.device,
                formats: scanout.formats.map {
                    RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
                })
        }
    }
}
