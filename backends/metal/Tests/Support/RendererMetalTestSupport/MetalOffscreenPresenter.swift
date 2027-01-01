import BitmeadowGraphics
// A Metal presentation backend over offscreen textures: one output backed by a
// small ring of shared-storage render targets. It follows the same
// acquire → submit → complete lifecycle as the swapchain and DRM backends. One
// frame is in flight at a time, so it is complete once the composer's queue
// idles.

#if canImport(Metal)
import FrameExecution
import IOSurface
import Metal
import RendererMetal

package final class MetalOffscreenPresenter: PresentationBackend {

    private final class Slot {
        let texture: any MTLTexture
        private let gpu: MetalRenderGPU
        /// Whether the last frame drawn into it is not known to have completed.
        var isInFlight = false

        init(texture: any MTLTexture, gpu: MetalRenderGPU) {
            self.texture = texture
            self.gpu = gpu
        }

        var isComplete: Bool {
            if isInFlight { isInFlight = !(gpu.isCompositionIdle?(0) ?? true) }
            return !isInFlight
        }

        func wait() {
            guard isInFlight else { return }
            gpu.waitForIdle()
            isInFlight = false
        }
    }

    package let outputID: UInt64
    private let gpu: MetalRenderGPU
    private let width: Int
    private let height: Int
    private var slots: [Slot]
    /// The colors the targets hold, chosen from the content: 8-bit BGRA for
    /// standard content and half-float RGBA for extended content.
    package private(set) var contentRange: ContentRange = .standard
    private var acquiredSlot: Int?
    /// The slot holding the most recently presented frame.
    private var frontSlot: Int?
    /// The slot that was front before the latest present; it stays in use until
    /// the new front frame completes.
    private var replacedSlot: Int?
    private var paused = false
    private var removed = false
    private let history: FinalPassHistory?
    private var next = 0
    package private(set) var repairedSlots = Set<Int>()

    /// `slotCount` offscreen `width`×`height` targets.
    /// With rotating surfaces each SDR target keeps its own pixels while
    /// the other slots take turns receiving newer frames.
    package init?(
        gpu: MetalRenderGPU,
        outputID: UInt64 = 1,
        width: Int,
        height: Int,
        slotCount: Int = 3, rotatingSurfaces: Bool = false
    ) {
        guard width > 0, height > 0, slotCount >= 2,
            let slots = Self.makeSlots(
                gpu: gpu, count: slotCount, width: width, height: height, range: .standard,
                surfaces: rotatingSurfaces)
        else { return nil }
        history = rotatingSurfaces ? FinalPassHistory() : nil
        self.gpu = gpu
        self.outputID = outputID
        self.width = width
        self.height = height
        self.slots = slots
    }

    private static func makeSlots(
        gpu: MetalRenderGPU, count: Int, width: Int, height: Int, range: ContentRange,
        surfaces: Bool
    ) -> [Slot]? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: range == .extended ? .rgba16Float : .bgra8Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        var slots: [Slot] = []
        for _ in 0..<count {
            let texture: any MTLTexture
            if surfaces && range == .standard {
                guard
                    let surface = IOSurface(properties: [
                        .width: width, .height: height, .bytesPerElement: 4,
                        .pixelFormat: UInt32(0x42475241),  // BGRA
                    ]),
                    let made = gpu.device.makeTexture(
                        descriptor: descriptor, iosurface: surface, plane: 0)
                else { return nil }
                texture = made
            } else {
                guard let made = gpu.device.makeTexture(descriptor: descriptor) else { return nil }
                texture = made
            }
            slots.append(Slot(texture: texture, gpu: gpu))
        }
        return slots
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
        slots[frontSlot].wait()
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

    /// Reallocate the targets in the format that holds `contentRange` once the
    /// frames using the old ones complete. The ring starts over: nothing is
    /// presented until the next frame.
    package func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {
        guard outputID == self.outputID, contentRange != self.contentRange, acquiredSlot == nil,
            let replacement = Self.makeSlots(
                gpu: gpu, count: slots.count, width: width, height: height, range: contentRange,
                surfaces: history != nil)
        else { return }
        history?.invalidate()
        repairedSlots.removeAll()
        next = 0
        for slot in slots { slot.wait() }
        self.contentRange = contentRange
        slots = replacement
        frontSlot = nil
        replacedSlot = nil
    }

    package func holdsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
        outputID == self.outputID && history != nil && contentRange == .standard
    }

    package func finalPassTarget(_ outputID: UInt64) -> FinalPassHistory.Target? {
        guard outputID == self.outputID, contentRange == .standard, let acquiredSlot else {
            return nil
        }
        return history?.target(for: slots[acquiredSlot])
    }

    package func acquireTarget(_ outputID: UInt64) -> MetalFrameTarget? {
        guard isReadyToPresent(outputID),
            let index = slots.indices.lazy.map({ (self.next + $0) % self.slots.count })
                .first(where: { isFree($0) })
        else { return nil }
        if history != nil { next = (index + 1) % slots.count }
        acquiredSlot = index
        return MetalFrameTarget(texture: slots[index].texture)
    }

    package func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
        guard frame.outputID == outputID, let acquiredSlot else { return false }
        slots[acquiredSlot].isInFlight = true
        return true
    }

    package func present(_ frame: RecordedFrame) -> PresentationAnswer {
        guard frame.outputID == outputID, let acquiredSlot else { return .refused }
        if history != nil && frame.written != nil { repairedSlots.insert(acquiredSlot) }
        replacedSlot = frontSlot
        frontSlot = acquiredSlot
        self.acquiredSlot = nil
        return .accepted
    }

    package func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID else { return }
        acquiredSlot = nil
    }

    package func didPresentFrame() { collectReplacedSlot() }

    package func pauseSession() { paused = true }

    package func resumeSession() { paused = false }
}

/// The red, green, blue and alpha of every pixel of `texture`, which an output
/// showed. White is one.
package func channels(of texture: any MTLTexture) -> [Float] {
    func read<Channel: BitwiseCopyable>(_ zero: Channel) -> [Channel] {
        var channels = [Channel](repeating: zero, count: 4 * texture.width * texture.height)
        channels.withUnsafeMutableBytes {
            unsafe texture.getBytes(
                $0.baseAddress!, bytesPerRow: $0.count / texture.height,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return channels
    }
    if texture.pixelFormat == .rgba16Float { return read(Float16(0)).map(Float.init) }
    var channels = read(UInt8(0)).map { Float($0) / 255 }
    for pixel in stride(from: 0, to: channels.count, by: 4) { channels.swapAt(pixel, pixel + 2) }
    return channels
}
#endif
