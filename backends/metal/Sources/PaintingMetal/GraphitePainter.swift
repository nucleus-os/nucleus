internal import CompositionMetal
internal import FrameExecution
internal import FramePlanning
internal import Metal
internal import NucleusGraphics
internal import RenderModel
internal import Renderer
internal import RendererMetal
import SkiaGraphiteBridge

/// A texture the composer reads. An individual painting can supply the
/// undamaged part of a later one. A page stays open for further edits.
@safe final class PaintImage {
    let texture: any MTLTexture
    var previous: SampledImage?
    var canvas: nucleus.skia.Canvas?
    var recording: UInt64 = 0

    init(_ texture: any MTLTexture) { self.texture = texture }
}

/// Graphite borrows the composer's textures through MetalRenderGPU. Only
/// touched pages enter the recording, once each. A submitted recording keeps
/// its borrows even if composition subsequently refuses the frame.
@safe final class GraphitePainter: ContentPainter {
    let gpu: MetalRenderGPU
    let driver: FrameDriver
    var sources = PaintSources()
    private var recording: UInt64 = 1
    private var recorded: [PaintImage] = []
    /// Whether the recording paints on a page that a frame can still read.
    private var editsPages = false
    private var pending: [(serial: UInt64, images: [PaintImage])] = []
    private(set) var submitted: UInt64 = 0

    init(_ gpu: MetalRenderGPU, _ driver: FrameDriver) {
        self.gpu = gpu
        self.driver = driver
    }

    func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies {
        sources.dependencies(on: pictures, headroom: headroom)
    }

    func range(of content: PaintContentStore.Content) -> ContentRange { sources.range(content) }

    func make(_ size: CompositionFormat) -> MadeImage<any MTLTexture> {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: size.range == .standard ? .bgra8Unorm : .rgba16Float,
            width: Int(size.width), height: Int(size.height), mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let texture = gpu.device.makeTexture(descriptor: descriptor) else {
            return .unavailable
        }
        return .made(texture)
    }

    private func record(_ image: PaintImage) {
        guard image.recording != recording else { return }
        image.recording = recording
        recorded.append(image)
        driver.didFillImage()
    }

    /// The surface and its views share Skia's reference-counted handles.
    /// Keep the underlying Metal owner independently until completion.
    private func open(_ image: PaintImage) -> nucleus.skia.Surface? {
        guard
            let surface = unsafe gpu.makeSurface(
                for: MetalFrameTarget(texture: image.texture), recorder: driver.recorder)
        else { return nil }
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
                if page.recording != recording { editsPages = true }
                record(page)
                image = page
                unsafe canvas = existing
            } else {
                let size = CompositionFormat(
                    width: place.side, height: place.side, range: key.range)
                guard let texture = make(size).image else { return .unavailable }
                image = PaintImage(texture)
                guard let surface = unsafe open(image) else { return .unavailable }
                unsafe canvas = surface.getCanvas()
                unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
                unsafe image.canvas = canvas
            }
            unsafe PaintProducer.draw(
                production, as: key, at: place.area, isClear: place.isClear,
                from: sources, on: canvas)
            return .made(image)
        }

        let size = CompositionFormat(
            width: key.held.width, height: key.held.height, range: key.range)
        guard let texture = make(size).image else { return .unavailable }
        let image = PaintImage(texture)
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

    func image(of shadow: ShadowKey) -> MadeImage<PaintImage> {
        let size = CompositionFormat(
            width: shadow.width, height: shadow.height, range: shadow.range)
        guard let texture = make(size).image else { return .unavailable }
        let image = PaintImage(texture)
        guard let surface = unsafe open(image) else { return .unavailable }
        unsafe PaintProducer.draw(shadow, on: surface.getCanvas())
        return .made(image)
    }

    func upload(_ raster: nucleus.skia.RasterImage) -> MadeImage<SampledImage> {
        if raster.hasGainmap() {
            return unsafe driver.recorder.texture(of: raster).map { unsafe SampledImage($0) }
        }
        let size = CompositionFormat(
            width: raster.width(), height: raster.height(),
            range: raster.isExtendedRange() ? .extended : .standard)
        guard let texture = make(size).image else { return .unavailable }
        let image = PaintImage(texture)
        guard let surface = unsafe open(image), unsafe surface.write(raster) else {
            return .unavailable
        }
        let view = unsafe surface.imageView()
        guard unsafe view.isValid() else { return .unavailable }
        return .made(unsafe SampledImage(view, native: image))
    }

    /// `composed` is reached once the frames submitted so far have read what
    /// they show.
    func submit(
        as serial: UInt64, after composed: CompositionQueue.Point
    ) throws(ComposerFailure) {
        defer { endRecording() }
        // A different recording on this driver can take pending uploads.
        guard driver.fillsImages else { return }
        let read = editsPages ? composed : nil
        guard
            let result = unsafe driver.submitContent({
                unsafe gpu.submitPainting($1, as: serial, after: read)
            }), result.isOk() || !result.contextUsable
        else { throw ComposerFailure(.exhausted, isPainted: false) }
        submitted = serial
        pending.append((serial, recorded))
        guard result.isOk() else {
            throw ComposerFailure(
                .device("Graphite submission"), isPainted: true, isContextUsable: false)
        }
    }

    func discard() {
        if driver.fillsImages { driver.discardContent() }
        endRecording()
    }

    private func endRecording() {
        editsPages = false
        guard !recorded.isEmpty else { return }
        recording += 1
        recorded.removeAll()
    }

    func retire(through completed: UInt64) {
        guard let first = pending.first, first.serial <= completed else { return }
        pending.removeAll { $0.serial <= completed }
    }
}
