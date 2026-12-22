import FramePlanning
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

@Suite struct CompiledScenePixelTests {
    /// The raster surface owns its canvas through the last synchronous
    /// draw and readback. Only the copied RGBA bytes escape.
    @safe private func pixels(_ plan: FramePlan) -> [UInt8] {
        let surface = unsafe nucleus.skia.makeRasterSurface(96, 96)
        guard unsafe surface.isValid() else { return [] }
        let canvas = unsafe surface.getCanvas()
        var clear = nucleus.skia.Color()
        clear.r = 0
        clear.g = 0
        clear.b = 0
        clear.a = 1
        unsafe canvas.clear(clear)
        let drawn = unsafe FramePlanRenderer.composite(
            plan: plan, onto: canvas, resolveTexture: { _ in nil })
        guard drawn > 0 else { return [] }
        var data = [UInt8](repeating: 0, count: 96 * 96 * 4)
        var span = data.mutableSpan
        let ok = unsafe surface.readPixelsRGBA(&span, 96 * 4)
        return ok ? data : []
    }

    @MainActor @Test func skippedEditsAndReordering() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        let scene = CompiledScene()
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 64, height: 64),
                pixelSize: .init(width: 96, height: 96), fractionalScale: 1.5))
        var tx = Transaction(contextId: compositorContextId)
        for id: UInt64 in 1...12 {
            tx.created.append(
                LayerCreated(
                    nodeId: id, kind: .container,
                    position: Point2D(x: Float(id * 2), y: Float(id)), anchorPoint: Point2D(),
                    bounds: Bounds(w: 22, h: 20)))
            tx.inserted.append(LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: .max))
            var style = LayerPropertyUpdate(nodeId: id)
            style.backgroundColor = Color(r: Float(id) / 12, g: 0.5, b: 0.4, a: 0.7)
            style.cornerRadii = (2, 4, 3, 1)
            tx.propertyUpdates.append(style)
        }
        try store.ingest(tx).get()
        var first: [UInt8] = []
        var seed: UInt64 = 123
        for i in 0..<48 {
            seed = seed &* 6364136223846793005 &+ 1
            let id = 2 + (seed >> 20) % 11
            var edit = Transaction(contextId: compositorContextId)
            var change = LayerPropertyUpdate(nodeId: i.isMultiple(of: 4) ? 1 : id)
            change.opacity = Float(seed % 8 + 1) / 8
            change.position = Point2D(x: Float(seed % 21) + 0.25, y: Float(i % 17))
            edit.propertyUpdates = [change]
            if i.isMultiple(of: 3) {
                edit.detached = [LayerDetached(nodeId: id)]
                edit.inserted = [LayerInserted(nodeId: id, parentId: 1, index: 0)]
            }
            try store.ingest(edit).get()
            let snapshot = try #require(store.publish())
            if i % 5 == 1 { continue }
            scene.update(snapshot, paints: store.resourceHost.paintContents)
            let frame = FrameInfo(outputId: 1)
            let actual = pixels(scene.view.buildFramePlan(target: target, frame: frame))
            let expected = pixels(
                PresentationWalk.buildFramePlan(tree: snapshot.tree, target: target, frame: frame))
            try #require(!actual.isEmpty)
            #expect(actual.elementsEqual(expected))
            // A fresh compiler has no local records, even when this
            // publication describes a delta against a previous revision.
            let rebuilt = CompiledScene()
            rebuilt.update(snapshot, paints: store.resourceHost.paintContents)
            let restored = pixels(rebuilt.view.buildFramePlan(target: target, frame: frame))
            #expect(restored.elementsEqual(actual))
            if i == 0 { first = actual }
            if i == 47 { #expect(!first.elementsEqual(actual)) }
        }
    }
}
