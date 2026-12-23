#if os(macOS)
import Foundation
import Metal
import NucleusPresentation
import NucleusGraphics
import NucleusSynchronization
import RenderModel
import Renderer
import RendererMetal
import QuartzCore

/// One render-loop delegate per output. Link identity separates successive
/// attachments. Submitted markers keep their own slot until GPU completion.
final class MetalLayerPresenter: NSObject, PresentationBackend, CAMetalDisplayLinkDelegate {
    let outputID: UInt64
    private let core: RenderCore<MetalRenderGPU>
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
    private var pendingInput: [UInt64] = []
    private var launchCheck: DesktopLaunchCheck?
    private let latency = Lock(InputLatencyLog())

    init(core: RenderCore<MetalRenderGPU>, outputID: UInt64) {
        self.core = core
        self.outputID = outputID
    }

    func invalidate() {
        precondition(Thread.current === owner)
        launchCheck = nil
        link?.invalidate()
        link = nil
        previous = nil
        attachment = nil
        publication = nil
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

    func arm() {
        requested = true
        link?.isPaused = false
    }

    func retryLaunch(_ generation: UInt64) {
        guard attachment?.generation == generation, core.needsLaunchCheck else { return }
        dirty = true
        link?.isPaused = false
    }

    func adopt(_ scene: ScenePublication, input: [UInt64]) {
        publication = scene
        pendingInput = Array((pendingInput + input).suffix(256))
        dirty = true
        link?.isPaused = false
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update)
    {
        precondition(Thread.current === owner)
        guard link === self.link, let attachment, !changingRange,
            attachment.output.gate.accepts(attachment.generation)
        else { return }
        let target = FrameTarget(
            presentation: update.targetPresentationTimestamp,
            deadline: update.targetTimestamp, previous: previous)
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
        let sample = publication.scene.samplingAnimations(at: target.presentationNanoseconds)
        sampling = publication.scene.isAnimating
        guard dirty || sampling, output.gate.usage.outstanding < 2 else { return }
        let texture = update.drawable.texture
        guard texture.width == Int(max(1, (attachment.width * attachment.scale).rounded())),
            texture.height == Int(max(1, (attachment.height * attachment.scale).rounded())),
            texture.pixelFormat == (attachment.extended ? .rgba16Float : .bgra8Unorm)
        else { return }
        offered = update.drawable
        defer { offered = nil; acquired = nil }
        let scene = sample.map { ScenePublication(scene: $0, elapsedNs: 0) } ?? publication
        let revision = scene.scene.revision
        if let observe = output.gate.observe, output.gate.usage.submitted == 0 {
            observe(.recording)
        }
        if launchCheck == nil { launchCheck = core.beginLaunchCheck(outputID: outputID) }
        let submitted = core.renderReady(backend: self, adopted: scene)
        if dirty && (submitted || core.everyOutputShows(revision)) {
            dirty = false
            if core.everyOutputShows(revision) {
                Task { @MainActor in
                    if output.gate.accepts(attachment.generation) {
                        output.services.settle(revision)
                    }
                }
            }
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
        return MetalFrameTarget(texture: drawable.texture)
    }

    func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
        precondition(Thread.current === owner)
        guard frame.outputID == outputID, let drawable = acquired,
            let marker = core.gpu.queue.makeCommandBuffer(), let attachment,
            let serial = attachment.output.gate.reserve(attachment.generation)
        else { return false }
        let revision = publication?.scene.revision
        marker.addCompletedHandler { [gate = attachment.output.gate] buffer in
            if let revision { gate.observe?(.retirement(serial: serial, revision: revision)) }
            gate.retire(serial, success: buffer.status == .completed)
        }
        let input = pendingInput
        pendingInput.removeAll()
        let check = launchCheck
        launchCheck = nil
        if !input.isEmpty || check != nil {
            drawable.addPresentedHandler {
                [latency, output = attachment.output, generation = attachment.generation]
                drawable in
                guard output.gate.accepts(generation) else { return }
                guard drawable.presentedTime > 0 else {
                    if let check {
                        if serial < 8 {
                            output.retryLaunch(generation)
                        } else {
                            check.resolve("Metal discarded the launch drawables.")
                        }
                    }
                    return
                }
                check?.resolve()
                guard !input.isEmpty else { return }
                latency.withLock {
                    $0.presented(
                        input, atNanoseconds: FrameTarget.nanoseconds(drawable.presentedTime))
                }
            }
        }
        marker.present(drawable)
        marker.commit()
        return true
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
