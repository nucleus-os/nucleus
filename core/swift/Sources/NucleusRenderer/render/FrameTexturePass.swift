package import NucleusRenderModel
import NucleusSkiaGraphiteBridge

/// Stable render-owner boundary used only during frame pre-resolution.
///
/// Keeping all resource ownership behind one package interface prevents the
/// recording and submission phases from retaining arbitrary Swift callbacks.
@MainActor
package protocol FrameResourceResolver: AnyObject {
    /// Whether a submission sampling the client surface must wait for its
    /// producer's acquire.
    func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool
    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content?
    func paintImage(
        for handle: UInt64,
        outputID: UInt64
    ) -> nucleus.skia.Image?
    func texture(for reference: PlanTextureReference) -> nucleus.skia.Image?
}

/// Resolve a plan on the recorder that will composite it. No resource
/// callbacks escape into the returned texture snapshot.
@safe struct FrameTexturePass {
    let recorder: nucleus.skia.Recorder
    let producer: TextureProducer

    @MainActor
    func resolve(
        summary: FrameResourceSummary,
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
        for request in summary.paintRequests {
            let handle = request.reference.handle
            guard
                let content = resolver.paintContent(
                    for: PaintContentHandle(raw: handle.raw))
            else {
                continue
            }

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
                layerId: request.layerID,
                revision: handle.raw,
                imageDependencies: imageDependencies,
                commands: content.commands,
                payload: content.payload,
                authoredWidth: content.width,
                authoredHeight: content.height,
                contentWidth: pixelExtent(content.width * Float(target.fractionalScale)),
                contentHeight: pixelExtent(content.height * Float(target.fractionalScale)),
                range: paintRange(content),
                localDamage: request.localDamage,
                resolveImage: { unsafe paintImages[$0] },
                resolveEffect: resolvePaintEffect)
            if let produced,
                let image = unsafe producer.registry.resolve(.renderer(produced))
            {
                unsafe resolved[request.reference] = unsafe image
            }
        }
        let shadows = unsafe produceShadowTextures(summary: summary)
        unsafe Self.resolveGenericTextures(summary: summary, resolver: resolver, into: &resolved)
        return unsafe (resolved, shadows)
    }

    @MainActor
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

    private func produceShadowTextures(
        summary: FrameResourceSummary
    ) -> [UInt64: nucleus.skia.Image] {
        var resolved: [UInt64: nucleus.skia.Image] = unsafe [:]
        for material in summary.shadowMaterials {
            var color = nucleus.skia.Color()
            color.r = material.color.0
            color.g = material.color.1
            color.b = material.color.2
            color.a = material.color.3
            let decoration = ShadowDecoration(
                width: material.rasterWidth, height: material.rasterHeight,
                shapeRect: material.shapeRect, cornerRadii: material.cornerRadii,
                blurSigma: material.blurSigma, color: color)
            guard
                let handle = unsafe producer.produceShadow(
                    recorder: recorder, layerId: material.layerId,
                    revision: material.revision, shadow: decoration),
                let image = unsafe producer.registry.resolve(.renderer(handle))
            else { continue }
            unsafe resolved[material.layerId] = unsafe image
        }
        return unsafe resolved
    }

    @MainActor
    static func resolveGenericTextures(
        summary: FrameResourceSummary,
        resolver: any FrameResourceResolver,
        into resolved: inout [PlanTextureReference: nucleus.skia.Image]
    ) {
        for reference in summary.textureReferences
        where unsafe resolved[reference] == nil {
            if reference.role == .paint { continue }
            if let image = unsafe resolver.texture(for: reference) {
                unsafe resolved[reference] = unsafe image
            }
        }
    }

    private func pixelExtent(_ value: Float) -> Int32 {
        if !value.isFinite || value <= 1 { return 1 }
        let rounded = value.rounded(.up)
        if rounded >= Float(Int32.max) { return Int32.max }
        return Int32(rounded)
    }
}
