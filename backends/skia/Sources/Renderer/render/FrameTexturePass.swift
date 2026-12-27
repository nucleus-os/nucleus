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

/// What a composition's operations draw with, all of it found before the first
/// of them draws.
@safe struct FrameResources {
    /// A painting whose commands are drawn in place, with its images.
    @safe struct Painting {
        let content: PaintContentStore.Content
        let images: [UInt64: nucleus.skia.Image]
    }

    /// A large painting's tiles, each with the painting's pixels it holds.
    @safe struct Tiles {
        let width: Int32
        let height: Int32
        var parts: [(tile: PaintProduction.Tile, image: nucleus.skia.Image)] = unsafe []
    }

    var tiles: [PlanTextureReference: Tiles] = [:]
    var textures: [PlanTextureReference: nucleus.skia.Image] = unsafe [:]
    var shadows: [UInt64: nucleus.skia.Image] = unsafe [:]
    var paintings: [PaintContentHandle: Painting] = [:]
    /// Present only when a restore pass reads a materialized prefix.
    var prefix: nucleus.skia.Image?
    /// The headroom images with a gain map draw at.
    var headroom: Float = 1
    /// The output's pixels per logical unit.
    var scale: Double = 1

    /// Only client images and generated shadows can enter a retained stack.
    func supplies(_ prefix: FrameComposition) -> Bool {
        for reference in prefix.imports {
            guard let image = unsafe textures[reference], unsafe image.isValid() else {
                return false
            }
        }
        for producer in prefix.producers {
            guard case .shadow(let shadow) = producer,
                let image = unsafe shadows[shadow.layerId], unsafe image.isValid()
            else { return false }
        }
        return true
    }
}

/// Make and find what a composition samples, on the recorder that will draw
/// it. No resource callbacks escape into the returned texture snapshot.
@safe struct FrameTexturePass {
    let recorder: nucleus.skia.Recorder
    let producer: TextureProducer

    func resolve(
        _ composition: FrameComposition, of plan: FramePlan,
        paints: [PaintContentHandle: PaintContentStore.Content],
        target: RenderTarget,
        resolver: any FrameResourceResolver,
        dependencies: ([UInt64]) -> PaintImageDependencies,
        paintRange: (PaintContentStore.Content) -> ContentRange,
        resolvePaintEffect: (UInt64) -> nucleus.skia.RuntimeEffect?
    ) -> FrameResources {
        var resources = FrameResources()
        resources.headroom = target.headroom
        resources.scale = target.fractionalScale
        var resolvedPaintImages: [UInt64: nucleus.skia.Image] = unsafe [:]
        var attemptedPaintImages: Set<UInt64> = []
        for case .draw(let pieces) in composition.passes {
            var last: Int?
            for piece in pieces where piece.inPlace && piece.operation != last {
                last = piece.operation
                guard case .textureQuad(let quad) = plan.ops[piece.operation],
                    let handle = quad.texture
                else { continue }
                producer.drawsInPlace(layerId: quad.layerId, outputID: target.outputId)
                let paint = PaintContentHandle(raw: handle.raw)
                guard resources.paintings[paint] == nil, let content = paints[paint] else {
                    continue
                }
                resources.paintings[paint] = unsafe FrameResources.Painting(
                    content: content,
                    images: Self.resolvePaintImages(
                        content.imageDependencies, outputID: target.outputId, resolver: resolver,
                        attempted: &attemptedPaintImages, resolved: &resolvedPaintImages))
            }
        }
        for production in composition.producers {
            let request: FramePaintRequest
            switch production {
            case .paint(let paint): request = paint
            case .shadow(let material):
                unsafe resources.shadows[material.layerId] = unsafe shadow(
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
            let production = request.production(
                content: content, scale: target.fractionalScale)
            let parts = unsafe producer.producePaintCommands(
                recorder: recorder, outputID: target.outputId,
                production: production,
                imageDependencies: imageDependencies,
                range: paintRange(content), shown: request.shown,
                resolveImage: { unsafe paintImages[$0] },
                resolveEffect: resolvePaintEffect)
            var tiles = unsafe FrameResources.Tiles(
                width: production.width, height: production.height)
            for part in parts {
                guard let image = unsafe producer.registry.resolve(.renderer(part.handle)) else {
                    continue
                }
                if let tile = part.tile {
                    unsafe tiles.parts.append((tile, image))
                } else {
                    unsafe resources.textures[request.reference] = unsafe image
                }
            }
            if unsafe !tiles.parts.isEmpty { resources.tiles[request.reference] = tiles }
        }
        unsafe Self.resolveImports(
            composition.imports, resolver: resolver, into: &resources.textures)
        return resources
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
