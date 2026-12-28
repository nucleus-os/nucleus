import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge

@testable import FrameExecution
@testable import FramePlanning
@testable import Renderer

/// Draws a scene with nothing decided about it: every operation its layers
/// lower to, whole and in order, over the background.
///
/// No culling, damage, pieces, retained stack, pass graph or image kept from
/// an earlier frame takes part, so a mistake in any of them shows as a
/// difference from this. It shares with a
/// frame only how each operation lies on the output and how it is drawn, which
/// other tests check. It leaves the pointer out.
@safe final class WholeRedraw {
    private let context: nucleus.skia.GraphiteContext
    private let recorder: nucleus.skia.Recorder
    private let producer: PaintProducer
    private let materials: MaterialPass?

    init(context: nucleus.skia.GraphiteContext, recorder: nucleus.skia.Recorder) {
        unsafe self.context = context
        unsafe self.recorder = recorder
        producer = unsafe PaintProducer(recorder: recorder)
        materials = unsafe MaterialPass(
            recorder: recorder, storage: ImageStorage(limits: .init(deviceBytes: 0)))
    }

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
        materials?.settle()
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
        resources.materials = materials
        let output = RegionRect(
            x: 0, y: 0, width: Int32(target.pixelSize.width),
            height: Int32(target.pixelSize.height))
        for (index, op) in plan.ops.enumerated() {
            // A material is filtered once all that it samples is drawn. Those
            // that sample the same scene blur it alike.
            for material in plan.resourceSummary.backdrops where material.source == index {
                guard let filtering = FrameComposition.Filtering(whole: material, on: output)
                else { continue }
                try requireTrue(
                    unsafe resources.filter(surface, by: filtering.pyramid, of: output),
                    "no filter for operation \(material.operation)")
            }
            if case .backdrop(let spec) = op {
                guard
                    let filter = plan.resourceSummary.backdrops.first(where: {
                        $0.operation == index
                    })
                else { continue }
                _ = unsafe Backdrop.draw(
                    spec, as: .init(whole: filter, on: output), onto: surface, with: materials)
                continue
            }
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
            _ = unsafe FramePlanRenderer.composite(
                ops: [op], onto: surface, resolveTexture: { unsafe clients[$0] })
        }
    }

    private func texture(
        of painting: PaintContentStore.Content, for quad: TextureQuad, _ handle: PlanTextureHandle,
        on target: RenderTarget
    ) throws -> nucleus.skia.Image {
        let production = PaintProduction(
            layerID: quad.layerId, revision: handle.raw, content: painting,
            scale: target.fractionalScale, extent: quad.paintExtent, localDamage: nil)
        let whole = PaintKey(
            layerID: production.layerID, revision: production.revision, width: production.width,
            height: production.height, scale: production.scale)
        return try unsafe requireValue(
            producer.image(of: production, as: .init(key: whole, previous: nil)).image,
            "painting \(handle.raw) drew nothing"
        ).image
    }
}
