import Glibc
package import NucleusRendering
package import CompositorRendererLinux
package import CompositorServer
internal import Layers
import RenderHost
package import RenderModel
internal import Renderer

/// The session's outputs on DRM connectors. The desktop lives on the main
/// actor, beside the session's loop, and each GPU's renderer and each display
/// device on a thread of its own. A frame that was asked for is drawn,
/// committed and flipped without the loop, which meanwhile serves clients and
/// input.
@MainActor
package final class DRMOutputBackend: OutputBackend {
    private let server: NucleusCompositorServer
    package let time = DesktopTimeSource()
    private var presenter: DRMScanoutPresenter?
    /// The server's render service, once brought up. The session's loop has it
    /// deliver the renderer's and the displays' answers.
    package private(set) var renderService: DesktopRenderService?
    package weak var presentationSink: (any OutputPresentationSink)?
    /// A display device came, changed or went without udev saying so first,
    /// as one that stops answering does, or a GPU's device was lost for good:
    /// the outputs need reconciling.
    package var onDevicesChanged: (@MainActor () -> Void)?
    /// A GPU's renderer joined at the place given in the server's
    /// `renderDevices`, which holds nothing any client committed before.
    package var onRendererJoined: (@MainActor (Int) -> Void)?
    private var readiness = OutputReadiness()
    private let wake: @Sendable () -> Void
    /// udev's reports of the DRM nodes, heard from before the session reads
    /// its devices, so no hotplug between that read and bring-up is missed.
    private let hotplug = DrmNodeMonitor()

    /// - Parameters:
    ///   - server: The server whose render service a brought-up backend is.
    ///   - wake: Gets the session's loop to turn once an answer waits. Any
    ///     thread calls it.
    package init(server: NucleusCompositorServer, wake: @escaping @Sendable () -> Void) {
        self.server = server
        self.wake = wake
    }

    /// Bring up a renderer on each of `gpus`, the primary GPU first, and KMS
    /// presentation on each GPU's displays, primary nodes the presenter
    /// adopts. `seat` names the display devices of the session's seat that
    /// stay closed until a display connects, and how to open one then.
    /// `closeDisplay` ends a node on the main actor, after the last object
    /// using it is released: once its device closed, in `end`, or when
    /// bring-up fails. Throws when a GPU or a display device is unavailable,
    /// or when udev cannot report the devices.
    package func bringUp(
        gpus: [DisplayGPU],
        seat: SeatDisplays,
        closeDisplay: @escaping @Sendable (Int32) -> Void,
        enableValidation: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) async throws(DisplayBringUpFailure) {
        precondition(presenter == nil, "the render runtime is already up")
        precondition(!gpus.isEmpty, "a session renders on at least one GPU")
        // Client synchronization waits on the CPU and hands each GPU a sync
        // file, so the primary GPU's node, which stays for the session, serves
        // every client.
        let primary = gpus[0].renderPath
        guard let synchronization = DrmClientSynchronization(renderNode: primary) else {
            for display in gpus.flatMap(\.displays) { closeDisplay(display.fileDescriptor) }
            throw .noRenderer(renderNode: primary)
        }
        guard hotplug != nil else {
            for display in gpus.flatMap(\.displays) { closeDisplay(display.fileDescriptor) }
            throw .noDeviceReports
        }
        let answers = RenderAnswers(wake: wake)
        let runtime = try await DRMScanoutPresenter.create(
            gpus: gpus, seat: seat, enableValidation: enableValidation,
            resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink,
            answers: answers, close: closeDisplay)
        presenter = runtime
        let service = DesktopRenderService(requests: runtime, answers: answers)
        renderService = service
        server.install(service, on: runtime.renderDevices, synchronization: synchronization)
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

    /// The thread of the renderer or of a display that has spent longest on
    /// the piece of work it runs now; nil while all sleep or before bring-up.
    package var busiestOwner: BusyOwner? { presenter?.busiestOwner }

    /// Each render device and its driver, the primary GPU's first, once
    /// brought up.
    package var renderDeviceDescription: String? {
        presenter?.renderDevices.sorted { $0.key < $1.key }.map(\.value.description)
            .joined(separator: "; ")
    }

    /// Readable while udev has a report of a DRM node; -1 when udev cannot
    /// report them.
    package var hotplugFileDescriptor: Int32 { hotplug?.fileDescriptor ?? -1 }

    /// Take udev's reports of DRM nodes. Returns whether the outputs need
    /// reconciling. Nothing is read from a device here.
    package func hearHotplug() -> Bool {
        guard let events = hotplug?.drain(), let presenter else { return false }
        return presenter.hear(events)
    }

    /// Discover and globally allocate every connected DRM output without changing
    /// live KMS bindings. The output topology owner applies the returned proposal.
    package func proposeTopology() async -> OutputTopologyProposal? {
        await presenter?.proposeTopology()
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

    /// Make the applied outputs current, then close every display device no
    /// output shows that has no display or is gone.
    package func commit(
        generation: UInt64, appliedOutputIDs: Set<UInt64>
    ) async -> [UInt64: UInt64] {
        guard let presenter else { return [:] }
        presenter.commitTopology(generation: generation, appliedOutputIDs: appliedOutputIDs)
        let bindings = presenter.bindingGenerations
        await presenter.closeEmptyDisplays()
        return bindings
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

    /// Take no more frames, and show the last ones without color programs.
    /// `done` hears in a later turn of the session's loop.
    package func clearColor(_ done: @escaping @MainActor () -> Void) {
        guard let presenter else { preconditionFailure("the render runtime is not up") }
        presenter.clearColor(done)
    }

    /// Take frames again after `clearColor`.
    package func showAgain() { presenter?.showAgain() }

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
            targetNs: request.targetNs, bounds: request.bounds, publication: request.publication,
            colorAdjustment: request.colorAdjustment,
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
        submission.renderNode = presenter?.renderPath(of: request.outputID)
        submission.displayNode = presenter?.displayPath(of: request.outputID)
        return submission
    }

    package func releaseSceneBaseline() {
        guard let presenter else { return }
        for place in presenter.renderDevices.keys {
            presenter.post(to: place) { $0.releaseSceneBaseline() }
        }
    }

    /// The renderer at `place` joined: the desktop learns what its device can
    /// do, and the service hears when it fails.
    private func rendererJoined(_ place: Int) {
        guard let presenter, let identity = presenter.renderDevices[place] else { return }
        server.renderDevices[place] = RenderDeviceFacts(identity)
        renderService?.rendererJoined(place)
        onRendererJoined?(place)
    }

    /// Route the presenter's page flips and discarded flips to the
    /// presentation sink, and its renderers' comings and goings to the
    /// desktop.
    private func installPresentationReports(_ runtime: DRMScanoutPresenter) {
        runtime.onDevicesChanged = { [weak self] in self?.onDevicesChanged?() }
        runtime.onRendererJoined = { [weak self] place in self?.rendererJoined(place) }
        runtime.onRendererLeft = { [weak self] place in self?.server.renderDevices[place] = nil }
        renderService?.onRendererLost = { [weak self, weak runtime] place in
            if runtime?.loseRenderer(at: place) == true { self?.onDevicesChanged?() }
        }
        runtime.onOutputReady = { [weak self] outputID, generation in
            guard let self, let request = readiness.ready(outputID, generation: generation)
            else { return }
            presentationSink?.outputReady(outputID: outputID, request: request)
        }
        runtime.onPhase = { [weak self] id, phase in
            self?.presentationSink?.outputPhase(
                outputID: id, timestampNs: phase.timestampNs, imageErrorNs: phase.errorNs)
        }
        func presentation(_ flip: ScanoutFlip, _ time: ScanoutFlip.Time) -> OutputPresentation {
            OutputPresentation(
                outputID: flip.outputID, outputGeneration: flip.outputGeneration,
                submissionID: flip.submissionID, presentationNs: time.timestampNs,
                sequence: time.sequence, refreshCount: time.refreshCount,
                variableRefresh: flip.variableRefresh,
                hardwareFlip: true, readyNs: flip.readyNs, cursor: flip.cursor,
                receiptOnly: !time.isVblank)
        }
        runtime.onOutputFlipped = { [weak self] flip in
            self?.presentationSink?.outputCompleted(presentation(flip, flip.time))
        }
        runtime.onOutputVisible = { [weak self] flip, time in
            self?.presentationSink?.outputPresented(presentation(flip, time))
        }
        runtime.onCursorFlipped = { [weak self] outputID, time, place in
            self?.presentationSink?.outputCursorPresented(
                OutputCursorPresentation(
                    outputID: outputID, presentationNs: time.timestampNs, sequence: time.sequence,
                    isVblank: time.isVblank, place: place))
        }
        runtime.onCursorRefused = { [weak self] outputID in
            self?.presentationSink?.outputCursorRefused(outputID: outputID)
        }
    }

    package func authorizeCursor(_ cursor: OutputCursor?, outputID: UInt64) -> Bool {
        presenter?.authorizeCursor(cursor, outputID: outputID) ?? true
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
