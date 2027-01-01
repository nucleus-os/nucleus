import AppHostBundle
import Layers
import BitmeadowUI
import RenderHost
import RenderModel
import Testing

@MainActor
private final class Tile: View {
    var left = false
    var right = false

    override func draw(in context: GraphicsContext) {
        for (index, changed) in [left, right].enumerated() {
            context.fillColor = changed ? Color(0, 1, 0, 1) : Color(1, 0, 0, 1)
            let half = bounds.width / 2
            context.fill(Rect(x: Double(index) * half, width: half, height: bounds.height))
        }
    }
}

/// Feed the same offscreen window renderers through real UI publication.
/// A fresh renderer has no old scene, paint target or layer to reuse.
@MainActor
package enum PublicationPixels {
    package static func compare(_ make: () throws -> any GPUViewTestRenderer) throws {
        let changed = try draw(on: make(), incremental: true)
        let rebuilt = try draw(on: make(), incremental: false)
        #expect(changed.bytes.count == 64 * 64 * 4)
        #expect(changed.bytes.elementsEqual(rebuilt.bytes))
        #expect(changed.pixel(4, 4) == [0, 0, 255, 255])
        #expect(changed.pixel(23, 6) == [0, 255, 0, 255])
        #expect(changed.pixel(31, 6) == [0, 255, 0, 255])
        #expect(changed.pixel(58, 6) == [255, 0, 0, 255])
        let blended = changed.pixel(41, 6)
        #expect(blended[0] > 0 && blended[2] > 0 && blended[1] == 0)
    }

    private static func draw(on renderer: any GPUViewTestRenderer, incremental: Bool) throws
        -> GPUViewTestPixels
    {
        defer { renderer.shutDown() }
        renderer.attachOutput()
        let store = renderer.store
        let resources = store.resourceHost
        let baseline = resources.paintContents.count
        let bundle = BitmeadowAppHostBundle(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        let context = try Layers.Context(id: .compositor, commitSink: sink)
        let pixels = try Application.withContext(context) {
            let publisher = ViewLayerPublisher(context: context)
            let root = View(flow: .row, alignment: .start, wrap: .wrap)
            root.frame = Rect(width: 32, height: 32)
            root.backgroundColor = Color(0, 0, 1, 1)
            let tiles = (0..<6).map { _ in Tile() }
            for tile in tiles {
                tile.layoutStyle.width = .points(8)
                tile.layoutStyle.height = .points(8)
                tile.layoutStyle.shrink = 0
            }
            root.replaceArrangedSubviews(with: tiles)
            if incremental {
                _ = try publisher.publish(roots: [root])
                let before = try renderer.capture()
                // The scanout test backend has no display feedback. In this
                // offscreen fixture the readback is our acknowledgement.
                store.markPresented()
                #expect(before.pixel(58, 6) == [0, 0, 255, 255])
                let original = try #require(publisher.visualLayer(for: tiles[2]))
                let registered = resources.paintContents.count

                // Reject a partial repaint after recording it. The second
                // rectangle alone cannot repair both halves on retry.
                tiles[1].left = true
                tiles[1].setNeedsDisplay(Rect(width: 4, height: 8))
                let absent = context.makeLayer()
                #expect(throws: UIError.self) {
                    _ = try publisher.publish(roots: [root], rootParent: absent)
                }
                context.layers[absent.id] = nil
                #expect(resources.paintContents.count == registered)
                tiles[1].right = true
                tiles[1].setNeedsDisplay(Rect(x: 4, width: 4, height: 8))
                tiles[0].layoutStyle.width = .points(9.5)
                let timing = AnimationTiming(duration: 1, curve: .linear)
                let first = tiles[2].animate(.opacity, from: 1, to: 0, timing: timing)
                _ = try publisher.publish(roots: [root])
                #expect(publisher.visualLayer(for: tiles[2]) === original)
                #expect(publisher.lastMetrics.translationsAuthored > 0)
                _ = store.evaluateAnimations(atPresentationNs: 1_000_000_000)
                _ = store.evaluateAnimations(atPresentationNs: 1_250_000_000)
                #expect(store.snapshot().get(original.id.rawValue)?.effectiveOpacity() == 0.75)
                let second = tiles[2].animate(.opacity, from: 0.75, to: 0.5, timing: timing)
                _ = try publisher.publish(roots: [root])
                _ = store.evaluateAnimations(atPresentationNs: 1_250_000_000)
                _ = store.evaluateAnimations(atPresentationNs: 2_250_000_000)
                #expect(store.snapshot().get(original.id.rawValue)?.effectiveOpacity() == 0.5)
                #expect(second.outcome == nil)
                let result = try renderer.capture()
                store.markPresented()
                #expect(first.outcome == .superseded)
                #expect(second.outcome == .completed)
                _ = try publisher.publish(roots: [root])
                #expect(publisher.lastMetrics.commits == 0)
                try publisher.invalidate()
                return result
            }
            tiles[0].layoutStyle.width = .points(9.5)
            tiles[1].left = true
            tiles[1].right = true
            tiles[2].alphaValue = 0.5
            _ = try publisher.publish(roots: [root])
            let result = try renderer.capture()
            try publisher.invalidate()
            return result
        }
        #expect(context.layers.isEmpty)
        #expect(store.tree.layers.count == 0)
        // The output still owns its last scene. Publish the removal and
        // reclaim revisions returned by the renderer before counting paints.
        _ = try renderer.capture()
        store.markPresented()
        while store.reclaimSnapshots() > 0 {}
        #expect(resources.paintContents.count == baseline)
        return pixels
    }
}
