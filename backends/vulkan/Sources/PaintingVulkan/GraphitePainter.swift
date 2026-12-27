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
/// frame. The recorder is the driver's, whose pictures the paintings draw: what
/// uploads a picture and what draws it are then in order.
@safe package final class GraphitePainter: FramePainter {
    /// What paintings draw besides their commands, of the frame to be drawn.
    package var sources = PaintSources()
    /// Finds the decoded pictures that `sources` lacks.
    package var findPicture: (UInt64) -> SampledImage? = { _ in nil }

    /// What Graphite draws into one image through, and samples it as.
    @safe private final class Canvas {
        let surface: nucleus.skia.Surface
        init(_ surface: nucleus.skia.Surface) { unsafe self.surface = surface }
    }

    private let device: VulkanDeviceLifetime
    private let driver: FrameDriver

    /// The images the recording being made draws into, and those it reads.
    private var drawn: [CompositionImage] = []
    private var read: [CompositionImage] = []
    /// The images each submission uses, oldest first. Nothing else is drawn
    /// into them until Graphite learns that the submission completed.
    private var kept: [(serial: UInt64, images: [CompositionImage])] = []
    /// The last submission that the queue took, or may have taken some of.
    package private(set) var submitted: UInt64 = 0

    /// `driver`'s context draws on the graphics queue of `device`. Whoever else
    /// submits to it counts on from the same serials.
    package init(_ driver: FrameDriver, on device: VulkanDeviceLifetime) {
        self.device = device
        self.driver = driver
    }

    // MARK: - What a painting shows

    package func gather(_ pictures: [UInt64]) {
        for handle in pictures {
            if let picture = findPicture(handle) { sources.show(picture, for: handle) }
        }
    }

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
        didFill(image, canvas)
    }

    package func draw(
        _ shadow: ShadowKey, into image: CompositionImage
    ) throws(CompositionError) {
        let canvas = try canvas(of: image)
        unsafe PaintProducer.draw(shadow, on: canvas.surface.getCanvas())
        didFill(image, canvas)
    }

    /// Record what fills `image` with `raster`, which has its size and no gain
    /// map. Returns what paintings and frames draw of it.
    package func upload(
        _ raster: nucleus.skia.RasterImage, into image: CompositionImage
    ) throws(CompositionError) -> SampledImage {
        let canvas = try canvas(of: image)
        // Graphite copies the pixels into memory of its own here, and says no
        // more than that it could not.
        guard unsafe canvas.surface.write(raster) else { throw .outOfMemory }
        didFill(image, canvas)
        return unsafe SampledImage(canvas.surface.imageView(), native: image)
    }

    private func didFill(_ image: CompositionImage, _ canvas: Canvas) {
        unsafe driver.leaveSampled(canvas.surface)
        drawn.append(image)
    }

    /// Graphite follows the image's layout from here on. The composer only
    /// ever samples it, as Graphite left it. The device's image lives until no
    /// command buffer has it, even one that Graphite never submits.
    private func canvas(of image: CompositionImage) throws(CompositionError) -> Canvas {
        if let known = image.canvas as? Canvas { return known }
        let surface = unsafe ScanoutSurface.wrap(
            recorder: driver.recorder,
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

    package var hasRecorded: Bool { driver.fillsSampledImages }

    package func submit(
        as serial: UInt64, isTimed: Bool = false
    ) throws(CompositionError) {
        precondition(serial > submitted, "submissions follow their serials")
        defer { forget() }
        // Graphite makes buffers here, and says no more than that it could not.
        guard let result = driver.submitContent(as: serial, isTimed: isTimed)
        else { throw .outOfMemory }
        // A context that can go on refused all of it: the queue has nothing, and
        // no completion will ever say otherwise. After any other failure the
        // device can have some of it.
        if !result.isOk(), result.contextUsable { throw .outOfMemory }
        submitted = serial
        kept.append((serial, drawn + read))
        guard !result.isOk() else { return }
        guard result.status == .deviceLost else { throw .painterFailed }
        device.markLost()
        throw .deviceLost
    }

    package func discard() {
        driver.discardContent()
        forget()
    }

    private func forget() {
        drawn.removeAll(keepingCapacity: true)
        read.removeAll(keepingCapacity: true)
    }

    package func retire() {
        guard !kept.isEmpty else { return }
        let completed = driver.pollCompletedSubmissionSerial()
        kept.removeAll { $0.serial <= completed }
    }

    package func relieveMemory() { driver.freeUnusedResources() }
}
#endif
