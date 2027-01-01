import Foundation
import FrameExecution
import Metal
import BitmeadowPresentation
import BitmeadowGraphics
import BitmeadowRendering
import RenderModel
import Renderer
import RendererMetal
import QuartzCore

/// A single transfer from the acquisition worker to the render thread.
#if os(macOS)
struct MacTransitionDrawable: @unchecked Sendable {
    let attachment: AppleAttachment
    let drawable: (any CAMetalDrawable)?
}
#endif

/// A visible layer keeps its clock across ordinary resizes. The attachment generation
/// fences recording, while submitted frames keep their slots until completion.
final class MetalLayerPresenter: NSObject, PresentationBackend, CAMetalDisplayLinkDelegate,
    MetalPresentation
{
    let outputID: UInt64
    private let core: RenderCore<MetalRenderGPU>
    private let executor: AppleRenderExecutor
    private let owner = Thread.current
    private var attachment: AppleAttachment?
    private var link: CAMetalDisplayLink?
    var isVisible: Bool { attachment?.visible == true }
    private var acquiring = false
    #if os(macOS)
    /// The moving window's layout that waits for a drawable.
    private var pendingTransition: FrameTarget?
    /// A drawable acquired for the moving window's size before its layout.
    private var prefetched: (any CAMetalDrawable)?
    #endif
    private var previous: UInt64?
    private var demand = AppleFrameDemand()
    private var sampling = false
    private var changingRange = false
    private var needsLayout = false
    var publication: ScenePublication?
    /// At most one unused update, confined to this render loop. Its UI
    /// reply can draw until the deadline or the next update, whichever
    /// arrives first. No thread waits for that reply.
    private var offered: (target: FrameTarget, drawable: any CAMetalDrawable)? {
        didSet {
            expiry?.invalidate()
            expiry = nil
        }
    }
    private var expiry: Timer?
    private var acquired: (any CAMetalDrawable)?
    /// Whether submitted commands present the acquired drawable.
    private var isPresented = false
    private var probe: WindowFrameProbe?
    private var observedSubmission: WindowFrameProbe.ID?
    #if os(macOS)
    private var launchCheck: DesktopLaunchCheck?
    #endif

    init(core: RenderCore<MetalRenderGPU>, outputID: UInt64, executor: AppleRenderExecutor) {
        self.core = core
        self.outputID = outputID
        self.executor = executor
    }

    func invalidate() {
        precondition(Thread.current === owner)
        #if os(macOS)
        launchCheck = nil
        abandonTransition()
        prefetched = nil
        #endif
        link?.invalidate()
        link = nil
        previous = nil
        offered = nil
        demand = AppleFrameDemand()
        sampling = false
        attachment = nil
        publication = nil
        probe = nil
        changingRange = false
    }

    func configure(_ value: AppleAttachment, publication: ScenePublication?) {
        guard value.output.gate.accepts(value.generation) else { return }
        #if os(macOS)
        abandonTransition()
        #endif
        let geometry = value.geometry
        let old = attachment?.geometry
        if !value.visible || attachment?.layer !== value.layer
            || old?.displayID != geometry.displayID
        {
            invalidate()
        }
        if old?.refresh != geometry.refresh || old?.maximumFPS != geometry.maximumFPS {
            previous = nil
        }
        offered = nil
        changingRange = false
        probe = nil
        attachment = value
        needsLayout = value.needsLayout
        self.publication = publication
        if old?.pixels != geometry.pixels {
            core.attachOutputGeometry(
                outputID: outputID, logicalX: 0, logicalY: 0,
                logicalWidth: geometry.size.width, logicalHeight: geometry.size.height,
                pixelWidth: UInt32(geometry.pixels.width),
                pixelHeight: UInt32(geometry.pixels.height),
                fractionalScale: geometry.scale)
        } else if value.visible {
            // Keep the output history, but owe a whole image even when
            // restoring a layer at its previous size.
            core.updateOutputGeometry(
                outputID: outputID, logicalX: 0, logicalY: 0,
                logicalWidth: geometry.size.width, logicalHeight: geometry.size.height,
                fractionalScale: geometry.scale)
        }
        guard value.visible else { return }
        demand.requested = true
        demand.drawing = .redraw
        #if os(macOS)
        if value.transitioning {
            link?.invalidate()
            link = nil
            previous = nil
            sampling = false
            // Acquire while the UI lays out this size.
            if let early = prefetched, !fits(early, value) { prefetched = nil }
            if prefetched == nil { requestDrawable(value) }
            return
        }
        prefetched = nil
        #endif
        if let link {
            if old?.maximumFPS != geometry.maximumFPS {
                link.preferredFrameRateRange = CAFrameRateRange(upTo: geometry.maximumFPS)
            }
            link.isPaused = false
        } else if !acquiring {
            installDisplayLink(value)
        }
    }

    private func installDisplayLink(_ value: AppleAttachment) {
        let geometry = value.geometry
        let clock = CAMetalDisplayLink(metalLayer: value.layer)
        clock.preferredFrameLatency = 1
        clock.preferredFrameRateRange = CAFrameRateRange(upTo: geometry.maximumFPS)
        clock.delegate = self
        link = clock
        clock.add(to: .current, forMode: .default)
        value.output.gate.observe?(.linkCreated)
    }

    func arm() {
        demand.requested = true
        link?.isPaused = false
    }

    /// Decoded pictures change the renderer's image generation. Only
    /// ask the UI for a scene if we have no usable one.
    func resourcesReady() {
        guard publication != nil, !needsLayout else { return arm() }
        demand.adopt(checkDamage: true)
        link?.isPaused = false
    }

    #if os(macOS)
    func retryLaunch(_ generation: UInt64) {
        guard core.needsLaunchCheck else { return }
        redraw(generation)
    }
    #endif

    /// Show the scene again, though the window was given it before. A later
    /// attachment draws it anyway.
    func redraw(_ generation: UInt64) {
        guard attachment?.generation == generation else { return }
        demand.adopt(checkDamage: false)
        link?.isPaused = false
    }

    func adopt(_ scene: ScenePublication, publisher: UInt64, probe observation: WindowFrameProbe?) {
        // Only our own layout reply can make this viewport drawable.
        if !isVisible || (needsLayout && publisher != outputID) {
            publication = scene
            return
        }
        let probe = publisher == outputID ? observation : nil
        let next = scene.scene
        let stableRoots =
            publication.map {
                let old = $0.scene
                return old.source === next.source
                    && old.lockGeneration == next.lockGeneration
                    && old.rootContexts[outputID] == next.rootContexts[outputID]
                    && old.rootLayers[outputID] == next.rootLayers[outputID]
            } ?? false
        let sameRevision = publication?.scene.revision == next.revision
        let canRest =
            publisher != outputID && stableRoots && !sampling
            && !demand.needsDraw && !demand.requested && !changingRange && offered == nil
            && core.settleIndependentWindow(outputID, scene: next)
        publication = scene
        // A clean UI turn can come before the last edit is drawn. Keep that
        // edit's observation.
        if !stableRoots || !sameRevision || probe != nil { self.probe = probe }
        if canRest {
            link?.isPaused = true
            previous = nil
            attachment?.output.gate.observe?(.independent(next.revision))
            return
        }
        // A shared revision may include edits to several windows. Check
        // damage for peers without forcing presentation of identical pixels.
        demand.adopt(
            checkDamage: stableRoots && !sampling && !core.needsAnimation(outputID, scene: next)
                && (sameRevision || publisher != outputID))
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
        attachment.output.gate.observe?(.tick)
        var target = FrameTarget(
            presentation: update.targetPresentationTimestamp,
            deadline: update.targetTimestamp, previous: previous)
        target.callbackNanoseconds = start
        previous = target.presentationNanoseconds
        let output = attachment.output
        // AppKit may keep the next submitted image for an entire Space
        // transition. Never draw the old logical viewport at the new size.
        if publication == nil || needsLayout { demand.drawing = .none }
        sampling =
            !needsLayout
            && publication.map { core.needsAnimation(outputID, scene: $0.scene) } == true
        let wantsUI = demand.takeRequest(animating: sampling)
        if output.gate.offer(target, generation: attachment.generation, requested: wantsUI) {
            Task { @MainActor in output.deliver() }
        }
        defer { updatePacing() }
        guard demand.needsDraw || sampling || wantsUI, output.gate.usage.outstanding < 2 else {
            return
        }
        let texture = update.drawable.texture
        guard texture.width == Int(attachment.geometry.pixels.width),
            texture.height == Int(attachment.geometry.pixels.height),
            texture.pixelFormat == (attachment.extended ? .rgba16Float : .bgra8Unorm)
        else { return }
        offered = (target, update.drawable)
        // A retained animation or an earlier pending publication owns the
        // turn immediately, even if the UI actor is stuck.
        if demand.needsDraw || sampling {
            render(attachment, target: target)
            return
        }
        // A busy UI or a publisher waiting for credit may never reply to
        // this tick. The link may need this very slot for its next update.
        let now = FrameTarget.nanoseconds(CACurrentMediaTime())
        guard let deadline = target.deadlineNanoseconds, deadline > now else {
            offered = nil
            return
        }
        expiry = Timer.scheduledTimer(
            timeInterval: Double(deadline - now) / 1e9, target: self,
            selector: #selector(expireOffer(_:)), userInfo: nil, repeats: false)
    }

    @objc private func expireOffer(_ timer: Timer) {
        guard timer === expiry else { return }
        offered = nil
        updatePacing()
        // Drain the update's autorelease pool even if no commands arrive.
        CFRunLoopStop(CFRunLoopGetCurrent())
    }

    /// A UI reply or expiry can end the turn between display callbacks.
    /// Do not request a drawable just to discover that the window is idle.
    private func updatePacing() {
        guard let link else { return }
        link.isPaused =
            changingRange || !(demand.requested || demand.needsDraw || sampling || offered != nil)
        if link.isPaused { previous = nil }
    }

    func renderReply(to target: FrameTarget, generation: UInt64) {
        guard let attachment, attachment.generation == generation,
            attachment.output.gate.accepts(generation)
        else { return }
        // Only this window's reply can satisfy its layout request. Another
        // window may have published the shared scene in the meantime.
        if needsLayout {
            needsLayout = false
            demand.drawing = .redraw
        }
        if demand.requiresPresentation { demand.drawing = .reply }
        #if os(macOS)
        if attachment.transitioning {
            abandonTransition()
            pendingTransition = target
            if let early = prefetched {
                prefetched = nil
                renderTransition(attachment, into: early)
            } else {
                requestDrawable(attachment)
            }
            return
        }
        #endif
        guard let current = offered?.target, current == target else { return }
        guard current.accepts(reply: target, at: FrameTarget.nanoseconds(CACurrentMediaTime()))
        else {
            // Keep the pending draw, but release this expired offer now.
            // The display link may need its slot to deliver the next one.
            offered = nil
            return
        }
        render(attachment, target: target)
        // This publication may have started an animation on a still link.
        sampling = publication.map { core.needsAnimation(outputID, scene: $0.scene) } == true
        updatePacing()
    }

    #if os(macOS)
    /// No frame follows the layout that waited.
    private func abandonTransition() {
        guard let target = pendingTransition else { return }
        pendingTransition = nil
        attachment?.output.transitionFrames.fail(target)
    }

    private func fits(_ drawable: any CAMetalDrawable, _ value: AppleAttachment) -> Bool {
        drawable.texture.width == Int(value.geometry.pixels.width)
            && drawable.texture.height == Int(value.geometry.pixels.height)
            && drawable.texture.pixelFormat == (value.extended ? .rgba16Float : .bgra8Unorm)
    }

    // A busy layer must never block the render loop serving other windows.
    // Keep one acquisition in flight.
    private func requestDrawable(_ value: AppleAttachment) {
        guard !acquiring else { return }
        acquiring = true
        DispatchQueue.global(qos: .userInteractive).async { [executor] in
            autoreleasepool {
                value.output.gate.observe?(.acquiring)
                let drawable =
                    value.output.gate.accepts(value.generation) ? value.layer.nextDrawable() : nil
                executor.send(
                    .drawable(MacTransitionDrawable(attachment: value, drawable: drawable)))
            }
        }
    }

    func receive(_ result: MacTransitionDrawable) {
        guard let attachment, attachment.output === result.attachment.output else { return }
        acquiring = false
        guard attachment.visible, attachment.output.gate.accepts(attachment.generation) else {
            return
        }
        guard attachment.transitioning else {
            installDisplayLink(attachment)
            return
        }
        // The layer gave a drawable of the size it had when asked. A size
        // or layer that has moved on since needs another.
        guard attachment.generation == result.attachment.generation,
            let drawable = result.drawable
        else {
            if result.drawable == nil && attachment.generation == result.attachment.generation {
                // The layer has none to give. The next size asks again.
                abandonTransition()
            } else {
                requestDrawable(attachment)
            }
            return
        }
        guard fits(drawable, attachment) else {
            requestDrawable(attachment)
            return
        }
        if pendingTransition == nil {
            prefetched = drawable
        } else {
            renderTransition(attachment, into: drawable)
        }
    }

    /// Draw the layout that waits and hand its frame to the main thread,
    /// which presents it in the transaction that moves the window. Every
    /// layout gets one answer.
    private func renderTransition(_ attachment: AppleAttachment, into drawable: any CAMetalDrawable)
    {
        guard let target = pendingTransition else { return }
        pendingTransition = nil
        let output = attachment.output
        guard output.gate.usage.outstanding < 2 else {
            return output.transitionFrames.fail(target)
        }
        offered = (target, drawable)
        isPresented = false
        render(attachment, target: target)
        guard isPresented else { return output.transitionFrames.fail(target) }
        output.transitionFrames.finish(
            AppleTransitionFrame(
                pixels: attachment.geometry.pixels, target: target, drawable: drawable))
        output.transitionFrameFinished()
    }

    #endif

    private func render(_ attachment: AppleAttachment, target: FrameTarget) {
        defer { offered = nil; acquired = nil }
        guard let publication else { return }
        let output = attachment.output
        let scene = publication.sampled(at: target.presentationNanoseconds) ?? publication
        let revision = scene.scene.revision
        if let observe = output.gate.observe, output.gate.usage.submitted == 0 {
            observe(.recording)
        }
        #if os(macOS)
        if launchCheck == nil { launchCheck = core.beginLaunchCheck(outputID: outputID) }
        #endif
        var outcome = OutputRenderOutcome.blocked
        observedSubmission = nil
        let before = core.compilation
        let rendering = probe.map { _ in FrameTarget.nanoseconds(CACurrentMediaTime()) }
        let cpuStart = probe.map { _ in clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
        var measurement: (renderer: UInt64, work: WindowFrameProbe.Work)?
        core.renderReady(backend: self, adopted: scene, timesPaintings: probe != nil) {
            outcome = $0.outcome
            if let probe, let rendering, let telemetry = $0.telemetry {
                measurement = (
                    telemetry.timings.totalNs,
                    telemetry.windowWork(
                        from: before, to: core.compilation, probe: probe,
                        rendering: rendering,
                        reported: FrameTarget.nanoseconds(CACurrentMediaTime()))
                )
            }
        }
        if let probe, let id = observedSubmission {
            if let cpuStart, cpuStart > 0 {
                let cpuEnd = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                if cpuEnd >= cpuStart { measurement?.work.renderThreadNs = cpuEnd - cpuStart }
            }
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
            output.gate.observe?(.checked(revision))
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

    /// A replacement attachment refuses work recorded for its predecessor.
    /// Sizes within one AppKit transition share the attachment.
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
                AppleTickGate.Stage.retirement(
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
        #if os(macOS)
        let check = launchCheck
        launchCheck = nil
        let observePresentation = observation != nil || check != nil
        #else
        let observePresentation = observation != nil
        #endif
        if observePresentation {
            drawable.addPresentedHandler {
                [
                    output = attachment.output, generation = attachment.generation,
                    geometry = attachment.geometry
                ] drawable in
                if let (probe, id) = observation {
                    probe.observe(
                        id,
                        Self.feedback(
                            drawable.presentedTime, display: geometry.displayID,
                            refresh: geometry.refresh))
                }
                #if os(macOS)
                guard let check, output.gate.accepts(generation) else { return }
                if drawable.presentedTime > 0 {
                    check.resolve()
                } else if serial < 8 {
                    output.retryLaunch(generation)
                } else {
                    check.resolve("Metal gave no time for the launch drawables.")
                }
                #endif
            }
        }
        #if os(macOS)
        // The window presents a moving frame itself, in the transaction that
        // moves it.
        return (drawable, !attachment.transitioning, completed)
        #else
        return (drawable, true, completed)
        #endif
    }

    /// A layer that has rested for about a quarter of a second reports zero
    /// for its next drawables, though the display scans them out. The layer
    /// keeps the last one either way, so nothing is drawn again for it.
    static func feedback(
        _ seconds: Double, display: UInt64?, refresh: WindowFrameProbe.Refresh
    ) -> WindowFrameProbe.Event {
        guard seconds.isFinite, seconds > 0 else { return .untimed }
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
