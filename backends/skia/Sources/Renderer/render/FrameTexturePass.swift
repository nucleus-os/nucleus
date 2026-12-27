internal import FrameExecution
package import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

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
    let producer: PaintProducer
    let paintings: PaintedImages<SampledImage>

    /// Nil when no memory is left for something the composition samples, so
    /// that it cannot be drawn now.
    func resolve(
        _ composition: FrameComposition, of plan: FramePlan,
        paints: [PaintContentHandle: PaintContentStore.Content],
        target: RenderTarget,
        resolver: any FrameResourceResolver,
        dependencies: ([UInt64]) -> PaintImageDependencies,
        paintRange: (PaintContentStore.Content) -> ContentRange,
        resolvePaintEffect: (UInt64) -> nucleus.skia.RuntimeEffect?
    ) -> FrameResources? {
        var resources = FrameResources()
        resources.headroom = target.headroom
        resources.scale = target.fractionalScale
        // Every decoded image a painting draws, looked up once. One still
        // decoding is missing, and draws nothing.
        var decoded: [UInt64: nucleus.skia.Image] = unsafe [:]
        for handle in composition.images {
            unsafe decoded[handle] = unsafe resolver.paintImage(
                for: handle, outputID: target.outputId)
        }
        func images(_ handles: [UInt64]) -> [UInt64: nucleus.skia.Image] {
            unsafe handles.reduce(into: [:]) { unsafe $0[$1] = unsafe decoded[$1] }
        }
        for case .draw(let pieces) in composition.passes {
            var last: Int?
            for piece in pieces where piece.inPlace && piece.operation != last {
                last = piece.operation
                guard case .textureQuad(let quad) = plan.ops[piece.operation],
                    let handle = quad.texture
                else { continue }
                paintings.drawsInPlace(layerID: quad.layerId, outputID: target.outputId)
                let paint = PaintContentHandle(raw: handle.raw)
                guard resources.paintings[paint] == nil, let content = paints[paint] else {
                    continue
                }
                resources.paintings[paint] = unsafe FrameResources.Painting(
                    content: content, images: images(composition.images(inPlace: paint)))
            }
        }
        for production in composition.producers {
            let request: FramePaintRequest
            switch production {
            case .paint(let paint): request = paint
            case .shadow(let material):
                switch shadow(material, outputID: target.outputId) {
                case .drawn(let shadow):
                    unsafe resources.shadows[material.layerId] = unsafe shadow.image
                case .failed: break
                case .refused: return nil
                }
                continue
            }
            let handle = request.reference.handle
            guard let content = paints[PaintContentHandle(raw: handle.raw)] else { continue }

            let paintImages = unsafe images(request.images)
            var pictures = dependencies(request.images)
            if unsafe paintImages.values.contains(where: { unsafe $0.hasGainmap() }) {
                pictures.headroom = target.headroom
            }
            let production = request.production(
                content: content, scale: target.fractionalScale)
            let outcome = timed(hit: Trace.paintHit, miss: Trace.paintMiss) { drew in
                paintings.paint(
                    production, pictures: pictures, range: paintRange(content),
                    shown: request.shown, outputID: target.outputId
                ) { drawing in
                    drew = true
                    return unsafe producer.image(
                        of: production, as: drawing, resolveImage: { unsafe paintImages[$0] },
                        resolveEffect: resolvePaintEffect)
                }
            }
            guard case .drawn(let parts) = outcome else { return nil }
            var tiles = unsafe FrameResources.Tiles(
                width: production.width, height: production.height)
            for part in parts {
                if let tile = part.tile {
                    unsafe tiles.parts.append((tile, part.image.image))
                } else {
                    unsafe resources.textures[request.reference] = unsafe part.image.image
                }
            }
            if unsafe !tiles.parts.isEmpty { resources.tiles[request.reference] = tiles }
        }
        unsafe Self.resolveImports(
            composition.imports, resolver: resolver, into: &resources.textures)
        return resources
    }

    private func shadow(
        _ material: ShadowMaterial, outputID: UInt64
    ) -> PaintedImages<SampledImage>.Outcome<SampledImage> {
        let key = ShadowKey(material)
        return timed(hit: Trace.shadowHit, miss: Trace.shadowMiss) { drew in
            paintings.shadow(key, layerID: material.layerId, outputID: outputID) {
                drew = true
                return producer.image(of: key)
            }
        }
    }

    /// Run `body` and, while tracing, plot how long it took under `miss` when
    /// it drew something, and under `hit` otherwise.
    private func timed<Result>(
        hit: String, miss: String, _ body: (inout Bool) -> Result
    ) -> Result {
        var drew = false
        guard Trace.enabled else { return body(&drew) }
        let start = ContinuousClock.now
        let result = body(&drew)
        Trace.plot(drew ? miss : hit, elapsedNanoseconds(start, .now))
        return result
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

extension Trace {
    fileprivate static let paintHit = "swift.producer.paint.hit_ns"
    fileprivate static let paintMiss = "swift.producer.paint.miss_ns"
    fileprivate static let shadowHit = "swift.producer.shadow.hit_ns"
    fileprivate static let shadowMiss = "swift.producer.shadow.miss_ns"
}
