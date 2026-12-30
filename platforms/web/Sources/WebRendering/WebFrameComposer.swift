import CompositionWebGPU
internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge

/// Draws the window's frames on one device of the page's, and holds all that
/// goes with that device.
///
/// A turn of the page prepares, draws and submits a frame, and nothing here
/// waits. The canvas gives a frame a new texture that holds none of the last
/// one, so the composition is kept in an image of its own.
final class WebFrameComposer {
    /// Why a frame was not drawn. The window still shows the one before.
    enum Failure: Error {
        /// There is no room for something it needs.
        case exhausted
        /// The canvas is not what the frame was prepared for.
        case outdated
        case failed(String)
    }

    private typealias Contents = PaintedImages<PaintImage>

    let stores: FrameStores<WebGPUImage, PaintImage>
    private let painter: WebPainter
    private let composer: Composer
    private var contents: [FrameComposition.Content: Contents.Shown] = [:]
    private var draws = FrameDraws()
    /// What one submission alone draws into and reads.
    private var scratch = KeptImages<CompositionFormat, WebGPUImage>()
    private let effects = CompiledEffects()
    /// Decoded pictures; nil for one that cannot be.
    private var pictures: [UInt64: (image: SampledImage, hold: ImageStorage.Hold)?] = [:]
    /// Those that the recording being made fills.
    private var filled: [UInt64] = []
    /// How often each picture that changed has.
    private var versions: [UInt64: UInt64] = [:]

    /// What a texture can have at most on every device, where a page asks for
    /// no more.
    private static let longestSide: Int32 = 8192

    /// What shows where the window draws nothing: the color of the page.
    private static let ground: Float4 = (16 / 255, 16 / 255, 20 / 255, 1)

    /// `device` is a `WGPUDevice`.
    init(device: OpaquePointer) {
        painter = WebPainter(device: device)
        composer = Composer(device: device)
        // A browser does not say what its device has. Few that it draws with
        // have less than this.
        stores = FrameStores(limits: ImageStorage.Limits(deviceBytes: 2 << 30))
    }

    // MARK: - What the scene holds

    /// Take the changes made to the pictures and effects that `scene` draws.
    /// What was painted with a picture is painted again. Returns whether any
    /// picture changed.
    func update(from host: SwiftResourceHost, of scene: CompiledScene) -> Bool {
        for handle in host.runtimeEffects.takeEvictedHandles() { effects.remove(handle) }
        let mutations = host.images.takeMutations()
        for mutation in mutations {
            switch mutation {
            case .retry(let handle), .replace(let handle, _):
                pictures[handle] = nil
                versions[handle, default: 0] += 1
            case .evict(let handle):
                pictures[handle] = nil
                versions[handle] = nil
            }
        }
        for layer in scene.affected(by: mutations) { stores.releasePaintings(ofLayer: layer) }
        return !mutations.isEmpty
    }

    /// The picture `handle` stands for; nil for one that shows nothing.
    private func picture(
        _ handle: UInt64, of frame: PreparedFrame
    ) throws(Failure) -> SampledImage? {
        if let known = pictures[handle] {
            known?.hold.read()
            return known?.image
        }
        guard let source = frame.lease?.images[handle] else { return nil }
        guard case .encoded(let bytes) = source.content else { return nil }
        let raster = unsafe decodeWebPNG(bytes.span)
        guard unsafe raster.isValid() else {
            pictures[handle] = .some(nil)
            return nil
        }
        let size = CompositionFormat(
            width: unsafe raster.width(), height: unsafe raster.height(), range: .standard)
        let made = stores.storage.make(.picture, bytes: size.bytes, need: .required) {
            unsafe painter.upload(raster)
        }
        guard let (image, lease) = made.image else { throw .exhausted }
        pictures[handle] = (image, ImageStorage.Hold(lease, in: stores.storage))
        filled.append(handle)
        return image
    }

    // MARK: - Drawing

    /// Draw `frame` into the image `target` gives, which it is asked for once
    /// everything else is there. `lent` are the images that others draw their
    /// own content into.
    func render(
        _ frame: PreparedFrame, as serial: UInt64, lent: (UInt64) -> WebGPUImage?,
        into target: () -> WebGPUImage?
    ) throws(Failure) {
        var submitted: FrameDrawing<WebGPUImage>?
        defer { settle(serial, drawing: submitted) }
        stores.storage.finished(through: composer.completed)
        guard
            var drawing = stores.begin(
                frame, into: nil, hasPendingAcquire: { _ in false }, make: painter.make)
        else { throw .exhausted }
        // A stationary stack that lacks something must not be kept.
        if let group = drawing.scene.group,
            try resolve(group.materialize, of: frame, lent: lent) != .complete
        {
            stores.replay(&drawing)
        }
        guard try resolve(drawing.scene.composition, of: frame, lent: lent) != .refused
        else { throw .exhausted }

        let graph = drawing.graph(of: frame, target: frame.composition.output)
        for handle in graph.imagesInPlace {
            if let picture = try picture(handle, of: frame)?.native as? PaintImage {
                show(picture.image, as: .image(handle))
            }
        }
        var images: [FrameGraph.Resource: WebGPUImage] = [:]
        images[.composition] = drawing.composition
        images[.retained] = drawing.retained
        images[.filtered] = drawing.filtered
        for level in graph.levels {
            let format = CompositionFormat(
                width: level.storage.bounds.width, height: level.storage.bounds.height,
                range: level.storage.range ?? .standard)
            guard
                let image = scratch.scratch(
                    format, longestSide: Self.longestSide, in: stores.storage, make: painter.make)
            else { throw .exhausted }
            for resource in level.resources { images[resource] = image }
        }
        do {
            try draws.draw(
                graph, of: frame.plan, paints: frame.content.paints,
                scale: frame.target.fractionalScale, over: Self.ground
            ) { contents[$0]?.layout }
        } catch {
            throw .failed("\(error)")
        }
        stores.drew(drawing)
        guard painter.submit(as: serial) else { throw .failed("Graphite submission") }
        // Once asked for, the canvas shows it.
        let format = frame.compositionFormat
        guard let target = target(), target.width == Int(format.width),
            target.height == Int(format.height)
        else { throw .outdated }
        do {
            try composer.submit(draws, as: serial, into: target) { input in
                switch input {
                case .image(let resource): images[resource]
                case .page(let number): stores.paintings.page(number)?.image
                case .glyphs(let index): stores.paintings.glyphPage(index)?.image
                case .content(let content, let tile):
                    contents[content].flatMap {
                        $0.parts.indices.contains(tile) ? $0.parts[tile].image.image : nil
                    }
                }
            }
        } catch {
            throw .failed("\(error)")
        }
        submitted = drawing
    }

    /// What became of the recording for `serial`: the queue took it, and it drew
    /// `drawing`, or nothing shows it.
    private func settle(_ serial: UInt64, drawing: FrameDrawing<WebGPUImage>?) {
        painter.sources = PaintSources()
        contents.removeAll(keepingCapacity: true)
        painter.discard()
        let isPainted = painter.submitted == serial
        if !isPainted {
            for handle in filled { pictures[handle] = nil }
        }
        filled.removeAll(keepingCapacity: true)
        scratch.settle(submitted: drawing != nil, isShort: stores.storage.isShort)
        stores.settle(
            submitted: drawing == nil ? nil : serial, painted: isPainted ? serial : nil,
            drawing: drawing)
    }

    /// Give up all that can be drawn again.
    func relieveMemory() {
        stores.storage.relieve()
        freeUnusedWebResources()
    }

    // MARK: - What a frame samples

    private func show(_ image: WebGPUImage, as content: FrameComposition.Content) {
        contents[content] = Contents.Shown(
            PaintImage(image), width: Int32(image.width), height: Int32(image.height))
    }

    /// Find the images of all that `composition` samples, and have the painter
    /// draw those of its paintings that are missing.
    private func resolve(
        _ composition: FrameComposition, of frame: PreparedFrame, lent: (UInt64) -> WebGPUImage?
    ) throws(Failure) -> Contents.Resolution {
        painter.sources = PaintSources(
            effects: frame.content.effects, compiled: effects,
            versions: { [versions] handles in
                PaintImageDependencies(
                    versions: handles.map {
                        let version = versions[$0] ?? 0
                        return ImageDependencyVersion(
                            handle: $0, version: version, phase: .ready(generation: version))
                    })
            }, range: { _ in .standard })
        for handle in composition.images {
            painter.sources.show(try picture(handle, of: frame), for: handle)
        }
        var found = stores.paintings.resolve(
            composition, of: frame.plan, paints: frame.content.paints, target: frame.target,
            by: painter, into: &contents)
        for reference in composition.imports {
            guard reference.role == .content else {
                throw .failed("a browser shows no \(reference.role)")
            }
            // A view whose image went with a lost device shows nothing until it
            // draws again.
            if let image = lent(reference.handle.raw) {
                show(image, as: .texture(reference))
            } else if found == .complete {
                found = .partial
            }
        }
        return found
    }
}
