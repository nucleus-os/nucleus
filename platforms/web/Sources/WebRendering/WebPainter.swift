import CompositionWebGPU
internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge

/// An image the composer reads, with what painting needs of it. An individual
/// painting can supply the undamaged part of a later one. A page stays open for
/// further edits.
final class PaintImage {
    let image: WebGPUImage
    fileprivate var previous: SampledImage?
    fileprivate var canvas: nucleus.skia.Canvas?
    fileprivate var recording: UInt64 = 0

    init(_ image: WebGPUImage) { self.image = image }
}

/// Has Graphite draw paintings and pictures into images of the composer's. The
/// page's queue takes a recording before the frame that shows it, which is all
/// the order they need.
final class WebPainter: ContentPainter {
    var sources = PaintSources()
    private let device: OpaquePointer
    private var recording: UInt64 = 1
    /// What the recording draws into or reads. The browser takes no commands
    /// for an image that was given up before them.
    private var recorded: [PaintImage] = []
    /// The last recording the queue took.
    private(set) var submitted: UInt64 = 0

    init(device: OpaquePointer) { self.device = device }

    deinit { discard() }

    func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies {
        sources.dependencies(on: pictures, headroom: headroom)
    }

    func range(of content: PaintContentStore.Content) -> ContentRange { sources.range(content) }

    func make(_ size: CompositionFormat) -> MadeImage<WebGPUImage> {
        .made(WebGPUImage(size, on: device))
    }

    private func record(_ image: PaintImage) {
        guard image.recording != recording else { return }
        image.recording = recording
        recorded.append(image)
    }

    private func open(_ image: PaintImage) -> nucleus.skia.Surface? {
        let surface = unsafe wrapWebTexture(UnsafeRawPointer(image.image.texture))
        guard unsafe surface.isValid() else { return nil }
        record(image)
        return unsafe surface
    }

    func image(
        of production: PaintProduction, as drawing: PaintedImages<PaintImage>.Drawing
    ) -> MadeImage<PaintImage> {
        let key = drawing.key
        if let place = drawing.place {
            let image: PaintImage
            let canvas: nucleus.skia.Canvas
            if let page = place.page {
                guard let existing = unsafe page.canvas else { return .unsupported }
                record(page)
                image = page
                unsafe canvas = existing
            } else {
                image = PaintImage(
                    WebGPUImage(
                        CompositionFormat(width: place.side, height: place.side, range: key.range),
                        on: device))
                guard let surface = unsafe open(image) else { return .unavailable }
                unsafe canvas = surface.getCanvas()
                unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
                unsafe image.canvas = canvas
            }
            unsafe PaintProducer.draw(
                production, as: key, at: place.area, isClear: place.isClear, from: sources,
                on: canvas)
            return .made(image)
        }

        let image = PaintImage(
            WebGPUImage(
                CompositionFormat(
                    width: key.held.width, height: key.held.height, range: key.range),
                on: device))
        guard let surface = unsafe open(image) else { return .unavailable }
        var previous: (image: SampledImage, damage: PlanRect)?
        if let old = drawing.previous, let view = old.image.previous {
            record(old.image)
            previous = (view, old.damage)
        }
        unsafe PaintProducer.draw(
            production, as: key, over: previous, from: sources, on: surface.getCanvas())
        let view = unsafe surface.imageView()
        guard unsafe view.isValid() else { return .unavailable }
        image.previous = unsafe SampledImage(view)
        return .made(image)
    }

    /// An image with the pixels of `raster`, for paintings and frames to sample.
    func upload(_ raster: nucleus.skia.RasterImage) -> MadeImage<SampledImage> {
        let image = PaintImage(
            WebGPUImage(
                CompositionFormat(
                    width: unsafe raster.width(), height: unsafe raster.height(), range: .standard),
                on: device))
        guard let surface = unsafe open(image), unsafe surface.write(raster) else {
            return .unavailable
        }
        let view = unsafe surface.imageView()
        guard unsafe view.isValid() else { return .unavailable }
        return .made(unsafe SampledImage(view, native: image))
    }

    /// Submit what was recorded, if anything was. Returns whether it can be
    /// sampled.
    func submit(as serial: UInt64) -> Bool {
        guard !recorded.isEmpty else { return true }
        defer { endRecording() }
        guard submitWebPaintings() else { return false }
        submitted = serial
        return true
    }

    /// Nothing recorded since the last recording is drawn.
    func discard() {
        guard !recorded.isEmpty else { return }
        discardWebPaintings()
        endRecording()
    }

    private func endRecording() {
        recording += 1
        recorded.removeAll()
    }
}
