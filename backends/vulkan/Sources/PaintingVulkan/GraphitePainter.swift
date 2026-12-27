#if os(Linux) || os(Android)
package import CompositionVulkan
package import FrameExecution
package import FramePlanning
package import NucleusGraphics
package import RenderModel
package import Renderer
import RendererVulkan
import SkiaGraphiteBridge
package import Vulkan
import VulkanC

/// Draws paintings and shadows with Graphite into the composer's own images,
/// and leaves each as the composer samples it.
///
/// Graphite keeps the text, path and blur machinery, and its atlases. What it
/// draws for a frame is one recording, which the queue takes right before the
/// frame.
@safe package final class GraphitePainter: FramePainter {
    /// What paintings draw besides their commands, of the frame to be drawn.
    package var sources = PaintSources()

    /// What Graphite draws into one image through, and samples it as.
    @safe private final class Canvas {
        let surface: nucleus.skia.Surface
        init(_ surface: nucleus.skia.Surface) { unsafe self.surface = surface }
    }

    private let device: VulkanDeviceLifetime
    private let context: nucleus.skia.GraphiteContext
    private let recorder: nucleus.skia.Recorder

    /// The images the recording being made draws into, and those it reads.
    private var drawn: [CompositionImage] = []
    private var read: [CompositionImage] = []
    /// The images each submission uses, oldest first. Nothing else is drawn
    /// into them until Graphite learns that the submission completed.
    private var kept: [(serial: UInt64, images: [CompositionImage])] = []
    /// The last submission it made.
    package private(set) var submitted: UInt64 = 0

    /// `context` draws on the graphics queue of `device`. Whoever else submits
    /// to it counts on from the same serials.
    package init(
        _ context: nucleus.skia.GraphiteContext, on device: VulkanDeviceLifetime
    ) throws(CompositionError) {
        self.device = device
        unsafe self.context = context
        unsafe recorder = context.makeRecorder()
        guard unsafe recorder.isValid() else { throw .painterFailed }
    }

    // MARK: - What a painting shows

    package func dependencies(
        on pictures: [UInt64], headroom: Float
    ) -> PaintImageDependencies { sources.dependencies(on: pictures, headroom: headroom) }

    package func range(of content: PaintContentStore.Content) -> ContentRange {
        sources.range(content)
    }

    // MARK: - Drawing

    package func draw(
        _ production: PaintProduction, as drawing: PaintedImages<CompositionImage>.Drawing,
        into image: CompositionImage
    ) throws(CompositionError) {
        let canvas = try canvas(of: image)
        var previous: (image: SampledImage, damage: PlanRect)?
        if let older = drawing.previous {
            let source = try self.canvas(of: older.image)
            previous = unsafe (SampledImage(source.surface.imageView()), older.damage)
            read.append(older.image)
        }
        unsafe PaintProducer.draw(
            production, as: drawing.key, over: previous, from: sources,
            on: canvas.surface.getCanvas())
        drawn.append(image)
    }

    package func draw(
        _ shadow: ShadowKey, into image: CompositionImage
    ) throws(CompositionError) {
        unsafe PaintProducer.draw(shadow, on: try canvas(of: image).surface.getCanvas())
        drawn.append(image)
    }

    /// Graphite follows the image's layout from here on. The composer only
    /// ever samples it, as Graphite left it. The device's image lives until no
    /// command buffer has it, even one that Graphite never submits.
    private func canvas(of image: CompositionImage) throws(CompositionError) -> Canvas {
        if let known = image.canvas as? Canvas { return known }
        let surface = unsafe ScanoutSurface.wrap(
            recorder: recorder,
            params: ScanoutImageParams(
                image: image.image.handle.raw, memory: nil, allocSize: 0, width: image.width,
                height: image.height, format: image.format, tiling: VK_IMAGE_TILING_OPTIMAL,
                initialLayout: image.use.layout, usageFlags: CompositionImage.paintedUsage,
                queueFamilyIndex: device.graphicsQueueFamily, hasAlpha: true),
            owner: image.owner)
        guard unsafe surface.isValid() else { throw .painterFailed }
        let canvas = unsafe Canvas(surface)
        image.canvas = canvas
        return canvas
    }

    // MARK: - Submitting

    package func submit(as serial: UInt64) throws(CompositionError) {
        precondition(serial > submitted, "submissions follow their serials")
        let recording = unsafe recorder.snapRecording()
        // Graphite makes buffers here, and says no more than that it could not.
        guard unsafe recording.isValid() else { throw .outOfMemory }
        for image in drawn {
            guard unsafe recording.leaveSampled(try canvas(of: image).surface)
            else { throw .painterFailed }
        }
        let result = unsafe context.submitAsync(recording, serial)
        submitted = serial
        // The device can have some of a submission that failed.
        kept.append((serial, drawn + read))
        drawn.removeAll(keepingCapacity: true)
        read.removeAll(keepingCapacity: true)
        guard !result.isOk() else { return }
        if result.status == .deviceLost {
            device.markLost()
            throw .deviceLost
        }
        throw result.contextUsable ? .outOfMemory : .painterFailed
    }

    package func discard() {
        _ = unsafe recorder.snapRecording()
        drawn.removeAll(keepingCapacity: true)
        read.removeAll(keepingCapacity: true)
    }

    package func retire() {
        guard !kept.isEmpty else { return }
        let completed = unsafe context.pollCompletedSubmissionSerial()
        kept.removeAll { $0.serial <= completed }
    }

    package func relieveMemory() {
        unsafe recorder.freeUnusedResources()
        unsafe context.freeUnusedResources()
    }
}
#endif
