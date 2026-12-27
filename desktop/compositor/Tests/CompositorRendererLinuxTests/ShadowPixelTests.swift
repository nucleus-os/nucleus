import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import FramePlanning
@testable import Renderer

/// A large window's shadow is drawn from the band along its edges and one
/// texel of its flat middle. It must look as its whole image does.
@MainActor
@Suite struct ShadowPixelTests {
    private struct Case {
        var size: Bounds
        var position: Point2D
        /// The layer's transform, as an opening or closing window animates it.
        var scale: Float
        /// The output's.
        var density: Double
        var shadow: LayerShadow
        var opacity: Float
    }

    private static let window = LayerShadow(
        offsetX: 0, offsetY: 18, blurRadius: 40, spreadRadius: 0, cornerRadius: 12,
        color: Color(0, 0, 0, 0.3))

    private static let cases: [Case] = [
        Case(
            size: Bounds(w: 1100, h: 700), position: Point2D(x: 40, y: 40), scale: 1, density: 1,
            shadow: window, opacity: 1),
        Case(
            size: Bounds(w: 1100, h: 700), position: Point2D(x: 40.25, y: 40.5), scale: 0.975,
            density: 1, shadow: window, opacity: 0.5),
        Case(
            size: Bounds(w: 1100.5, h: 700.25), position: Point2D(x: 40, y: 40), scale: 0.8137,
            density: 1, shadow: window, opacity: 0.83),
        Case(
            size: Bounds(w: 800, h: 520), position: Point2D(x: 30, y: 30), scale: 1.07,
            density: 1.25, shadow: window, opacity: 0.9),
        Case(
            size: Bounds(w: 900, h: 600), position: Point2D(x: 60, y: 60), scale: 0.995, density: 1,
            shadow: LayerShadow(
                offsetX: 5, offsetY: 3, blurRadius: 9, spreadRadius: 4, cornerRadius: 30,
                color: Color(0.8, 0.3, 0.1, 0.7)), opacity: 1),
    ]

    private static func quad(_ shown: Case) throws -> ShadowQuad {
        var layer = LayerCreated(
            nodeId: 1, kind: .container, position: shown.position,
            anchorPoint: Point2D(), bounds: shown.size)
        layer.visualStyle = VisualStyle(shadow: shown.shadow)
        var update = LayerPropertyUpdate(nodeId: 1)
        update.transform = .scale(shown.scale, shown.scale, 1)
        update.opacity = shown.opacity
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        transaction.propertyUpdates = [update]
        var tree = LayerTree()
        guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
            throw VulkanLaneTestFailure.requirement("the layer was rejected")
        }
        let plan = PresentationWalk.buildFramePlan(
            tree: tree,
            target: RenderTargetAssembly.make(
                .init(
                    outputId: 1, logicalRect: .init(width: 1280, height: 900),
                    pixelSize: .init(width: 1280, height: 900), fractionalScale: shown.density)),
            frame: FrameInfo(outputId: 1))
        for case .shadowQuad(let quad) in plan.ops { return quad }
        throw VulkanLaneTestFailure.requirement("the layer cast no shadow")
    }

    @Test func gpuHeadless_aLargeShadowDrawnInPartsMatchesItsImage() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "ShadowPixelTests"
        ) { _, context, recorder in
            let warmup = try requireValue(
                unsafe PipelineWarmup(context: context), "could not start the warm-up")
            warmup.wait()
            let registry = TextureRegistry()
            defer { registry.clear() }
            let producer = TextureProducer(registry: registry)
            var serial: UInt64 = 0
            func submit() throws {
                serial += 1
                try requireTrue(
                    unsafe submitGraphiteAndWait(
                        context: context, recording: recorder.snapRecording(), serial: serial),
                    "submission \(serial) failed")
            }
            for (index, shown) in Self.cases.enumerated() {
                let quad = try Self.quad(shown)
                let material = try requireValue(quad.material, "no material")
                let flat = try requireValue(quad.flatMiddle, "case \(index) has no middle")
                let handle = try requireValue(
                    unsafe producer.produceShadow(
                        recorder: recorder, layerId: 1, outputID: 1,
                        shadow: ShadowDecoration(
                            width: material.rasterWidth, height: material.rasterHeight,
                            shapeRect: material.shapeRect, cornerRadii: material.cornerRadii,
                            blurSigma: material.blurSigma, color: material.color)),
                    "no shadow")
                let image = try unsafe requireValue(
                    registry.resolve(.renderer(handle)), "no shadow image")
                try submit()

                let white = nucleus.skia.Color(r: 1, g: 1, b: 1, a: 1)
                func pixels(_ draw: (nucleus.skia.Surface) -> Int) throws -> [UInt8] {
                    let surface = unsafe recorder.makeOffscreenSurface(1280, 900, .standard)
                    unsafe surface.getCanvas().clear(white)
                    #expect(unsafe draw(surface) == 1)
                    try submit()
                    return try requireValue(
                        unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                        "no readback")
                }
                var plan = FramePlan(FrameInfo(width: 1280, height: 900))
                plan.appendShadowQuad(quad)
                let composition = FrameComposition(
                    plan, output: RegionRect(x: 0, y: 0, width: 1280, height: 900), repair: nil)
                let texels = composition.passes.reduce(0) { count, pass in
                    guard case .draw(let pieces) = pass else { return count }
                    return count + pieces.filter { $0.texel != nil }.count
                }
                #expect(texels == 1)
                var resources = FrameResources()
                unsafe resources.shadows[material.layerId] = image
                let before = unsafe context.onDemandPipelineCount()
                let parts = try unsafe pixels { surface in
                    unsafe FramePlanRenderer.draw(
                        composition, of: plan, onto: surface, background: white,
                        resources: resources
                    ).drawn
                }
                #expect(
                    unsafe context.onDemandPipelineCount() == before,
                    "case \(index) compiled a pipeline")
                // The image itself, in one draw the planner has no part in.
                let expected = try unsafe pixels { surface in
                    unsafe FramePlanRenderer.composite(
                        ops: [.shadowQuad(quad)], onto: surface, resolveTexture: { _ in nil },
                        resolveShadow: { _ in unsafe image }
                    ).drawn
                }

                var band = 0
                var middle = 0
                for y in 0..<900 {
                    for x in 0..<1280 {
                        let inside =
                            x >= Int(flat.pixels.x) && y >= Int(flat.pixels.y)
                            && x < Int(flat.pixels.x + flat.pixels.width)
                            && y < Int(flat.pixels.y + flat.pixels.height)
                        for channel in 0..<4 {
                            let at = (y * 1280 + x) * 4 + channel
                            let apart = abs(Int(parts[at]) - Int(expected[at]))
                            if inside {
                                middle = max(middle, apart)
                            } else {
                                band = max(band, apart)
                            }
                        }
                    }
                }
                // Clipping a scaled draw rounds its sampling elsewhere.
                let allowed = shown.scale == 1 ? 0 : 1
                #expect(band <= allowed, "case \(index): the band differs by \(band)")
                #expect(middle <= 1, "case \(index): the middle differs by \(middle)")
            }
        }
    }
}
