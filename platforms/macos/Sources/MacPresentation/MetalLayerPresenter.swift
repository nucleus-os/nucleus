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
    private var requested = false
    private var dirty = false
    private var sampling = false
    private var changingRange = false
    var publication: ScenePublication?
    private var offered: (any CAMetalDrawable)?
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
        clock.preferredFrameRateRange = CAFrameRateRange(upTo: value.maximumFPS)
        clock.delegate = self
        link = clock
        requested = true
        dirty = true
        clock.add(to: .current, forMode: .default)
    }

    /// A retired drawable can still be discarded. Retry only the latest
    /// still image, at most three times per publication. An obscured window
    /// must eventually sleep even if every drawable is discarded.
    func discarded(_ generation: UInt64, serial: UInt64) {
        guard let attachment, attachment.generation == generation,
            attachment.output.gate.usage.submitted == serial, !dirty, !sampling,
            discardRetries < 3
        else { return }
        discardRetries += 1
        redraw(generation)
    }

    func arm() {
        requested = true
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
        dirty = true
        link?.isPaused = false
    }

    func adopt(_ scene: ScenePublication, probe: WindowFrameProbe?) {
        publication = scene
        self.probe = probe
        discardRetries = 0
        dirty = true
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
        let start = probe == nil ? nil : FrameTarget.nanoseconds(CACurrentMediaTime())
        var target = FrameTarget(
            presentation: update.targetPresentationTimestamp,
            deadline: update.targetTimestamp, previous: previous)
        target.callbackNanoseconds = start
        previous = target.presentationNanoseconds
        let output = attachment.output
        if output.gate.offer(target, generation: attachment.generation, requested: requested) {
            Task { @MainActor in output.deliver() }
        }
        requested = false
        defer {
            link.isPaused = changingRange || !(requested || dirty || sampling)
            if link.isPaused { previous = nil }
        }
        guard let publication else { dirty = false; sampling = false; return }
        let sample = publication.sampled(at: target.presentationNanoseconds)
        sampling = publication.scene.isAnimating
        guard dirty || sampling, output.gate.usage.outstanding < 2 else { return }
        let texture = update.drawable.texture
        guard texture.width == Int(max(1, (attachment.width * attachment.scale).rounded())),
            texture.height == Int(max(1, (attachment.height * attachment.scale).rounded())),
            texture.pixelFormat == (attachment.extended ? .rgba16Float : .bgra8Unorm)
        else { return }
        offered = update.drawable
        defer { offered = nil; acquired = nil }
        let scene = sample ?? publication
        let revision = scene.scene.revision
        if let observe = output.gate.observe, output.gate.usage.submitted == 0 {
            observe(.recording)
        }
        if launchCheck == nil { launchCheck = core.beginLaunchCheck(outputID: outputID) }
        var outcome = OutputRenderOutcome.blocked
        observedSubmission = nil
        let before = core.compiledRecordCount
        var measurement: RenderFrameTelemetry?
        core.renderReady(backend: self, adopted: scene) {
            outcome = $0.outcome
            if probe != nil { measurement = $0.telemetry }
        }
        if let probe, let id = observedSubmission {
            probe.observe(
                id,
                .submitted(
                    revision: revision, target: target,
                    end: FrameTarget.nanoseconds(CACurrentMediaTime()),
                    renderer: measurement?.timings.totalNs,
                    work: measurement?.windowWork(compiled: core.compiledRecordCount &- before)))
        }
        // A frame drawn again shows a revision the core already counts as
        // shown, so only its own outcome tells whether it is still due.
        switch outcome {
        case .submitted, .unchanged:
            guard dirty else { return }
            dirty = false
            guard core.everyOutputShows(revision) else { return }
            Task { @MainActor in
                if output.gate.accepts(attachment.generation) {
                    output.services.settle(revision)
                }
            }
        case .blocked, .rejected, .failed, .offered:
            dirty = true
        }
    }

    func presentableOutputIDs() -> [UInt64] { [outputID] }
    func wantsPresent(_ outputID: UInt64) -> Bool { dirty || sampling }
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
        guard isReadyToPresent(outputID), let drawable = offered else { return nil }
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
            @Sendable [executor, outputID, generation = attachment.generation] (success: Bool) in
            if let (probe, id) = observation {
                probe.observe(
                    id,
                    .retired(time: FrameTarget.nanoseconds(CACurrentMediaTime()), success: success))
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
