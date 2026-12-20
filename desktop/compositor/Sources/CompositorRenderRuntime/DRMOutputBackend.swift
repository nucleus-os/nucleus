import Glibc
package import NucleusRendering
package import CompositorRendererLinux
package import CompositorServer
internal import Layers
import RenderHost
package import RenderModel
internal import Renderer

// The DRM output backend: brings up the Swift render path over a DRM master fd,
// discovers, attaches, and retires connectors, drives per-frame rendering, and
// routes client-buffer uploads, DRM events, and session pause/resume into the
// shared retained tree.
//
// The Swift-authoritative DRM primary-node session (`DrmSession`) was cleaved out
// of this file into the compositor package's `CompositorRenderSession`
// target: it references no renderer, so it is the dependency-clean half. This
// remainder stays renderer-coupled (it imports the cxx-interop `Renderer`
// graph) and relocates to the compositor package alongside that cluster.
//
// The owner and its entire API are main-actor-isolated: the render path runs on
// the compositor's single main-loop thread alongside the commit sink and tree.

@MainActor
package final class DRMOutputBackend: OutputBackend {
    private let server: NucleusCompositorServer
    package let time = DesktopTimeSource()
    private var presenter: DRMScanoutPresenter?
    /// The server's render service, once brought up. The session's loop gives
    /// it a turn.
    package private(set) var renderService: DesktopRenderService?
    package weak var presentationSink: (any OutputPresentationSink)?
    private var renderNode: String?
    private var displayNode: String?
    /// The request each output's binding could not take, until it can.
    private var blocked: [UInt64: (generation: UInt64, request: FrameRequestID)] = [:]

    package init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// Bring up the renderer on the GPU of `renderNode` and KMS presentation on
    /// the display device `displayFd`, a primary node the presenter adopts;
    /// `closeDisplay` ends it once the last object using it is released,
    /// including when bring-up fails. Throws when the GPU or the display
    /// device is unavailable.
    package func bringUp(
        renderNode: String,
        displayNode: String,
        displayFd: Int32,
        closeDisplay: @escaping @Sendable (Int32) -> Void,
        enableValidation: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) throws(OutputBackendBringUpFailure) {
        precondition(presenter == nil, "the render runtime is already up")
        guard let synchronization = DrmClientSynchronization(renderNode: renderNode),
            let device = CompositorRenderer.create(
                renderNode: renderNode,
                enableValidation: enableValidation,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else {
            closeDisplay(displayFd)
            throw .noRenderer(renderNode: renderNode)
        }
        let runtime: DRMScanoutPresenter
        do {
            runtime = try DRMScanoutPresenter.create(
                renderer: device, renderPath: renderNode, displayFd: displayFd,
                displayPath: displayNode, close: closeDisplay)
        } catch {
            throw .display(error)
        }
        self.renderNode = renderNode
        self.displayNode = displayNode
        presenter = runtime
        let service = DesktopRenderService(renderer: device)
        renderService = service
        server.install(service, over: device, synchronization: synchronization)
        installPresentationReports(runtime)
    }

    /// The render device and its driver, once brought up.
    package var renderDeviceDescription: String? {
        presenter?.renderer.deviceDescription
    }

    /// Discover and globally allocate every connected DRM output without changing
    /// live KMS bindings. The output topology owner applies the returned proposal.
    package func proposeTopology() -> OutputTopologyProposal? {
        presenter?.display.proposeTopology()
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
            for id in changes.retiring { forgetBinding(id) }
        }
        return result
    }

    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        presenter?.reconfigure(outputID, attachment) ?? false
    }

    /// Whether an output is currently set to drive variable refresh.
    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        presenter?.display.adaptiveSyncEnabled(outputID: outputID) ?? false
    }

    package func retire(_ outputIDs: Set<UInt64>) -> RendererRetirementResult {
        let result = presenter?.retireOutputs(outputIDs) ?? .complete
        if result == .complete {
            for id in outputIDs { forgetBinding(id) }
        }
        return result
    }

    private func forgetBinding(_ outputID: UInt64) { blocked[outputID] = nil }

    package func commit(generation: UInt64, appliedOutputIDs: Set<UInt64>) -> [UInt64: UInt64] {
        guard let display = presenter?.display else { return [:] }
        display.commitTopology(generation: generation, appliedOutputIDs: appliedOutputIDs)
        return display.bindingGenerations
    }

    /// Capture what the display controller scans out of `outputID`'s next
    /// frame, through `completion`. False, without calling it, when the output
    /// has no writeback connector.
    package func captureScannedOut(
        outputID: UInt64, completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> Bool {
        presenter?.display.captureNextScannedOutFrame(
            outputID: outputID, completion: completion) ?? false
    }

    /// Writeback and slot-retirement fences for the reactor.
    package var pendingCompletionFences: [Int32] {
        presenter?.pendingCompletionFences ?? []
    }

    /// Drain pending DRM events (page-flip completions) on the master fd. Called
    /// from the reactor's DRM-readiness handler.
    package func handleDrmEvents() {
        presenter?.handleDrmEvents()
    }

    /// Suspend the render session on VT-switch-away (drop DRM master + cancel
    /// pending flips).
    @discardableResult
    package func pauseSession() -> RendererRetirementResult {
        presenter?.pauseSession() ?? .complete
    }

    /// Resume the render session on VT-switch-back (reacquire DRM master).
    @discardableResult
    package func resumeSession() -> Bool {
        presenter?.resumeSession() ?? false
    }

    package func prepareShutdown() -> RendererRetirementResult {
        presenter?.prepareShutdown() ?? .complete
    }

    /// Render `request`'s scene and flip it on its output. The reply comes
    /// once the display answered the frame.
    package func render(_ request: OutputFrameRequest) {
        Task.immediate {
            let reply = await reply(to: request)
            presentationSink?.outputReplied(reply)
        }
    }

    private func reply(to request: OutputFrameRequest) async -> OutputFrameReply {
        guard let presenter else {
            return OutputFrameReply(request: request.id, result: .failed(.unavailable))
        }
        let outputID = request.outputID
        blocked[outputID] = nil
        let rendered = await presenter.renderOutput(
            outputID, generation: request.outputGeneration, requestID: request.id.serial,
            publication: request.publication, colorAdjustment: request.colorAdjustment,
            cursor: request.cursor, scanout: request.scanout)
        let result: OutputFrameReply.Result
        switch rendered.outcome {
        case .submitted:
            guard let accepted = rendered.accepted else {
                preconditionFailure("a submitted frame was not accepted")
            }
            result = .submitted(submission(accepted, for: request, rendered: rendered))
        case .unchanged: result = .unchanged
        case .blocked:
            blocked[outputID] = (request.outputGeneration, request.id)
            result = .blocked
        case .offered: preconditionFailure("the presenter returns once the display answered")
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

    package func releaseSceneBaseline() { presenter?.renderer.releaseSceneBaseline() }

    /// Route the presenter's page flips and discarded flips to the
    /// presentation sink.
    private func installPresentationReports(_ runtime: DRMScanoutPresenter) {
        runtime.onOutputReady = { [weak self] outputID, generation in
            guard let self, let blocked = self.blocked[outputID],
                blocked.generation == generation
            else { return }
            self.blocked[outputID] = nil
            self.presentationSink?.outputReady(outputID: outputID, request: blocked.request)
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
        runtime.onCursorFlipped = { [weak self] outputID, time in
            self?.presentationSink?.outputCursorPresented(
                outputID: outputID, presentationNs: time.timestampNs, sequence: time.sequence)
        }
    }

    package func showsCursorOnPlane(_ image: OutputCursor?, outputID: UInt64) -> Bool {
        presenter?.display.showsCursorOnPlane(image, outputID: outputID) ?? false
    }

    package func commitCursor(_ image: OutputCursor?, outputID: UInt64) -> Bool {
        guard let presenter, presenter.display.commitCursor(image, outputID: outputID) else {
            return false
        }
        presentationSink?.outputCursorSubmitted(outputID: outputID)
        return true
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

/// Why the DRM output backend could not come up.
package enum OutputBackendBringUpFailure: Error, Equatable, CustomStringConvertible {
    /// No renderer came up on the render node.
    case noRenderer(renderNode: String)
    /// The display device could not present the renderer's frames.
    case display(DisplayBringUpFailure)

    package var description: String {
        switch self {
        case .noRenderer(let renderNode): "no renderer came up on \(renderNode)"
        case .display(let failure): "\(failure)"
        }
    }
}
