internal import NucleusFramePlanning
import NucleusLayers
import NucleusPresentation
import NucleusRenderHost
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import NucleusUI
import NucleusWindowing

// The target owns the canvas. No canvas or plan iterator escapes this frame.
// Material handlers may consume paired operations from the same snapshot.
@MainActor
enum RetainedPaint {
    static func render(
        scene: WindowScene, store: RetainedTreeStore, frame: Rect, time: UInt64,
        onto canvas: nucleus.skia.Canvas,
        prepareImages: () -> Void,
        resolveImage: (UInt64) -> nucleus.skia.Image?,
        resolveEffect: (UInt64) -> nucleus.skia.RuntimeEffect?,
        backdrop: (PlanOp, inout IndexingIterator<[PlanOp]>) -> Bool
    ) throws -> Int32 {
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
        _ = store.evaluateAnimations(atPresentationNs: time)
        let w = frame.size.width, h = frame.size.height
        let target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: 1,
                logicalRect: GlobalLogicalRect(width: w, height: h),
                pixelSize: OutputPixelSize(width: UInt32(w), height: UInt32(h)), fractionalScale: 1)
        )
        let plan = PresentationWalk.buildFramePlan(
            tree: store.snapshot(), target: target, frame: FrameInfo(outputId: 1),
            rootContexts: [.init(raw: NucleusLayers.ContextID.root.rawValue)])
        guard !plan.ops.isEmpty else { return -2 }
        prepareImages()
        var ops = plan.ops.makeIterator()
        while let op = ops.next() {
            if case .backdrop = op {
                guard backdrop(op, &ops) else { return -6 }
                continue
            }
            guard case .textureQuad(let quad) = op, quad.role == .paint, let handle = quad.texture,
                let paint = store.resourceHost.paintContents.content(
                    PaintContentHandle(raw: handle.raw))
            else { return -3 }
            if quad.alpha == 0 { continue }
            guard quad.alpha == 1 else { return -7 }
            let dst = quad.unclippedPaintDestination ?? quad.dst
            let matrix: [Float] = [
                dst.w / paint.width, 0, dst.x, 0, dst.h / paint.height, dst.y, 0, 0, 1,
            ]
            unsafe canvas.save()
            if quad.unclippedPaintDestination != nil {
                var clip = nucleus.skia.RectF()
                clip.x = quad.dst.x
                clip.y = quad.dst.y
                clip.width = quad.dst.w
                clip.height = quad.dst.h
                unsafe canvas.clipRect(clip, false)
            }
            unsafe canvas.concat(matrix.span)
            unsafe PaintRasterizer.draw(
                commands: paint.commands, payload: paint.payload, onto: canvas,
                scaleX: 1, scaleY: 1,
                resolveImage: resolveImage, resolveEffect: resolveEffect)
            unsafe canvas.restore()
        }
        _ = store.takeFrameDamage()
        return 0
    }
}
