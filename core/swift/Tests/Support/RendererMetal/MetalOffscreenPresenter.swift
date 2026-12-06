// A Metal presentation backend over offscreen textures: one output backed by a
// small ring of shared-storage render targets. It follows the same
// acquire → submit → complete lifecycle as the swapchain and DRM backends.
// Completion is a marker command buffer committed on the GPU's queue after the
// frame's submission; the queue executes in order, so the marker completing
// means the frame completed.

#if canImport(Metal)
import Metal
import NucleusRenderer
import NucleusRendererMetal

@MainActor
package final class MetalOffscreenPresenter: PresentationBackend {
    package typealias GPU = MetalRenderGPU

    private final class Slot {
        let texture: any MTLTexture
        /// The completion marker of the last frame recorded into this slot.
        var completion: (any MTLCommandBuffer)?

        init(texture: any MTLTexture) {
            self.texture = texture
        }

        var isComplete: Bool {
            guard let completion else { return true }
            return completion.status == .completed || completion.status == .error
        }
    }

    package let outputID: UInt64
    private let gpu: MetalRenderGPU
    private let slots: [Slot]
    private var acquiredSlot: Int?
    /// The slot holding the most recently presented frame.
    private var frontSlot: Int?
    /// The slot that was front before the latest present; it stays in use until
    /// the new front frame completes.
    private var replacedSlot: Int?
    private var paused = false
    private var removed = false

    /// `slotCount` offscreen `width`×`height` targets of `pixelFormat`.
    package init?(
        gpu: MetalRenderGPU,
        outputID: UInt64 = 1,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        slotCount: Int = 3
    ) {
        guard width > 0, height > 0, slotCount >= 2 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        var slots: [Slot] = []
        for _ in 0..<slotCount {
            guard let texture = gpu.device.makeTexture(descriptor: descriptor) else {
                return nil
            }
            slots.append(Slot(texture: texture))
        }
        self.gpu = gpu
        self.outputID = outputID
        self.slots = slots
    }

    /// The texture holding the most recently presented frame.
    package var presentedTexture: (any MTLTexture)? {
        frontSlot.map { slots[$0].texture }
    }

    /// Whether `texture` is free for a new frame: not acquired, not the
    /// presented frame, and not still referenced by in-flight work.
    package func isReusable(_ texture: any MTLTexture) -> Bool {
        guard let index = slots.firstIndex(where: { $0.texture === texture }) else {
            return false
        }
        return isFree(index)
    }

    /// Block until the most recently presented frame has completed on the GPU.
    package func waitForPresentation() {
        guard let frontSlot else { return }
        slots[frontSlot].completion?.waitUntilCompleted()
        collectReplacedSlot()
    }

    /// Detach the output for good. A later `resumeSession` does not restore it.
    package func removeOutput() {
        if acquiredSlot != nil { discardAcquiredTarget(outputID) }
        removed = true
    }

    private func isFree(_ index: Int) -> Bool {
        index != acquiredSlot && index != frontSlot && index != replacedSlot
            && slots[index].isComplete
    }

    private func collectReplacedSlot() {
        guard let frontSlot, slots[frontSlot].isComplete else { return }
        replacedSlot = nil
    }

    // MARK: PresentationBackend

    package func presentableOutputIDs() -> [UInt64] {
        paused || removed ? [] : [outputID]
    }

    /// One frame is in flight at a time: the output accepts a new frame once
    /// nothing is acquired and the presented frame has completed.
    package func isReadyToPresent(_ outputID: UInt64) -> Bool {
        collectReplacedSlot()
        guard outputID == self.outputID, !paused, !removed, acquiredSlot == nil else {
            return false
        }
        if let frontSlot, !slots[frontSlot].isComplete { return false }
        return slots.indices.contains { isFree($0) }
    }

    package func acquireTarget(_ outputID: UInt64) -> MetalFrameTarget? {
        guard isReadyToPresent(outputID),
            let index = slots.indices.first(where: { isFree($0) })
        else { return nil }
        acquiredSlot = index
        return MetalFrameTarget(texture: slots[index].texture)
    }

    package func didSubmitTarget(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, let acquiredSlot,
            let marker = gpu.queue.makeCommandBuffer()
        else { return false }
        marker.commit()
        slots[acquiredSlot].completion = marker
        return true
    }

    package func present(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, let acquiredSlot else { return false }
        replacedSlot = frontSlot
        frontSlot = acquiredSlot
        self.acquiredSlot = nil
        return true
    }

    package func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID else { return }
        acquiredSlot = nil
    }

    package func didPresentFrame() { collectReplacedSlot() }

    package func pauseSession() { paused = true }

    package func resumeSession() { paused = false }
}
#endif
