import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge

@testable import FramePlanning
@testable import Renderer

/// Draws a scene with nothing decided about it: every operation its layers
/// lower to, whole and in order, over the background.
///
/// No culling, damage, pieces, retained stack or pass graph takes part, so a
/// mistake in any of them shows as a difference from this. It shares with a
/// frame only how each operation lies on the output and how it is drawn, which
/// other tests check. It leaves the pointer out.
@safe final class WholeRedraw {
    private let context: nucleus.skia.GraphiteContext
    private let recorder: nucleus.skia.Recorder
    private let registry = TextureRegistry()
    private let producer: TextureProducer

    init(context: nucleus.skia.GraphiteContext, recorder: nucleus.skia.Recorder) {
        unsafe self.context = context
        unsafe self.recorder = recorder
        producer = TextureProducer(registry: registry)
    }

    func shutdown() { registry.clear() }

    /// What `snapshot` looks like on `target`, where the client surfaces show
    /// `clients`. It composes in `range`, as the frame it is compared with
    /// does: layer over layer rounds differently in each. `serial` is its
    /// submission's own.
    func pixels(
        of snapshot: RenderSnapshot, on target: RenderTarget, in range: ContentRange = .standard,
        paintings: [PaintContentHandle: PaintContentStore.Content] = [:],
        clients: [UInt32: nucleus.skia.RasterImage], serial: UInt64
    ) throws -> [UInt8] {
        let width = Int32(target.pixelSize.width)
        let height = Int32(target.pixelSize.height)
        let composed = unsafe recorder.makeOffscreenSurface(width, height, range.surfaceRange)
        try unsafe draw(
            snapshot, on: target, onto: composed, paintings: paintings,
            clients: clients.reduce(into: [:]) { textures, client in
                let handle = PlanTextureHandle(raw: UInt64(client.key))
                unsafe textures[PlanTextureReference(role: .content, handle: handle)] =
                    unsafe recorder.makeTextureImage(client.value)
            })
        let read = unsafe recorder.makeOffscreenSurface(width, height, .standard)
        try requireTrue(
            unsafe FramePlanRenderer.present(composed.imageView(), source: nil, onto: read),
            "no redraw to read")
        try requireTrue(
            unsafe submitGraphiteAndWait(
                context: context, recording: recorder.snapRecording(), serial: serial),
            "redraw \(serial) failed")
        return try requireValue(
            unsafe readGraphiteSurfaceRGBA(context: context, surface: read),
            "no readback of redraw \(serial)")
    }

    private func draw(
        _ snapshot: RenderSnapshot, on target: RenderTarget, onto surface: nucleus.skia.Surface,
        paintings: [PaintContentHandle: PaintContentStore.Content],
        clients: [PlanTextureReference: nucleus.skia.Image]
    ) throws {
        let plan = PresentationWalk.lower(
            tree: snapshot.tree, target: target, frame: FrameInfo(outputId: target.outputId))
        var background = nucleus.skia.Color()
        background.a = 1
        unsafe surface.getCanvas().clear(background)
        var resources = FrameResources()
        resources.scale = target.fractionalScale
        for op in plan.ops {
            if case .textureQuad(let quad) = op, quad.role == .paint, let handle = quad.texture {
                let painting = try requireValue(
                    paintings[PaintContentHandle(raw: handle.raw)], "no painting \(handle.raw)")
                // Commands stretched in place and a texture stretched over the
                // same pixels differ at their edges, so this takes the way a
                // frame does. Which way that is says nothing of what shows.
                if let direct = painting.direct, quad.draws(direct) {
                    resources.paintings[PaintContentHandle(raw: handle.raw)] =
                        unsafe FrameResources.Painting(content: painting, images: [:])
                    _ = unsafe FramePlanRenderer.paint(
                        quad, onto: surface.getCanvas(), resources: resources)
                    continue
                }
                let image = try unsafe texture(of: painting, for: quad, handle, on: target)
                _ = unsafe FramePlanRenderer.composite(
                    op: op, onto: surface.getCanvas(), resolveTexture: { _ in unsafe image })
                continue
            }
            var shadow: nucleus.skia.Image?
            if case .shadowQuad(let quad) = op, let material = quad.material {
                unsafe shadow = try unsafe image(of: material, on: target)
            }
            _ = unsafe FramePlanRenderer.composite(
                ops: [op], onto: surface, resolveTexture: { unsafe clients[$0] },
                resolveShadow: { _ in unsafe shadow })
        }
    }

    private func texture(
        of painting: PaintContentStore.Content, for quad: TextureQuad, _ handle: PlanTextureHandle,
        on target: RenderTarget
    ) throws -> nucleus.skia.Image {
        let parts = unsafe producer.producePaintCommands(
            recorder: recorder, outputID: target.outputId,
            production: PaintProduction(
                layerID: quad.layerId, revision: handle.raw, content: painting,
                scale: target.fractionalScale, extent: quad.paintExtent, localDamage: nil),
            range: .standard, resolveImage: { _ in nil }, resolveEffect: { _ in nil })
        let part = try requireValue(parts.first, "painting \(handle.raw) drew nothing")
        return try unsafe requireValue(
            registry.resolve(.renderer(part.handle)), "no texture of painting \(handle.raw)")
    }

    private func image(
        of material: ShadowMaterial, on target: RenderTarget
    ) throws -> nucleus.skia.Image {
        let handle = try requireValue(
            unsafe producer.produceShadow(
                recorder: recorder, layerId: material.layerId, outputID: target.outputId,
                shadow: ShadowDecoration(
                    width: material.rasterWidth, height: material.rasterHeight,
                    shapeRect: material.shapeRect, cornerRadii: material.cornerRadii,
                    blurSigma: material.blurSigma, color: material.color)),
            "no shadow of layer \(material.layerId)")
        return try unsafe requireValue(
            registry.resolve(.renderer(handle)), "no image of layer \(material.layerId)'s shadow")
    }
}
