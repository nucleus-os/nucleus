import FrameExecution
@testable import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

@Suite struct PaintDamageTests {
    @Test func localPaintDamageCannotPreservePixelsFromAReplacedImage() {
        let previous = PaintCacheKey(
            layerId: 7, revision: 3,
            imageDependencies: PaintImageDependencies(versions: [
                ImageDependencyVersion(handle: 1, version: 2, phase: .ready(generation: 1))
            ]),
            width: 40, height: 8)
        var next = previous
        next.revision += 1
        let damage = PaintDamage(
            rect: RenderRect(x: 0, y: 0, w: 1, h: 1), paintings: [PaintContentHandle(raw: 3)])
        #expect(next.canPreservePixels(from: previous, damage: damage))
        next.imageDependencies.versions[0] = ImageDependencyVersion(
            handle: 1, version: 4, phase: .ready(generation: 2))
        #expect(!next.canPreservePixels(from: previous, damage: damage))
        next.imageDependencies = previous.imageDependencies
        next.imageDependencies.headroom = 2
        #expect(!next.canPreservePixels(from: previous, damage: damage))
    }

    /// A covered layer is not painted, so its cached pixels can be older than
    /// what its display showed last.
    @Test func damageSinceAnotherPaintingPreservesNothing() {
        let cached = PaintCacheKey(layerId: 7, revision: 3, width: 40, height: 8)
        let next = PaintCacheKey(layerId: 7, revision: 5, width: 40, height: 8)
        func since(_ paintings: UInt64...) -> PaintDamage {
            PaintDamage(
                rect: RenderRect(x: 0, y: 0, w: 1, h: 1),
                paintings: paintings.map { PaintContentHandle(raw: $0) })
        }
        #expect(!next.canPreservePixels(from: cached, damage: since(4)))
        #expect(next.canPreservePixels(from: cached, damage: since(3, 4)))
    }

    @Test func revealingPaintPreservesBackingCoordinatesAndCornerMask() throws {
        var tree = LayerTree()
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: 7, kind: .container, position: Point2D(), anchorPoint: Point2D(),
                bounds: Bounds(w: 24, h: 12))
        ]
        transaction.inserted = [LayerInserted(nodeId: 7, parentId: 0, index: 0)]
        var content = LayerPropertyUpdate(nodeId: 7)
        content.content = .paint(PaintContentHandle(raw: 9))
        content.cornerRadii = (6, 6, 6, 6)
        content.clip = RenderClip(
            rect: (6, 0, 8, 12), radii: (0, 0, 0, 0), antiAlias: false, transform: .identity)
        transaction.propertyUpdates = [content]
        try TransactionApplier.apply(transaction, to: &tree).get()
        let plan = PresentationWalk.buildFramePlan(
            tree: tree,
            target: RenderTargetAssembly.make(
                OutputTargetMetadata(
                    outputId: 1, logicalRect: .init(width: 24, height: 12),
                    pixelSize: .init(width: 24, height: 12), fractionalScale: 1)),
            frame: FrameInfo(outputId: 1, width: 24, height: 12))

        let source = unsafe nucleus.skia.makeRasterSurface(24, 12)
        var red = nucleus.skia.Color()
        red.r = 1
        red.a = 1
        unsafe source.getCanvas().clear(red)
        var stripe = nucleus.skia.Paint()
        stripe.color.b = 1
        stripe.color.a = 1
        unsafe source.getCanvas().drawRect(.init(x: 8, y: 0, width: 2, height: 12), stripe)
        let target = unsafe nucleus.skia.makeRasterSurface(24, 12)
        var clear = nucleus.skia.Color()
        clear.a = 0
        unsafe target.getCanvas().clear(clear)
        let image = unsafe source.snapshotImage()
        let drawn = unsafe FramePlanRenderer.composite(plan: plan, onto: target.getCanvas()) { _ in
            unsafe image
        }
        #expect(drawn == 1)
        var pixels = [UInt8](repeating: 0, count: 24 * 12 * 4)
        var span = pixels.mutableSpan
        let read = unsafe target.readPixelsRGBA(&span, 24 * 4)
        #expect(read)
        for y in 0..<12 {
            for x in 0..<24 {
                let actual = pixel(pixels, x: x, y: y, width: 24)
                switch x {
                case 8...9: #expect(actual == (0, 0, 255, 255))
                case 6...13: #expect(actual == (255, 0, 0, 255))
                default: #expect(actual.3 == 0)
                }
            }
        }
    }

    @Test func rasterDamageRoundsOutwardAndClipsToTheBacking() {
        let damage = TextureProducer.rasterDamage(
            RenderRect(x: 1.25, y: -2, w: 3.5, h: 4.5),
            scale: 2,
            width: 16,
            height: 8)

        #expect(damage == PlanRect(x: 2, y: 0, w: 8, h: 5))
        #expect(
            TextureProducer.rasterDamage(
                RenderRect(x: 0, y: 0, w: 8, h: 4),
                scale: 2,
                width: 16,
                height: 8) == nil)
    }

    @Test func aPaintingIsDrawnAgainWhereItsScaleChangesButNotItsPixels() {
        let cached = PaintCacheKey(layerId: 7, revision: 3, width: 10, height: 10, scale: 1.25)
        var next = cached
        next.scale = 1.3
        #expect(next != cached)
        next.revision = 4
        let damage = PaintDamage(
            rect: RenderRect(x: 0, y: 0, w: 1, h: 1), paintings: [PaintContentHandle(raw: 3)])
        #expect(!next.canPreservePixels(from: cached, damage: damage))
    }

    @Test func localizedRepaintPreservesPixelsOutsideTheDamageClip() {
        let width: Int32 = 8
        let height: Int32 = 4
        let previous = unsafe nucleus.skia.makeRasterSurface(width, height)
        let previousCanvas = unsafe previous.getCanvas()
        var red = nucleus.skia.Color()
        red.r = 1
        red.a = 1
        unsafe previousCanvas.clear(red)
        let previousImage = unsafe previous.snapshotImage()

        let next = unsafe nucleus.skia.makeRasterSurface(width, height)
        let localized = unsafe TextureProducer.repaint(
            canvas: next.getCanvas(),
            previousImage: previousImage,
            damage: PlanRect(x: 2, y: 0, w: 2, h: 4),
            width: width,
            height: height
        ) { canvas, _ in
            var blue = nucleus.skia.Color()
            blue.b = 1
            blue.a = 1
            var paint = nucleus.skia.Paint()
            paint.color = blue
            paint.blend = .src
            unsafe canvas.drawRect(
                nucleus.skia.RectF(
                    x: 0,
                    y: 0,
                    width: Float(width),
                    height: Float(height)),
                paint)
        }

        var pixels = [UInt8](
            repeating: 0,
            count: Int(width * height) * 4)
        var pixelSpan = pixels.mutableSpan
        let read = unsafe next.readPixelsRGBA(&pixelSpan, width * 4)
        #expect(localized)
        #expect(read)
        #expect(pixel(pixels, x: 0, y: 1, width: Int(width)) == (255, 0, 0, 255))
        #expect(pixel(pixels, x: 2, y: 1, width: Int(width)) == (0, 0, 255, 255))
        #expect(pixel(pixels, x: 6, y: 1, width: Int(width)) == (255, 0, 0, 255))
    }

    @Test func presentationProjectsLocalPaintDamageThroughPlacementAndScale() throws {
        var tree = LayerTree()
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: 7,
                kind: .container,
                position: Point2D(x: 10, y: 20),
                anchorPoint: Point2D(x: 0, y: 0),
                bounds: Bounds(w: 100, h: 80))
        ]
        transaction.inserted = [
            LayerInserted(nodeId: 7, parentId: 0, index: 0)
        ]
        var first = LayerPropertyUpdate(nodeId: 7)
        first.content = .paint(PaintContentHandle(raw: 8))
        first.contentDamage = []
        var content = LayerPropertyUpdate(nodeId: 7)
        content.content = .paint(PaintContentHandle(raw: 9))
        content.contentDamage = [RenderRect(x: 5, y: 6, w: 10, h: 12)]
        transaction.propertyUpdates = [first, content]
        guard
            case .success = TransactionApplier.apply(
                transaction,
                to: &tree)
        else {
            Issue.record("paint-damage tree setup was rejected")
            return
        }
        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(
                x: 0,
                y: 0,
                width: 200,
                height: 200),
            pixelSize: PixelSize(width: 400, height: 400),
            scale: 1,
            fractionalScale: 2,
            overlayUsableArea: UsableArea())

        let plan = PresentationWalk.buildFramePlan(
            tree: tree,
            target: target,
            frame: FrameInfo(outputId: 1))
        let snapshot = try #require(plan.drawn[LayerAppearance(layer: 7)])
        let quad = try #require(
            plan.ops.compactMap {
                if case .textureQuad(let quad) = $0 {
                    return quad
                }
                return nil
            }.first)

        #expect(
            snapshot.content
                == .within([RegionRect(x: 30, y: 52, width: 20, height: 24)]))
        #expect(
            quad.localPaintDamage
                == PaintDamage(
                    rect: RenderRect(x: 5, y: 6, w: 10, h: 12),
                    paintings: [PaintContentHandle(raw: 8)]))
    }

    private func pixel(
        _ pixels: [UInt8],
        x: Int,
        y: Int,
        width: Int
    ) -> (UInt8, UInt8, UInt8, UInt8) {
        let index = (y * width + x) * 4
        return (
            pixels[index],
            pixels[index + 1],
            pixels[index + 2],
            pixels[index + 3]
        )
    }
}
