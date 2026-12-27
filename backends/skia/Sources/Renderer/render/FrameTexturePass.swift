internal import FrameExecution
package import FramePlanning
internal import NucleusGraphics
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
    let paintings: PaintedImages<SampledImage>

    /// `sources` names no pictures: this finds those the composition draws.
    /// Nil when no memory is left for something the composition samples, so
    /// that it cannot be drawn now.
    func resolve(
        _ composition: FrameComposition, of plan: FramePlan,
        paints: [PaintContentHandle: PaintContentStore.Content],
        target: RenderTarget,
        resolver: any FrameResourceResolver,
        sources: PaintSources
    ) -> FrameResources? {
        var resources = FrameResources()
        resources.headroom = target.headroom
        resources.scale = target.fractionalScale
        // Every decoded image a painting draws, looked up once.
        var sources = sources
        for handle in composition.images {
            unsafe sources.pictures[handle] = unsafe resolver.paintImage(
                for: handle, outputID: target.outputId)
        }
        var drawn: [FrameComposition.Content: PaintedImages<SampledImage>.Shown] = [:]
        let found = unsafe paintings.resolve(
            composition, of: plan, paints: paints, target: target,
            by: PaintProducer(recorder: recorder, sources: sources), into: &drawn)
        if found == .refused { return nil }
        for (content, shown) in drawn {
            switch content {
            case .shadow(let layer):
                unsafe resources.shadows[layer] = unsafe shown.parts.first?.image.image
            case .texture(let reference):
                var tiles = unsafe FrameResources.Tiles(width: shown.width, height: shown.height)
                for part in shown.parts {
                    if let tile = part.tile {
                        unsafe tiles.parts.append((tile, part.image.image))
                    } else {
                        unsafe resources.textures[reference] = unsafe part.image.image
                    }
                }
                if unsafe !tiles.parts.isEmpty { resources.tiles[reference] = tiles }
            case .image: preconditionFailure("a decoded image is not drawn")
            }
        }
        for case .draw(let pieces) in composition.passes {
            for piece in pieces where piece.inPlace {
                guard case .textureQuad(let quad) = plan.ops[piece.operation],
                    let paint = quad.texture.map({ PaintContentHandle(raw: $0.raw) }),
                    resources.paintings[paint] == nil, let content = paints[paint]
                else { continue }
                resources.paintings[paint] = unsafe FrameResources.Painting(
                    content: content,
                    images: composition.images(inPlace: paint).reduce(into: [:]) {
                        unsafe $0[$1] = unsafe sources.pictures[$1]
                    })
            }
        }
        unsafe Self.resolveImports(
            composition.imports, resolver: resolver, into: &resources.textures)
        return resources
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
