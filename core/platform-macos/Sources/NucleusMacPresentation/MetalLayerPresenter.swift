import NucleusGraphics
internal import NucleusTime
// The presentation backend for one window: a `CAMetalLayer` whose drawables the
// render core records into. Each frame acquires the layer's next drawable;
// the presenter displays it through a command buffer committed after the
// frame's Graphite work, or, while the window is live-resizing, inside the Core
// Animation transaction that carries the new window size. A completion marker
// committed behind each frame bounds the frames in flight, so acquiring a
// drawable never stalls the main thread on a saturated layer.

#if os(macOS)
import CoreGraphics
import Metal
import NucleusPresentation
import NucleusRenderModel
import NucleusRenderer
import NucleusRendererMetal
import QuartzCore

@MainActor
final class MetalLayerPresenter: PresentationBackend, MacWindowOutput {

    /// One frame records while the previous one may still execute.
    private static let maximumFramesInFlight = 2

    let outputID: UInt64
    let layer: CAMetalLayer
    private let core: RenderCore<MetalRenderGPU>
    private let store: RetainedTreeStore
    private var gpu: MetalRenderGPU { core.gpu }
    private var acquired: (any CAMetalDrawable)?
    private var inFlight: [any MTLCommandBuffer] = []
    private(set) var isVisible = true
    /// Set when the layer could not supply a drawable, so the frame must be
    /// retried rather than treated as presented.
    private(set) var acquisitionFailed = false
    /// The colors the layer's drawables hold, chosen from the content.
    private(set) var contentRange: ContentRange = .standard
    /// Latency from input to the presentation that showed it.
    private(set) var inputLatency = InputLatencyLog()
    /// When the input the next drawable shows occurred.
    private var pendingInput: [UInt64] = []

    init(
        core: RenderCore<MetalRenderGPU>, store: RetainedTreeStore, outputID: UInt64,
        layer: CAMetalLayer
    ) {
        self.core = core
        self.store = store
        self.outputID = outputID
        self.layer = layer
        layer.device = gpu.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // Graphite reads its own target back for snapshots and captures.
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
    }

    /// Resize the drawables. The layer keeps presenting its last drawable,
    /// scaled, until a frame at the new size presents.
    func resize(width: Double, height: Double, scale: Double) {
        let pixelWidth = Int((width * scale).rounded())
        let pixelHeight = Int((height * scale).rounded())
        layer.contentsScale = scale
        let size = CGSize(width: max(1, pixelWidth), height: max(1, pixelHeight))
        if layer.drawableSize != size {
            layer.drawableSize = size
        }
        core.attachOutputGeometry(
            outputID: outputID, logicalX: 0, logicalY: 0,
            logicalWidth: width, logicalHeight: height,
            pixelWidth: UInt32(pixelWidth), pixelHeight: UInt32(pixelHeight),
            fractionalScale: scale)
    }

    func setHeadroom(_ headroom: Float) {
        core.setOutputHeadroom(outputID: outputID, headroom: headroom)
    }

    func publish(contextID: UInt32, root: UInt64?, input: [UInt64]) {
        noteFrameInput(input)
        core.setOutputRoots(
            outputID: outputID, contextID: contextID, rootLayerIDs: root.map { [$0] } ?? [])
    }

    func render(at target: FrameTarget) -> (consumed: Bool, needsFrame: Bool) {
        let animating = store.evaluateAnimations(atPresentationNs: target.presentationNanoseconds)
        let ready = isReadyToPresent(outputID)
        if ready {
            _ = core.renderReady(backend: self)
        }
        // Even a frame with no new drawable can retire the last use of a client image.
        if gpu.hasRetiredClientImages { core.releaseRetiredGpuResources() }
        return (
            ready && !acquisitionFailed,
            animating || acquisitionFailed || gpu.hasRetiredClientImages
        )
    }

    func detach() {
        core.detachOutputGeometry(outputID: outputID)
    }

    /// During live resize every frame presents with the window's transaction.
    var presentsWithTransaction: Bool {
        get { layer.presentsWithTransaction }
        set { layer.presentsWithTransaction = newValue }
    }

    var hasFrameSlot: Bool {
        retireCompletedFrames()
        return inFlight.count < Self.maximumFramesInFlight
    }

    /// Block until a frame slot is free. Live resize renders synchronously with
    /// the window change, so it waits here rather than skip the size.
    func waitForFrameSlot() {
        while !hasFrameSlot, let oldest = inFlight.first {
            oldest.waitUntilCompleted()
        }
    }

    /// Block until every submitted frame has completed.
    func waitForIdle() {
        for frame in inFlight { frame.waitUntilCompleted() }
        inFlight.removeAll()
    }

    private func retireCompletedFrames() {
        inFlight.removeAll {
            $0.status == .completed || $0.status == .error
        }
    }

    // MARK: PresentationBackend

    func presentableOutputIDs() -> [UInt64] {
        isVisible && layer.drawableSize.width > 0 && layer.drawableSize.height > 0
            ? [outputID] : []
    }

    func isReadyToPresent(_ outputID: UInt64) -> Bool {
        outputID == self.outputID && isVisible && acquired == nil && hasFrameSlot
    }

    /// Standard content presents as 8-bit sRGB. Extended content presents as
    /// half-float extended sRGB with extended dynamic range, so Core Animation
    /// shows wide-gamut colors on a wide-gamut display and values above one
    /// as EDR. The next drawable takes the new format.
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {
        guard outputID == self.outputID, contentRange != self.contentRange else { return }
        self.contentRange = contentRange
        switch contentRange {
        case .standard:
            layer.pixelFormat = .bgra8Unorm
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.wantsExtendedDynamicRangeContent = false
        case .extended:
            layer.pixelFormat = .rgba16Float
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedSRGB)
            layer.wantsExtendedDynamicRangeContent = true
        }
    }

    func acquireTarget(_ outputID: UInt64) -> MetalFrameTarget? {
        guard isReadyToPresent(outputID) else { return nil }
        guard let drawable = layer.nextDrawable() else {
            acquisitionFailed = true
            return nil
        }
        acquisitionFailed = false
        acquired = drawable
        let input = pendingInput
        pendingInput.removeAll()
        if !input.isEmpty {
            // The drawable reports when it reached the display, on the Core
            // Animation clock the frame's target and input timestamps use.
            drawable.addPresentedHandler { [weak self] drawable in
                let presented = drawable.presentedTime
                guard presented > 0 else { return }
                Task { @MainActor in
                    self?.inputLatency.presented(
                        input,
                        atNanoseconds: saturatingNanoseconds(
                            seconds: presented, roundToNearest: true))
                }
            }
        }
        return MetalFrameTarget(texture: drawable.texture)
    }

    func didSubmitTarget(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, let drawable = acquired,
            let marker = gpu.queue.makeCommandBuffer()
        else { return false }
        // Graphite already committed this frame on the same queue.
        if layer.presentsWithTransaction {
            marker.commit()
            marker.waitUntilScheduled()
            drawable.present()
        } else {
            marker.present(drawable)
            marker.commit()
        }
        inFlight.append(marker)
        return true
    }

    /// The submission marker schedules display. Close the frame here.
    func present(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, acquired != nil else { return false }
        acquired = nil
        return true
    }

    /// An unsubmitted drawable returns to the layer's pool when released.
    func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID else { return }
        acquired = nil
    }

    func didPresentFrame() {}

    /// The frame about to render shows input that occurred at `timestamps`;
    /// its drawable's presentation closes their latency.
    func noteFrameInput(_ timestamps: [UInt64]) {
        pendingInput.append(contentsOf: timestamps)
    }

    /// The window left the screen (occluded or minimized).
    func pauseSession() { isVisible = false }

    func resumeSession() { isVisible = true }
}
#endif
