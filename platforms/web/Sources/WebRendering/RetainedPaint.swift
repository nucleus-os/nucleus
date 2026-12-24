internal import FramePlanning
import Layers
import NucleusPresentation
import RenderHost
import RenderModel
import SkiaGraphiteBridge
import NucleusUI
import NucleusWindowing

// Each application owns its compiled programs. Source lifetime follows
// retained paint, independently of the lifetime of the target canvas.
@MainActor
final class RetainedPaint {
    private var compiled = CompiledScene()
    private var effects: [UInt64: nucleus.skia.RuntimeEffect] = [:]

    func reset() {
        compiled = CompiledScene()
        effects.removeAll()
    }

    private func resolve(_ id: UInt64, in store: RetainedTreeStore) -> nucleus.skia.RuntimeEffect? {
        if let effect = effects[id] { return effect.isValid() ? effect : nil }
        guard let source = store.resourceHost.runtimeEffects.source(id) else { return nil }
        let bytes = Array(source.sksl.utf8)
        let effect = nucleus.skia.makeRuntimeEffect(bytes.span)
        effects[id] = effect
        return effect.isValid() ? effect : nil
    }

    private static func rect(_ rect: PlanRect) -> nucleus.skia.RectF {
        nucleus.skia.RectF(x: rect.x, y: rect.y, width: rect.w, height: rect.h)
    }

    func render(
        scene: WindowScene, store: RetainedTreeStore, frame: Rect, time: UInt64,
        onto canvas: nucleus.skia.Canvas,
        prepareImages: () -> Void,
        resolveImage: (UInt64, ImageSource?) -> nucleus.skia.Image?,
        resolveSurface: (UInt64) -> nucleus.skia.Image?
    ) throws -> Int32 {
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
        // Nothing but this turn draws, so what moves needs the next one.
        if store.evaluateAnimations(atPresentationNs: time) { scene.uiContext.requestFrame() }
        let w = frame.size.width, h = frame.size.height
        let target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: 1,
                logicalRect: GlobalLogicalRect(width: w, height: h),
                pixelSize: OutputPixelSize(width: UInt32(w), height: UInt32(h)), fractionalScale: 1)
        )
        guard
            let publication = store.publish(
                rootContexts: [1: [.init(raw: Layers.ContextID.root.rawValue)]])
        else { preconditionFailure("Another publisher consumed the browser frame credit") }
        compiled.update(publication, paints: store.resourceHost.paintContents)
        let plan = compiled.view.buildFramePlan(
            damage: publication.damage, target: target,
            frame: FrameInfo(outputId: 1), rootContexts: publication.rootContexts[1] ?? [])
        guard !plan.ops.isEmpty else { return -2 }
        prepareImages()
        for id in store.resourceHost.runtimeEffects.takeEvictedHandles() {
            effects[id] = nil
        }
        for op in plan.ops {
            if case .backdrop(let spec) = op {
                guard let sigma = spec.clearBlurSigma else { return -6 }
                guard spec.enabled, spec.alpha > 0 else { continue }
                let region = spec.region
                let rect = nucleus.skia.RectF(
                    x: region.x, y: region.y, width: region.w, height: region.h)
                unsafe canvas.save()
                switch spec.shape {
                case .rect: unsafe canvas.clipRect(rect, true)
                case .rrect(_, let r):
                    let radii = nucleus.skia.RRectRadii(
                        topLeft: r.0, topRight: r.1, bottomRight: r.2, bottomLeft: r.3)
                    unsafe canvas.clipRRect(rect, radii, true)
                }
                unsafe canvas.blurBackdrop(sigma, spec.alpha)
                unsafe canvas.restore()
                continue
            }
            if case .textureQuad(let quad) = op, quad.role == .content {
                // A surface whose frame went with a lost device shows nothing
                // until its view draws again.
                guard quad.alpha > 0, let handle = quad.texture,
                    let image = resolveSurface(handle.raw)
                else { continue }
                unsafe canvas.save()
                if let mask = quad.maskRRect {
                    let radii = nucleus.skia.RRectRadii(
                        topLeft: mask.radii.0, topRight: mask.radii.1, bottomRight: mask.radii.2,
                        bottomLeft: mask.radii.3)
                    unsafe canvas.clipRRect(Self.rect(mask.rect), radii, true)
                }
                unsafe canvas.drawImage(image, Self.rect(quad.dst), quad.alpha)
                unsafe canvas.restore()
                continue
            }
            guard case .textureQuad(let quad) = op, quad.role == .paint, let handle = quad.texture,
                let paint = store.resourceHost.paintContents.content(
                    PaintContentHandle(raw: handle.raw))
            else { return -3 }
            guard quad.alpha > 0 else { continue }
            let placement = PaintPlacement(
                of: paint, over: quad.unclippedPaintDestination ?? quad.dst,
                scale: target.fractionalScale)
            let matrix: [Float] = [
                placement.scaleX, 0, placement.area.x, 0, placement.scaleY, placement.area.y,
                0, 0, 1,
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
            // Native hosts composite a finished paint texture. Group the
            // browser's direct draws so overlaps receive opacity only once.
            if quad.alpha < 1 {
                unsafe canvas.saveLayerAlpha(Self.rect(placement.area), quad.alpha)
            }
            unsafe canvas.concat(matrix.span)
            unsafe PaintRasterizer.draw(
                commands: paint.commands, payload: paint.payload, onto: canvas,
                scaleX: 1, scaleY: 1, edges: placement.edges,
                resolveImage: { resolveImage($0, publication.lease?.images[$0]) },
                resolveEffect: { self.resolve($0, in: store) })
            if quad.alpha < 1 { unsafe canvas.restore() }
            unsafe canvas.restore()
        }
        return 0
    }
}
