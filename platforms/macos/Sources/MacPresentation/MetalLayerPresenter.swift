#if os(macOS)
import Foundation
import FrameExecution
import Metal
import NucleusPresentation
import NucleusGraphics
import NucleusRendering
import RenderModel
import Renderer
import RendererMetal
import QuartzCore

/// One render-loop delegate per output. Link identity separates successive
/// attachments. Submitted frames keep their own slot until GPU completion.
final class MetalLayerPresenter: NSObject, PresentationBackend, CAMetalDisplayLinkDelegate,
    MetalPresentation
{
    let outputID: UInt64
    private let core: RenderCore<MetalRenderGPU>
    private let executor: MacRenderExecutor
    private let owner = Thread.current
    private var attachment: MacAttachment?
    private var link: CAMetalDisplayLink?
    private var previous: UInt64?
    private var demand = MacFrameDemand()
    private var sampling = false
    private var changingRange = false
    var publication: ScenePublication?
    /// At most one unused update, confined to this render loop. Its UI
    /// reply can draw until the deadline or the next update, whichever
    /// arrives first. No thread waits for that reply.
    private var offered: (target: FrameTarget, drawable: any CAMetalDrawable)?
    private var acquired: (any CAMetalDrawable)?
    /// Whether submitted commands present the acquired drawable.
    private var isPresented = false
    private var probe: WindowFrameProbe?
    private var observedSubmission: WindowFrameProbe.ID?
    private var discardRetries = 0
    private var launchCheck: DesktopLaunchCheck?

    init(core: RenderCore<MetalRenderGPU>, outputID: UInt64, executor: MacRenderExecutor) {
        self.core = core
        self.outputID = outputID
        self.executor = executor
    }

    func invalidate() {
        precondition(Thread.current === owner)
        launchCheck = nil
        link?.invalidate()
        link = nil
        previous = nil
        offered = nil
        demand = MacFrameDemand()
        sampling = false
        attachment = nil
        publication = nil
        probe = nil
        discardRetries = 0
        changingRange = false
    }

    func configure(_ value: MacAttachment, publication: ScenePublication?) {
        invalidate()
        guard value.output.gate.accepts(value.generation) else { return }
        attachment = value
        self.publication = publication
        core.attachOutputGeometry(
            outputID: outputID, logicalX: 0, logicalY: 0,
            logicalWidth: value.width, logicalHeight: value.height,
            pixelWidth: UInt32(max(1, (value.width * value.scale).rounded())),
            pixelHeight: UInt32(max(1, (value.height * value.scale).rounded())),
            fractionalScale: value.scale)
        guard value.visible else { return }
        let clock = CAMetalDisplayLink(metalLayer: value.layer)
        clock.preferredFrameLatency = 1
        clock.preferredFrameRateRange = CAFrameRateRange(upTo: value.maximumFPS)
        clock.delegate = self
        link = clock
        demand.requested = true
        demand.drawing = .redraw
        clock.add(to: .current, forMode: .default)
    }

    /// A retired drawable can still be discarded. Retry only the latest
    /// still image, at most three times per publication. An obscured window
    /// must eventually sleep even if every drawable is discarded.
    func discarded(_ generation: UInt64, serial: UInt64) {
        guard let attachment, attachment.generation == generation,
            attachment.output.gate.usage.submitted == serial, !demand.requiresPresentation,
            !sampling,
            discardRetries < 3
        else { return }
        discardRetries += 1
        redraw(generation)
    }

    func arm() {
        demand.requested = true
        link?.isPaused = false
    }

    func retryLaunch(_ generation: UInt64) {
        guard core.needsLaunchCheck else { return }
        redraw(generation)
    }

    /// Show the scene again, though the window was given it before. A later
    /// attachment draws it anyway.
    func redraw(_ generation: UInt64) {
        guard attachment?.generation == generation else { return }
        demand.adopt(unchanged: false)
        link?.isPaused = false
    }

    func adopt(_ scene: ScenePublication, probe: WindowFrameProbe?) {
        let next = scene.scene
        let unchanged =
            publication.map {
                let old = $0.scene
                return old.source === next.source && old.revision == next.revision
                    && old.lockGeneration == next.lockGeneration
                    && old.rootContexts[outputID] == next.rootContexts[outputID]
                    && old.rootLayers[outputID] == next.rootLayers[outputID]
                    && !old.isAnimating && !next.isAnimating
            } ?? false
        publication = scene
        // A clean UI turn can race the discard of the last drawable.
        // Keep that edit's observation and its remaining retry budget.
        if !unchanged { discardRetries = 0 }
        if !unchanged || probe != nil { self.probe = probe }
        demand.adopt(unchanged: unchanged)
        link?.isPaused = false
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update)
    {
        // A link whose layer has no free drawable puts its update off. When
        // AppKit then ends a transaction, it runs every update put off for the
        // display on the main thread, whichever thread the link belongs to.
        // The link's next refresh comes on its own again.
        guard Thread.current === owner else { return }
        guard link === self.link, let attachment, !changingRange,
            attachment.output.gate.accepts(attachment.generation)
        else { return }
        offered = nil
        let start = FrameTarget.nanoseconds(CACurrentMediaTime())
        var target = FrameTarget(
            presentation: update.targetPresentationTimestamp,
            deadline: update.targetTimestamp, previous: previous)
        target.callbackNanoseconds = start
        previous = target.presentationNanoseconds
        let output = attachment.output
        if publication == nil { demand.drawing = .none }
        sampling = publication?.scene.isAnimating == true
        let wantsUI = demand.takeRequest(animating: sampling)
        if output.gate.offer(target, generation: attachment.generation, requested: wantsUI) {
            Task { @MainActor in output.deliver() }
        }
        defer {
            link.isPaused =
                changingRange
                || !(demand.requested || demand.needsDraw || sampling || offered != nil)
            if link.isPaused { previous = nil }
        }
        guard demand.needsDraw || sampling || wantsUI, output.gate.usage.outstanding < 2 else {
            return
        }
        let texture = update.drawable.texture
        guard texture.width == Int(max(1, (attachment.width * attachment.scale).rounded())),
            texture.height == Int(max(1, (attachment.height * attachment.scale).rounded())),
            texture.pixelFormat == (attachment.extended ? .rgba16Float : .bgra8Unorm)
        else { return }
        offered = (target, update.drawable)
        // A retained animation or an earlier pending publication owns the
        // turn immediately, even if the UI actor is stuck.
        if demand.needsDraw || sampling { render(attachment, target: target) }
    }

    func renderReply(to target: FrameTarget) {
        if demand.requiresPresentation { demand.drawing = .reply }
        guard let attachment, let current = offered?.target,
            attachment.output.gate.accepts(attachment.generation),
            current.accepts(reply: target, at: FrameTarget.nanoseconds(CACurrentMediaTime()))
        else { return }
        render(attachment, target: target)
    }

    private func render(_ attachment: MacAttachment, target: FrameTarget) {
        defer { offered = nil; acquired = nil }
        guard let publication else { return }
        let output = attachment.output
        let scene = publication.sampled(at: target.presentationNanoseconds) ?? publication
        let revision = scene.scene.revision
        if let observe = output.gate.observe, output.gate.usage.submitted == 0 {
            observe(.recording)
        }
        if launchCheck == nil { launchCheck = core.beginLaunchCheck(outputID: outputID) }
        var outcome = OutputRenderOutcome.blocked
        observedSubmission = nil
        let before = core.compiledRecordCount
        let rendering = probe.map { _ in FrameTarget.nanoseconds(CACurrentMediaTime()) }
        var measurement: (renderer: UInt64, work: WindowFrameProbe.Work)?
        core.renderReady(backend: self, adopted: scene) {
            outcome = $0.outcome
            if let probe, let rendering, let telemetry = $0.telemetry {
                measurement = (
                    telemetry.timings.totalNs,
                    telemetry.windowWork(
                        compiled: core.compiledRecordCount &- before, probe: probe,
                        rendering: rendering,
                        reported: FrameTarget.nanoseconds(CACurrentMediaTime()))
                )
            }
        }
        if let probe, let id = observedSubmission {
            probe.observe(
                id,
                .submitted(
                    revision: revision, target: target,
                    end: FrameTarget.nanoseconds(CACurrentMediaTime()),
                    renderer: measurement?.renderer, work: measurement?.work))
        }
        // A frame drawn again shows a revision the core already counts as
        // shown, so only its own outcome tells whether it is still due.
        switch outcome {
        case .submitted, .unchanged:
            guard demand.needsDraw else { return }
            demand.drawing = .none
            guard core.everyOutputShows(revision) else { return }
            Task { @MainActor in
                if output.gate.accepts(attachment.generation) {
                    output.services.settle(revision)
                }
            }
        case .blocked, .rejected, .failed, .offered:
            demand.drawing = .redraw
        }
    }

    func presentableOutputIDs() -> [UInt64] { [outputID] }
    func wantsPresent(_ outputID: UInt64) -> Bool { demand.requiresPresentation || sampling }
    func isReadyToPresent(_ outputID: UInt64) -> Bool {
        outputID == self.outputID && offered != nil && acquired == nil && !changingRange
    }

    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {
        guard let attachment, attachment.extended != (contentRange == .extended) else { return }
        changingRange = true
        Task { @MainActor in
            attachment.output.changeRange(!attachment.extended, generation: attachment.generation)
        }
    }

    func acquireTarget(_ outputID: UInt64) -> MetalFrameTarget? {
        guard isReadyToPresent(outputID), let drawable = offered?.drawable else { return nil }
        acquired = drawable
        isPresented = false
        return MetalFrameTarget(texture: drawable.texture, presentation: self)
    }

    /// The composer has presented the drawable with the frame's own commands.
    func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
        precondition(Thread.current === owner)
        return frame.outputID == outputID && isPresented
    }

    /// Only a frame that acquired a drawable of the attachment asks.
    var residency: any MTLResidencySet {
        guard let attachment else { preconditionFailure("a frame of no attachment") }
        return attachment.layer.residencySet
    }

    /// The attachment admits the frame here and no sooner. A window resized,
    /// hidden or closed while the frame was recorded refuses it, and the
    /// drawable goes back to its layer.
    func admit() -> Admission? {
        precondition(Thread.current === owner)
        guard let drawable = acquired, !isPresented, let attachment,
            let serial = attachment.output.gate.reserve(attachment.generation)
        else { return nil }
        isPresented = true
        let gate = attachment.output.gate
        let retirement =
            gate.observe == nil
            ? nil
            : publication.map {
                MacTickGate.Stage.retirement(
                    serial: serial, revision: $0.scene.revision, drawable: drawable)
            }
        let observation = probe.map { probe in
            let id = WindowFrameProbe.ID(
                window: outputID, generation: attachment.generation, serial: serial)
            observedSubmission = id
            return (probe, id)
        }
        let completed = {
            @Sendable [executor, outputID, generation = attachment.generation]
            (feedback: (any MTL4CommitFeedback)?) in
            let success = feedback != nil
            if let (probe, id) = observation {
                let time = FrameTarget.nanoseconds(CACurrentMediaTime())
                var composition: Range<UInt64>?
                if let feedback {
                    let start = FrameTarget.nanoseconds(feedback.gpuStartTime)
                    let end = FrameTarget.nanoseconds(feedback.gpuEndTime)
                    if start > 0 && end > start { composition = start..<end }
                }
                probe.observe(
                    id, .retired(time: time, success: success, composition: composition))
            }
            if let retirement { gate.observe?(retirement) }
            if gate.retire(serial, success: success) {
                executor.send(.redraw(outputID, generation))
            }
        }
        let check = launchCheck
        launchCheck = nil
        if observation != nil || check != nil || !sampling {
            drawable.addPresentedHandler {
                [
                    output = attachment.output, generation = attachment.generation,
                    display = attachment.display, executor, outputID
                ] drawable in
                if let (probe, id) = observation {
                    probe.observe(
                        id,
                        Self.feedback(
                            drawable.presentedTime, display: display?.id,
                            refresh: display?.refresh ?? .unknown))
                }
                guard output.gate.accepts(generation) else { return }
                guard drawable.presentedTime > 0 else {
                    if let check {
                        if serial < 8 {
                            output.retryLaunch(generation)
                        } else {
                            check.resolve("Metal discarded the launch drawables.")
                        }
                    } else {
                        executor.send(.discarded(outputID, generation, serial))
                    }
                    return
                }
                check?.resolve()
            }
        }
        return (drawable, completed)
    }

    static func feedback(
        _ seconds: Double, display: UInt64?, refresh: WindowFrameProbe.Refresh
    ) -> WindowFrameProbe.Event {
        guard seconds.isFinite, seconds > 0 else { return .discarded }
        return .presented(
            .init(
                time: FrameTarget.nanoseconds(seconds), source: .drawable,
                output: display, refresh: refresh))
    }

    func present(_ frame: RecordedFrame) -> PresentationAnswer {
        guard frame.outputID == outputID, acquired != nil else { return .refused }
        acquired = nil
        return .accepted
    }

    /// An unsubmitted drawable returns to the layer's pool when released.
    func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID else { return }
        acquired = nil
    }

    func didPresentFrame() {}

}
#endif
