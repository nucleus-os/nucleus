#if os(Linux) || os(Android) || os(Windows)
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

/// Draws paintings with Graphite into the composer's own images.
///
/// Graphite keeps the text, path and blur machinery, and its atlases. What it
/// draws for a frame is one recording, which the queue takes right before the
/// frame. The recorder is the driver's, whose pictures the paintings draw: what
/// uploads a picture and what draws it are then in order.
///
/// Graphite and the composer each follow the layouts of the images they share.
/// A submission of either is told to the other once the queue has it, and not
/// before.
@safe package final class GraphitePainter: FramePainter {
    /// What paintings draw besides their commands, of the frame to be drawn.
    package var sources = PaintSources()
    /// Finds the decoded pictures that `sources` lacks.
    package var findPicture: (UInt64) -> SampledImage? = { _ in nil }

    /// What Graphite knows an image as that it filled.
    @safe private final class Known {
        let view: nucleus.skia.Image
        private let state: nucleus.skia.VulkanImageLayout
        /// Pages stay writable across recordings. A canvas retains its
        /// surface, which wraps the allocation, never the CompositionImage.
        var canvas: nucleus.skia.Canvas?
        var recording: UInt64 = 0

        /// Nil when Graphite cannot sample what it drew.
        init?(_ surface: nucleus.skia.Surface) {
            unsafe view = unsafe surface.imageView()
            unsafe state = unsafe surface.vulkanLayout()
            guard unsafe view.isValid(), unsafe state.isValid() else { return nil }
        }

        /// The layout that the last submission left the image in.
        var layout: VkImageLayout {
            get { VkImageLayout(rawValue: .init(unsafe state.current())) }
            set { unsafe state.set(.init(newValue.rawValue)) }
        }
    }

    private let device: VulkanDeviceLifetime
    private let driver: FrameDriver
    /// A page needs one handoff however many labels a recording changes.
    private var recording: UInt64 = 1

    private struct Untaken {
        weak var image: CompositionImage?
    }

    /// The images the recording being made draws into, and those it reads.
    private var recorded: [CompositionImage] = []
    /// Those of earlier ones, since a frame last took them over. No frame can
    /// sample one that is gone by then, so this keeps none of them.
    private var untaken: [Untaken] = []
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

    package func glyphs(of production: PaintProduction) -> (any AtlasRun)? {
        PaintProducer.glyphs(of: production)
    }

    var paintingNs: UInt64 = 0

    package func draw(
        _ production: PaintProduction, as drawing: PaintedImages<CompositionImage>.Drawing,
        into image: CompositionImage
    ) throws(CompositionError) {
        let start = driver.timesPaintings ? ContinuousClock.now : nil
        defer {
            if let start { paintingNs &+= UInt64(start.duration(to: .now) / .nanoseconds(1)) }
        }
        if let place = drawing.place {
            let canvas = try unsafe page(image, isNew: place.page == nil)
            if let glyph = drawing.glyph {
                guard
                    unsafe PaintProducer.drawGlyph(
                        glyph, at: place.area, on: canvas)
                else { throw .painterFailed }
                return
            }
            unsafe PaintProducer.draw(
                production, as: drawing.key, at: place.area, isClear: place.isClear,
                from: sources, on: canvas)
            return
        }
        var previous: (image: SampledImage, damage: PlanRect)?
        if let older = drawing.previous {
            guard let known = older.image.painterRecord as? Known else { throw .painterFailed }
            previous = unsafe (SampledImage(known.view), older.damage)
            recorded.append(older.image)
        }
        try unsafe fill(image) { surface throws(CompositionError) in
            unsafe PaintProducer.draw(
                production, as: drawing.key, over: previous, from: sources,
                on: surface.getCanvas())
        }
    }

    /// Record what fills `image` with `raster`, which has its size and no gain
    /// map. Returns what paintings and frames draw of it.
    package func upload(
        _ raster: nucleus.skia.RasterImage, into image: CompositionImage
    ) throws(CompositionError) -> SampledImage {
        let known = try unsafe fill(image) { surface throws(CompositionError) in
            // Graphite copies the pixels into memory of its own here, and says
            // no more than that it could not.
            guard unsafe surface.write(raster) else { throw .outOfMemory }
        }
        return unsafe SampledImage(known.view, native: image)
    }

    /// Have `draw` cover `image`. Graphite looks through every surface that is
    /// open whenever it makes a recording, so this one closes as soon as it is
    /// drawn.
    @discardableResult
    private func fill(
        _ image: CompositionImage,
        _ draw: (nucleus.skia.Surface) throws(CompositionError) -> Void
    ) throws(CompositionError) -> Known {
        let surface = try unsafe open(image)
        try unsafe draw(surface)
        return try unsafe willFill(image, surface)
    }

    /// Snapping the recorder flushes its open surfaces. Reuse the page's
    /// canvas with the layout the last submission left for it. Graphite
    /// orders the next write after the composer's reads.
    private func page(
        _ image: CompositionImage, isNew: Bool
    ) throws(CompositionError) -> nucleus.skia.Canvas {
        if let known = image.painterRecord as? Known, let canvas = unsafe known.canvas {
            if known.recording != recording {
                known.recording = recording
                recorded.append(image)
                driver.didFillImage()
            }
            return unsafe canvas
        }
        let surface = try unsafe open(image)
        let canvas = unsafe surface.getCanvas()
        if isNew {
            unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
        }
        let known = try unsafe willFill(image, surface)
        unsafe known.canvas = canvas
        known.recording = recording
        return unsafe canvas
    }

    /// The recording being made fills `image` through `surface`.
    @discardableResult
    private func willFill(
        _ image: CompositionImage, _ surface: nucleus.skia.Surface
    ) throws(CompositionError) -> Known {
        guard let known = unsafe Known(surface) else { throw .painterFailed }
        image.painterRecord = known
        recorded.append(image)
        driver.didFillImage()
        return known
    }

    /// The device's image lives until no command buffer has it, even one that
    /// Graphite never submits.
    private func open(
        _ image: CompositionImage
    ) throws(CompositionError) -> nucleus.skia.Surface {
        let surface = unsafe ScanoutSurface.wrap(
            recorder: driver.recorder,
            params: ScanoutImageParams(
                image: image.image.handle.raw, memory: nil, allocSize: 0, width: image.width,
                height: image.height, format: image.format, tiling: VK_IMAGE_TILING_OPTIMAL,
                initialLayout: image.use.layout, usageFlags: CompositionImage.paintedUsage,
                queueFamilyIndex: device.graphicsQueueFamily),
            owner: image.owner)
        guard unsafe surface.isValid() else { throw .painterFailed }
        return unsafe surface
    }

    // MARK: - Submitting

    package var hasRecorded: Bool { driver.fillsImages }

    package func filled() -> [CompositionImage] {
        // Another recording of the driver's took the pictures along.
        if !driver.fillsImages {
            leave(recorded)
            endRecording()
        }
        return untaken.compactMap(\.image)
    }

    /// The queue has work that used `images`, which stay as that leaves them
    /// until a frame takes them over, or they are drawn into again.
    private func leave(_ images: [CompositionImage]) {
        untaken.removeAll { $0.image == nil }
        for image in images {
            guard let known = image.painterRecord as? Known else { continue }
            image.wasPainted(leaving: known.layout)
            untaken.append(Untaken(image: image))
        }
    }

    package func wereTakenOver() {
        for case let image? in untaken.map(\.image) {
            (image.painterRecord as? Known)?.layout = image.use.layout
        }
        untaken.removeAll(keepingCapacity: true)
    }

    package func submit(
        as serial: UInt64, isTimed: Bool = false
    ) throws(CompositionError) {
        precondition(serial > submitted, "submissions follow their serials")
        defer { endRecording() }
        // Graphite makes buffers here, and says no more than that it could not.
        guard
            let result = unsafe driver.submitContent({
                unsafe $0.submitAsync($1, serial, isTimed)
            })
        else { throw .outOfMemory }
        // A context that can go on refused all of it: the queue has nothing, and
        // no completion will ever say otherwise. After any other failure the
        // device can have some of it.
        if !result.isOk(), result.contextUsable { throw .outOfMemory }
        submitted = serial
        kept.append((serial, recorded))
        guard !result.isOk() else { return leave(recorded) }
        guard result.status == .deviceLost else { throw .painterFailed }
        device.markLost()
        throw .deviceLost
    }

    package func discard() {
        driver.discardContent()
        endRecording()
    }

    private func endRecording() {
        guard !recorded.isEmpty else { return }
        recording += 1
        recorded.removeAll(keepingCapacity: true)
    }

    package func retire() {
        guard !kept.isEmpty else { return }
        let completed = driver.pollCompletedSubmissionSerial()
        kept.removeAll { $0.serial <= completed }
    }

    package func relieveMemory() { driver.freeUnusedResources() }
}
#endif
