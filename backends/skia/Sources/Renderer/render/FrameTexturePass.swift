internal import NucleusGraphics
package import FramePlanning
internal import RenderModel
import SkiaGraphiteBridge

/// Stable render-owner boundary used only during frame pre-resolution.
///
/// Keeping all resource ownership behind one package interface prevents the
/// recording and submission phases from retaining arbitrary Swift callbacks.
package protocol FrameResourceResolver: AnyObject {
    /// Whether a submission sampling the client surface must wait for its
    /// producer's acquire.
    func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool
    func paintImage(
        for handle: UInt64,
        outputID: UInt64
    ) -> nucleus.skia.Image?
    func texture(for reference: PlanTextureReference) -> nucleus.skia.Image?
}

/// Make and find what a composition samples, on the recorder that will draw
/// it. No resource callbacks escape into the returned texture snapshot.
@safe struct FrameTexturePass {
    let recorder: nucleus.skia.Recorder
    let producer: TextureProducer

    func resolve(
        _ composition: FrameComposition,
        paints: [PaintContentHandle: PaintContentStore.Content],
        target: RenderTarget,
        resolver: any FrameResourceResolver,
        dependencies: ([UInt64]) -> PaintImageDependencies,
        paintRange: (PaintContentStore.Content) -> ContentRange,
        resolvePaintEffect: (UInt64) -> nucleus.skia.RuntimeEffect?
    ) -> (
        textures: [PlanTextureReference: nucleus.skia.Image], shadows: [UInt64: nucleus.skia.Image]
    ) {
        var resolved: [PlanTextureReference: nucleus.skia.Image] = unsafe [:]
        var resolvedPaintImages: [UInt64: nucleus.skia.Image] = unsafe [:]
        var attemptedPaintImages: Set<UInt64> = []
        var shadows: [UInt64: nucleus.skia.Image] = unsafe [:]
        for production in composition.producers {
            let request: FramePaintRequest
            switch production {
            case .paint(let paint): request = paint
            case .shadow(let material):
                unsafe shadows[material.layerId] = unsafe shadow(
                    material, outputID: target.outputId)
                continue
            }
            let handle = request.reference.handle
            guard let content = paints[PaintContentHandle(raw: handle.raw)] else { continue }

            let paintImages = unsafe Self.resolvePaintImages(
                content.imageDependencies,
                outputID: target.outputId,
                resolver: resolver,
                attempted: &attemptedPaintImages,
                resolved: &resolvedPaintImages)

            var imageDependencies = dependencies(content.imageDependencies)
            if unsafe paintImages.values.contains(where: { unsafe $0.hasGainmap() }) {
                imageDependencies.headroom = target.headroom
            }
            let produced = unsafe producer.producePaintCommands(
                recorder: recorder,
                production: request.production(
                    content: content, scale: Float(target.fractionalScale)),
                imageDependencies: imageDependencies,
                range: paintRange(content),
                resolveImage: { unsafe paintImages[$0] },
                resolveEffect: resolvePaintEffect)
            if let produced,
                let image = unsafe producer.registry.resolve(.renderer(produced))
            {
                unsafe resolved[request.reference] = unsafe image
            }
        }
        unsafe Self.resolveImports(composition.imports, resolver: resolver, into: &resolved)
        return unsafe (resolved, shadows)
    }

    static func resolvePaintImages(
        _ handles: [UInt64],
        outputID: UInt64,
        resolver: any FrameResourceResolver,
        attempted: inout Set<UInt64>,
        resolved: inout [UInt64: nucleus.skia.Image]
    ) -> [UInt64: nucleus.skia.Image] {
        var images: [UInt64: nucleus.skia.Image] = unsafe [:]
        unsafe images.reserveCapacity(handles.count)
        for handle in handles {
            if attempted.insert(handle).inserted,
                let image = unsafe resolver.paintImage(
                    for: handle,
                    outputID: outputID)
            {
                unsafe resolved[handle] = unsafe image
            }
            if let image = unsafe resolved[handle] {
                unsafe images[handle] = unsafe image
            }
        }
        return unsafe images
    }

    private func shadow(_ material: ShadowMaterial, outputID: UInt64) -> nucleus.skia.Image? {
        let decoration = ShadowDecoration(
            width: material.rasterWidth, height: material.rasterHeight,
            shapeRect: material.shapeRect, cornerRadii: material.cornerRadii,
            blurSigma: material.blurSigma, color: material.color)
        guard
            let handle = unsafe producer.produceShadow(
                recorder: recorder, layerId: material.layerId,
                outputID: outputID, shadow: decoration)
        else { return nil }
        return unsafe producer.registry.resolve(.renderer(handle))
    }

    static func resolveImports(
        _ imports: [PlanTextureReference],
        resolver: any FrameResourceResolver,
        into resolved: inout [PlanTextureReference: nucleus.skia.Image]
    ) {
        for reference in imports {
            if let image = unsafe resolver.texture(for: reference) {
                unsafe resolved[reference] = unsafe image
            }
        }
    }
}
