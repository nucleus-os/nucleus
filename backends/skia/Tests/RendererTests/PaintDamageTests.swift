import FrameExecution
@testable import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

@Suite struct PaintDamageTests {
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
        unsafe PaintProducer.repaint(
            next.getCanvas(),
            over: (SampledImage(previousImage), PlanRect(x: 2, y: 0, w: 2, h: 4)),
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
        #expect(read)
        #expect(pixel(pixels, x: 0, y: 1, width: Int(width)) == (255, 0, 0, 255))
        #expect(pixel(pixels, x: 2, y: 1, width: Int(width)) == (0, 0, 255, 255))
        #expect(pixel(pixels, x: 6, y: 1, width: Int(width)) == (255, 0, 0, 255))
    }

    /// On whole pixels, what changed reaches one pixel past what was drawn, as
    /// antialiasing does. Resized, it also reaches what filtering blends.
    @Test(arguments: [
        (Float(1), RegionRect(x: 29, y: 51, width: 22, height: 26)),
        (Float(1.5), RegionRect(x: 31, y: 54, width: 38, height: 44)),
    ])
    func presentationProjectsLocalPaintDamageThroughPlacementAndScale(
        layerScale: Float, changed: RegionRect
    ) throws {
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
        first.transform = .scale(layerScale, layerScale, 1)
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

        #expect(snapshot.content == .within([changed]))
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
